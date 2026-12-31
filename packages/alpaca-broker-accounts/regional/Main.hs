module Main (main) where

import Alpaca.Broker.Region
import Control.Monad (forM_, unless)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import System.Exit (die)

-- Expected values are independent of the implementation's suffix builder.
expected :: [(Region, Service, ByteString)]
expected =
  [ (Europe, AuthX, "authx.sandbox.eu.alpaca.markets")
  , (Europe, Broker, "broker-api.sandbox.eu.alpaca.markets")
  , (Europe, MarketData, "data.sandbox.eu.alpaca.markets")
  , (Europe, DataStream, "stream.data.sandbox.eu.alpaca.markets")
  , (UnitedKingdom, AuthX, "authx.sandbox.uk.alpaca.markets")
  , (UnitedKingdom, Broker, "broker-api.sandbox.uk.alpaca.markets")
  , (UnitedKingdom, MarketData, "data.sandbox.uk.alpaca.markets")
  , (UnitedKingdom, DataStream, "stream.data.sandbox.uk.alpaca.markets")
  , (GiftCity, AuthX, "authx.giftcity.sandbox.in.alpaca.markets")
  , (GiftCity, Broker, "broker-api.giftcity.sandbox.in.alpaca.markets")
  , (GiftCity, MarketData, "data.giftcity.sandbox.in.alpaca.markets")
  , (GiftCity, DataStream, "stream.data.giftcity.sandbox.in.alpaca.markets")
  , (GiftCity, Extension, "ext-api.giftcity.sandbox.in.alpaca.markets")
  ]

check :: (Eq a, Show a) => String -> a -> a -> IO ()
check label wanted actual = unless (wanted == actual) $
  die (label ++ " expected " ++ show wanted ++ ", got " ++ show actual)

main :: IO ()
main = do
  let regional = [host | (_,_,host) <- expected]
      production = [prefix <> "." <> BS.drop 9 suffix | host <- regional,
                      let (prefix,suffix) = BS.breakSubstring ".sandbox." host]
      other = ["authx.sandbox.alpaca.markets","broker-api.sandbox.alpaca.markets",
               "data.alpaca.markets","stream.data.alpaca.markets","paper-api.alpaca.markets"]
      origins = map ("https://" <>) (regional ++ production ++ other)
  forM_ expected $ \(region,service,host) -> do
    let choose = selectOrigin region service
        good = "https://" <> host
        label = show (region,service)
    forM_ origins $ \origin ->
      check (label ++ " candidate " ++ show origin)
        (if origin == good then Right host else Left InvalidOrigin) (choose (Just origin))
    forM_ ["http://" <> host,good <> "/",good <> ":443",good <> "?region=other",
           good <> ".invalid",good <> "@fixture.invalid"] $ \origin ->
      check (label ++ " noncanonical origin") (Left InvalidOrigin) (choose (Just origin))
    forM_ [Nothing,Just ""] $ \origin ->
      check (label ++ " absent origin") (Left MissingOrigin) (choose origin)
  forM_ [Europe,UnitedKingdom] $ \region ->
    forM_ (Nothing : map Just origins) $ \origin ->
      check "Extension is GIFT City only" (Left UnsupportedService) (selectOrigin region Extension origin)
  putStrLn "Verified regional origin matrix: EU, UK and GIFT City sandbox hosts with zero fallback"
