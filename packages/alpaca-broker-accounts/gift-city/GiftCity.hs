module GiftCity
  ( Transport, Surface(..), Fault(..), AssetState(..), BuyList(..), View, readView, assess ) where

import Alpaca.Broker.Request (httpsGet)
import Control.Monad (unless)
import Data.Aeson (FromJSON(parseJSON), eitherDecodeStrict', withObject, (.:))
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import Network.HTTP.Client (Request)

type Transport = Request -> IO (Int, ByteString)
data Surface = BrokerAssets | BlockedSymbols deriving (Eq, Show)
data Fault = MissingOrigin | InvalidOrigin | ReadFailed Surface Int | InvalidResponse Surface
  deriving (Eq, Show)
data AssetState = AssetState Text Bool deriving (Eq, Show)
data BuyList = BlockedForBuy | AllowedByList | UnknownSymbol deriving (Eq, Show)
data View = View (Map.Map Text AssetState) (Set.Set Text)

data Asset = Asset Text AssetState
instance FromJSON Asset where
  parseJSON = withObject "Broker asset" $ \row -> Asset
    <$> row .: "symbol" <*> (AssetState <$> row .: "status" <*> row .: "tradable")

newtype Blocks = Blocks [Text]
instance FromJSON Blocks where
  parseJSON = withObject "GIFT City blocked symbols" $ \row -> Blocks <$> row .: "blocked_symbols"

-- Separate trusted transports may attach their own role-specific credentials.
-- This fixture builds only the two read requests and handles no secrets.
readView :: Transport -> Transport -> Maybe ByteString -> Maybe ByteString -> IO (Either Fault View)
readView broker extension brokerOrigin extOrigin = case (brokerOrigin, extOrigin) of
  (Just b, Just e)
    | BS.null b || BS.null e -> pure (Left MissingOrigin)
    | b == "https://" <> brokerHost && e == "https://" <> extHost -> do
        assets <- readJSON BrokerAssets broker (httpsGet brokerHost "/v1/assets")
        case assets >>= catalog of
          Left err -> pure (Left err)
          Right indexed -> do
            blocked <- readJSON BlockedSymbols extension (httpsGet extHost "/v1/blocked-symbols")
            pure $ do
              Blocks symbols <- blocked
              let unique = Set.fromList symbols
              unless (Set.toAscList unique == symbols && all validSymbol symbols)
                (Left (InvalidResponse BlockedSymbols))
              pure (View indexed unique)
    | otherwise -> pure (Left InvalidOrigin)
  _ -> pure (Left MissingOrigin)
  where
    brokerHost = "broker-api.giftcity.sandbox.in.alpaca.markets"
    extHost = "ext-api.giftcity.sandbox.in.alpaca.markets"
    catalog rows = do
      let indexed = Map.fromList [(key,state) | Asset key state <- rows]
      unless (Map.size indexed == length rows && all validSymbol (Map.keys indexed))
        (Left (InvalidResponse BrokerAssets))
      pure indexed
    validSymbol symbol = not (T.null symbol) && T.strip symbol == symbol

readJSON :: FromJSON a => Surface -> Transport -> Request -> IO (Either Fault a)
readJSON surface send request = do
  (status, body) <- send request
  pure $ if status /= 200 then Left (ReadFailed surface status)
    else either (const (Left (InvalidResponse surface))) Right (eitherDecodeStrict' body)

-- Absence from the blocked list does not imply tradability or authorization.
assess :: View -> Text -> (Maybe AssetState, BuyList)
assess (View assets blocked) symbol =
  let asset = Map.lookup symbol assets
      restriction | Set.member symbol blocked = BlockedForBuy
                  | Just _ <- asset = AllowedByList
                  | otherwise = UnknownSymbol
  in (asset, restriction)
