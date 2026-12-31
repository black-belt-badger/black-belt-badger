-- | Allowlisted sandbox routing. This table describes origins and does not
-- authorize products, accounts, credentials or subscriptions.
module Alpaca.Broker.Region (Region(..), Service(..), OriginError(..), selectOrigin) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as BS

data Region = Europe | UnitedKingdom | GiftCity deriving (Eq, Show)
data Service = AuthX | Broker | MarketData | DataStream | Extension deriving (Eq, Show)
data OriginError = MissingOrigin | InvalidOrigin | UnsupportedService deriving (Eq, Show)

selectOrigin :: Region -> Service -> Maybe ByteString -> Either OriginError ByteString
selectOrigin region service supplied = case sandboxHost region service of
  Nothing -> Left UnsupportedService
  Just host -> case supplied of
    Nothing -> Left MissingOrigin
    Just origin
      | BS.null origin -> Left MissingOrigin
      | origin == "https://" <> host -> Right host
      | otherwise -> Left InvalidOrigin

sandboxHost :: Region -> Service -> Maybe ByteString
sandboxHost region service = case service of
  AuthX -> Just ("authx." <> suffix)
  Broker -> Just ("broker-api." <> suffix)
  MarketData -> Just ("data." <> suffix)
  DataStream -> Just ("stream.data." <> suffix)
  Extension -> case region of
    GiftCity -> Just ("ext-api." <> suffix)
    _ -> Nothing
  where
    suffix = case region of
      Europe -> "sandbox.eu.alpaca.markets"
      UnitedKingdom -> "sandbox.uk.alpaca.markets"
      GiftCity -> "giftcity.sandbox.in.alpaca.markets"
