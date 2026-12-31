module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value, encode, object, toJSON, (.=))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Text (Text)
import GiftCity
import Network.HTTP.Client
  ( host, method, path, port, queryString, redirectCount, requestHeaders, secure )
import System.Exit (die)

check :: Eq a => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected) (die label)

script :: BS.ByteString -> BS.ByteString -> Int -> Value -> (Transport -> IO a) -> IO a
script origin route status body run = do
  called <- newIORef False
  result <- run $ \req -> do
    readIORef called >>= check "Unexpected extra regional GET" False
    writeIORef called True
    check "Regional read request" ("GET",origin,True,443,0,route,"",[])
      (method req,host req,secure req,port req,redirectCount req,path req,queryString req,requestHeaders req)
    pure (status, LBS.toStrict (encode body))
  readIORef called >>= check "Missing regional GET" True
  pure result

asset :: Text -> Text -> Bool -> Value
asset symbol state tradable = object ["symbol" .= symbol, "status" .= state, "tradable" .= tradable]

blockedList :: [Text] -> Value
blockedList symbols = object ["blocked_symbols" .= symbols]

reject :: Eq a => a -> Either a b -> IO ()
reject wanted result = case result of
  Left actual -> check "Unexpected regional failure" wanted actual
  Right _ -> die "Expected regional failure"

main :: IO ()
main = do
  let brokerHost = "broker-api.giftcity.sandbox.in.alpaca.markets"
      extHost = "ext-api.giftcity.sandbox.in.alpaca.markets"
      b = Just ("https://" <> brokerHost)
      e = Just ("https://" <> extHost)
      noCall _ = die "Unexpected regional dispatch"
      testPair fault (broker, ext) = readView noCall noCall broker ext >>= reject fault
      assets = [asset "FIX-ALLOW" "active" True, asset "FIX-BLOCK" "active" True,
                asset "FIX-INACTIVE" "inactive" False]
      brokerReply = script brokerHost "/v1/assets"
      extReply = script extHost "/v1/blocked-symbols"
      readBoth code payload = brokerReply 200 (toJSON assets) $ \broker ->
        extReply code payload $ \extension -> readView broker extension b e
  mapM_ (testPair MissingOrigin) [(Nothing,e),(b,Nothing),(b,Just "")]
  mapM_ (testPair InvalidOrigin)
    [(Just "https://broker-api.sandbox.alpaca.markets",e),
     (Just "https://broker-api.sandbox.eu.alpaca.markets",e),
     (Just "https://broker-api.sandbox.uk.alpaca.markets",e),
     (Just "https://broker-api.giftcity.in.alpaca.markets",e),
     (b,Just "https://ext-api.giftcity.in.alpaca.markets"),
     (b,Just "https://data.giftcity.sandbox.in.alpaca.markets"),(e,b),(b,b)]
  view <- readBoth 200 (blockedList ["FIX-BLOCK","FIX-LIST-ONLY"]) >>= either (die . show) pure
  check "Tradable asset blocked for buys" (Just (AssetState "active" True), BlockedForBuy) (assess view "FIX-BLOCK")
  check "Unblocked active symbol" (Just (AssetState "active" True), AllowedByList) (assess view "FIX-ALLOW")
  check "Unblocked inactive asset stays inactive" (Just (AssetState "inactive" False), AllowedByList)
    (assess view "FIX-INACTIVE")
  check "Listed restriction without catalog metadata" (Nothing, BlockedForBuy) (assess view "FIX-LIST-ONLY")
  check "Unknown symbol" (Nothing, UnknownSymbol) (assess view "FIX-UNKNOWN")
  readBoth 200 (blockedList ["FIX-BLOCK","FIX-BLOCK"]) >>= reject (InvalidResponse BlockedSymbols)
  readBoth 200 (object []) >>= reject (InvalidResponse BlockedSymbols)
  readBoth 401 (object []) >>= reject (ReadFailed BlockedSymbols 401)
  readBoth 503 (object []) >>= reject (ReadFailed BlockedSymbols 503)
  readBoth 302 (object []) >>= reject (ReadFailed BlockedSymbols 302)
  brokerReply 403 (object []) (\broker -> readView broker noCall b e) >>= reject (ReadFailed BrokerAssets 403)
  putStrLn "Verified GIFT City blocked symbols: blocked, allowed and unknown with isolated regional reads"
