module Main (main) where

import Alpaca.Broker.Accounts (Account (..), AccountStatus (..), lookupAccount)
import Control.Monad (unless)
import Data.Aeson (encode, object, (.=))
import qualified Data.ByteString.Lazy as LBS
import Data.IORef (modifyIORef', newIORef, readIORef)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (host, method, path, port, queryString, secure)
import Replay
import System.Exit (die)

-- Two fictional applications enter the local model in SUBMITTED.
acceptedId, declinedId :: Text
acceptedId = "00000000-0000-4000-8000-000000000037"
declinedId = "00000000-0000-4000-8000-000000000038"

-- Distinct sortable ULIDs with one shared millisecond prefix.
cursor :: Int -> Text
cursor n = "01ARZ3NDEKTSV4RRFFQ69G5FA" <> Text.pack (show n)

reviewA, reviewB, rejectB, approveA, activateA :: Event
reviewA   = Event (cursor 1) acceptedId Submitted ApprovalPending
reviewB   = Event (cursor 2) declinedId Submitted ApprovalPending
rejectB   = Event (cursor 3) declinedId ApprovalPending Rejected
approveA  = Event (cursor 4) acceptedId ApprovalPending Approved
activateA = Event (cursor 5) acceptedId Approved Active

unbounded, resumed, bounded :: Window
unbounded = Window Nothing Nothing
resumed = Window (Just (cursor 1)) Nothing
bounded = Window (Just (cursor 0)) (Just (cursor 5))

run :: Window -> [(Window, [Step])] -> Either Failure Replay
run window script = replay [acceptedId, declinedId] window $ \requested ->
  maybe (Left UnexpectedConnection) Right (lookup requested script)

check :: (Eq a, Show a) => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected)
  (die (label ++ " expected " ++ show expected ++ ", got " ++ show actual))

-- The HTTP response is an independent fixture. Compare the decoded account with
-- the projection produced by replay, so a stale snapshot is observable.
reconciles :: Replay -> Text -> Text -> IO Bool
reconciles result key wireStatus = do
  uuid <- maybe (die "Invalid fixture UUID") pure (UUID.fromText key)
  calls <- newIORef (0 :: Int)
  let send request = do
        modifyIORef' calls (+1)
        check "lookup method" "GET" (method request)
        check "lookup path" ("/v1/accounts/" <> UUID.toASCIIBytes uuid) (path request)
        check "lookup origin" (True, "broker-api.sandbox.alpaca.markets", 443)
          (secure request, host request, port request)
        check "lookup query" "" (queryString request)
        pure (200, LBS.toStrict (encode (object ["id" .= key, "status" .= wireStatus])))
  snapshot <- lookupAccount send uuid
  readIORef calls >>= check "lookup count" 1
  case (snapshot, Map.lookup key (states result)) of
    (Right (Account returned (Just status)), Just projected) -> pure (returned == key && status == projected)
    _ -> die "Failed to decode or locate the fixture account"

main :: IO ()
main = do
  let events = [reviewA, reviewB, rejectB, approveA, activateA]
      initial = [Frame reviewA, Frame reviewB, Wait 2, Disconnect]
      overlap = [Frame reviewB, Frame rejectB, Frame approveA, Wait 3, Frame activateA, Close]
      liveScript = [(unbounded, initial), (resumed, overlap)]
      replayScript steps = run bounded [(bounded, steps)]
      frames = map Frame events
  result <- either (die . show) pure (run unbounded liveScript)
  check "requested windows" [unbounded, resumed] (connections result)
  check "received frames including duplicate" 6 (received result)
  check "applied transitions in order" events (applied result)
  check "final states" (Map.fromList [(acceptedId, Active), (declinedId, Rejected)]) (states result)
  putStrLn "Reconnected once; 6 frames, 5 distinct transitions applied"
  mapM_ print (applied result)

  history <- either (die . show) pure (replayScript (frames ++ [Close]))
  check "bounded connection" [bounded] (connections history)
  check "bounded frame count" 5 (received history)
  check "bounded transitions" (applied result) (applied history)
  check "bounded projection" (states result) (states history)
  reconciles result acceptedId "ACTIVE" >>= check "active account read" True
  reconciles result declinedId "REJECTED" >>= check "rejected account read" True
  reconciles result declinedId "APPROVAL_PENDING" >>= check "stale account read" False
  putStrLn "Bounded replay agrees; both final account reads match and a stale read diverges"

  check "stall across reconnect" (Left Deadline)
    (run unbounded [(unbounded, initial), (resumed, [Wait 4, Close])])
  check "duplicate frames consume budget" (Left FrameLimit)
    (replayScript (replicate 9 (Frame reviewA) ++ [Close]))
  check "second disconnect" (Left ReconnectLimit)
    (run unbounded [(unbounded, initial), (resumed, [Disconnect])])
  check "early server close" (Left UnexpectedEnd) (replayScript [Frame reviewA, Close])
  check "missing server close" (Left UnexpectedEnd) (replayScript frames)
  check "upper bound" (Left WindowViolation)
    (replayScript (frames ++ [Frame activateA { eventId = cursor 6 }, Close]))
  check "terminal rejection" (Left InvalidTransition)
    (replayScript [Frame reviewB, Frame rejectB, Frame (Event (cursor 4) declinedId Rejected Active), Close])
  check "conflicting duplicate" (Left ConflictingDuplicate)
    (replayScript [Frame reviewA, Frame reviewA { account = declinedId }, Close])
  putStrLn "Verified time, frame, reconnect, close, window, transition and duplicate controls"
