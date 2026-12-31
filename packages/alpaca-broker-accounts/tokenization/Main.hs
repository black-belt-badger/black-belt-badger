module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Text (Text)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (host, method, path, port, queryString, redirectCount, secure)
import System.Exit (die)
import Tokenization

uuid :: Int -> UUID.UUID
uuid = UUID.fromWords 0 0 0 . fromIntegral

owner :: UUID.UUID
owner = uuid 47

script :: BS.ByteString -> BS.ByteString -> Int -> Value -> (Transport -> IO a) -> IO a
script accountPath route code body run = do
  called <- newIORef False
  result <- run $ \req -> do
    readIORef called >>= check "Unexpected extra ITN GET" False
    writeIORef called True
    check "ITN request" ("GET", "broker-api.sandbox.alpaca.markets", True, 443, 0,
                          "/v1/accounts/" <> accountPath <> "/tokenization/requests/" <> route, "")
      (method req, host req, secure req, port req, redirectCount req, path req, queryString req)
    pure (code, LBS.toStrict (encode body))
  readIORef called >>= check "Missing ITN GET" True
  pure result

check :: Eq a => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected) (die label)

report :: Int -> Text -> Text -> Text -> Text -> Text -> Maybe Text -> Value
report ident kind issuer chain ticker state transfer = object $
  ["tokenization_request_id" .= uuid ident, "type" .= kind, "issuer" .= issuer,
   "underlying_symbol" .= ("FIX" :: Text), "token_symbol" .= ticker, "network" .= chain,
   "status" .= state, "created_at" .= ("2026-01-02T00:00:00Z" :: Text),
   "qty" .= ("1.125" :: Text), "wallet_address" .= ("fixture:opaque" :: Text)] ++
  ["transfer_status" .= value | Just value <- [transfer]]

main :: IO ()
main = do
  let catalogBody = object ["tokens" .=
        [object ["underlying" .= ("FIX" :: Text), "token" .= ("FIX-T" :: Text), "networks" .= (["solana"] :: [Text])],
         object ["underlying" .= ("FIX" :: Text), "token" .= ("FIX-E" :: Text), "networks" .= (["ethereum"] :: [Text])]]]
  catalog <- either (die . show) pure (decodeCatalog "xstocks" (LBS.toStrict (encode catalogBody)))
  let issuerScript = script "00000000-0000-0000-0000-00000000002f"
      first = issuerScript "00000000-0000-0000-0000-000000000001"
      second = issuerScript "00000000-0000-0000-0000-000000000002"
      readFirst = readFirstWith 200
      readFirstWith code body = first code body (\send -> readStatus send catalog owner (uuid 1))
      readSecond body = second 200 body (\send -> readStatus send catalog owner (uuid 2))
      mint = report 1 "mint" "xstocks" "solana" "FIX-T"
      redemption = report 2 "redeem" "xstocks" "ethereum" "FIX-E"
      snapshot kind ticker chain state transfer = Right (Observation kind "FIX" ticker chain state transfer)
  pending <- readFirst (mint "pending" (Just "pending"))
  moved <- readFirst (mint "pending" (Just "completed"))
  rejected <- readSecond (redemption "rejected" Nothing)
  check "Pending request and pending shares" (snapshot "mint" "FIX-T" "solana" Pending (Just Pending)) pending
  check "Share completion does not complete the request" (snapshot "mint" "FIX-T" "solana" Pending (Just Completed)) moved
  check "Rejected request has no transfer evidence" (snapshot "redeem" "FIX-E" "ethereum" Rejected Nothing) rejected
  readFirst (mint "completed" (Just "completed")) >>=
    check "Completed snapshot" (snapshot "mint" "FIX-T" "solana" Completed (Just Completed))
  readFirst (mint "pending" (Just "future-state")) >>=
    check "Unknown transfer state retained" (snapshot "mint" "FIX-T" "solana" Pending (Just (UnknownState "future-state")))
  readFirst (report 1 "mint" "xstocks" "ethereum" "FIX-T" "pending" Nothing) >>=
    check "Wrong token and network pairing" (Left UnmappedAsset)
  readFirst (report 1 "mint" "ondo" "solana" "FIX-T" "pending" Nothing) >>=
    check "Wrong issuer catalog" (Left UnmappedAsset)
  readFirst (redemption "rejected" Nothing) >>= check "Wrong request ID" (Left WrongIdentity)
  readFirstWith 403 (object []) >>= check "Issuer read denied" (Left (ReadStatus 403))
  script "00000000-0000-0000-0000-000000000030" "00000000-0000-0000-0000-000000000001" 403 (object [])
    (\send -> readStatus send catalog (uuid 48) (uuid 1)) >>= check "Authorized participant read denied" (Left (ReadStatus 403))
  putStrLn "Verified ITN trace: pending request and pending shares, pending request and completed shares, rejected request and absent transfer status"
