module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Text (Text)
import Data.Time (UTCTime(..), fromGregorian)
import Network.HTTP.Client (host, method, path, port, queryString, redirectCount, secure)
import Network.HTTP.Types.URI (Query, parseQuery)
import Offerings
import System.Exit (die)

check :: Eq a => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected) (die label)

script :: BS.ByteString -> Query -> Int -> Value -> (Transport -> IO a) -> IO a
script route query status body action = do
  used <- newIORef False
  result <- action $ \req -> do
    readIORef used >>= check "Unexpected extra IPO GET" False
    writeIORef used True
    check "IPO request" ("GET", "broker-api.sandbox.alpaca.markets", True, 443, 0, route, query)
      (method req, host req, secure req, port req, redirectCount req, path req, parseQuery (queryString req))
    pure (status, LBS.toStrict (encode body))
  readIORef used >>= check "Missing IPO GET" True
  pure result

offer :: Text -> Text -> Bool -> Maybe UTCTime -> Value
offer key state entryStopped expires = object $
  ["ipo_reference" .= key, "name" .= ("Fictional Offering" :: Text), "ticker_symbol" .= ("FIX" :: Text),
   "offering_type" .= ("IPO" :: Text), "availability" .= state, "min_price" .= ("12.500" :: Text),
   "max_price" .= ("13.75" :: Text), "no_new_orders" .= entryStopped]
  ++ ["sixty_minute_expiration_time" .= expiration | Just expiration <- [expires]]

page :: [Value] -> Maybe Text -> Value
page rows continuation = object ["data" .= rows, "next_page_token" .= continuation]

main :: IO ()
main = do
  let old = "fixture/old +"
      new = "fixture-new"
      expires = UTCTime (fromGregorian 2026 1 2) 3600
      ended = offer old "closed" True Nothing
      opened = offer new "available" False Nothing
      withdrawal = offer new "available" True (Just expires)
      expected key state gate =
        Offering key "Fictional Offering" (Just "FIX") "IPO" state "12.500" "13.75" gate
      first = expected old Closed True Nothing
      second = expected new Available False Nothing
      next = "fixture+cursor:/="
      listing query reply = script "/v1/ipos" (("limit", Just "2") : query) 200 reply
  actual <- listing [] (page [ended] (Just next)) (flip listPage Nothing)
  check "Closed offering and continuation" (Right (Page [first] (Just next))) actual
  case actual of
    Right (Page [_] token) ->
      listing [("page_token", Just "fixture+cursor:/=")] (page [opened] Nothing) (flip listPage token)
        >>= check "Same ticker distinct reference" (Right (Page [second] Nothing))
    _ -> die "Expected first offering page"
  listing [] (page [] Nothing) (flip listPage Nothing) >>= check "Empty offering inventory" (Right (Page [] Nothing))

  let detail route code reply key = script route [] code (object ["data" .= reply]) (flip readOffering key)
      oldRoute = "/v1/ipos/fixture%2Fold%20%2B"
      newRoute = "/v1/ipos/fixture-new"
  closed <- detail oldRoute 200 ended old >>= either (die . show) pure
  check "Closed detail" first closed
  check "Closed window for otherwise eligible account" (Assessment OfferingClosed FixtureEligible) (assess closed FixtureEligible)
  open <- detail newRoute 200 opened new >>= either (die . show) pure
  check "Open offering still restricted for this account" (Assessment NewEntryOpen Restricted) (assess open Restricted)
  check "Open offering does not establish eligibility" (Assessment NewEntryOpen EligibilityUnknown) (assess open EligibilityUnknown)
  check "Open fixture control" (Assessment NewEntryOpen FixtureEligible) (assess open FixtureEligible)
  frozen <- detail newRoute 200 withdrawal new >>= either (die . show) pure
  check "Withdrawal deadline metadata" (Just expires) (withdrawalExpiry frozen)
  check "Available but new entry stopped" (Assessment NewEntryStopped FixtureEligible) (assess frozen FixtureEligible)
  upcoming <- detail newRoute 200 (offer new "not_available" False Nothing) new >>= either (die . show) pure
  check "Not yet open" (Assessment NotYetOpen FixtureEligible) (assess upcoming FixtureEligible)
  future <- detail newRoute 200 (offer new "FUTURE" False Nothing) new >>= either (die . show) pure
  check "Unknown availability preserved" (UnknownAvailability "FUTURE") (availability future)
  check "Unknown window" (Assessment WindowUnknown FixtureEligible) (assess future FixtureEligible)
  script newRoute [] 200 opened (flip readOffering new) >>= check "Missing detail envelope" (Left InvalidResponse)
  detail oldRoute 200 opened old >>= check "Wrong offering identity" (Left WrongOffering)
  detail newRoute 403 (object []) new >>= check "Read scope denial" (Left (ReadStatus 403))
  detail newRoute 404 (object []) new >>= check "Missing offering" (Left (ReadStatus 404))
  readOffering (\_ -> die "Invalid reference made a GET") ".." >>= check "Dot segment" (Left InvalidReference)
  putStrLn "Verified IPO discovery: opaque references, closed windows and restricted accounts"
