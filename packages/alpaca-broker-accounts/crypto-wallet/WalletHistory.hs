module WalletHistory
  ( Transport, Chain(..), Wallet(..), Transfer(..), Direction(..), Status(..), Fault(..)
  , readWallets, readTransfers ) where

import Alpaca.Broker.Request (sandboxGet)
import Data.Aeson (Value, eitherDecodeStrict', withObject, (.:), (.:?))
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time (UTCTime)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request)

type Transport = Request -> IO (Int, ByteString)
data Chain = Ethereum | Solana deriving (Eq, Show)
data Wallet = Wallet Chain Text (Maybe Text) UTCTime deriving Eq
data Direction = Incoming | Outgoing deriving (Eq, Show)
data Status = Processing | Failed | Complete | UnrecognizedStatus Text deriving (Eq, Show)
-- Only the USDC fixture slice. The amount is in millionths of USDC.
data Transfer = Transfer UUID.UUID Chain Direction Status Integer deriving (Eq, Show)
data Fault = ReadStatus Int | Oversized | InvalidResponse | UnsupportedChain Text | UnsupportedAsset Text
           | InvalidAmount deriving (Eq, Show)

chain :: Text -> Either Fault Chain
chain "ETH" = Right Ethereum
chain "SOL" = Right Solana
chain other = Left (UnsupportedChain other)

readWallets :: Transport -> UUID.UUID -> IO (Either Fault [Wallet])
readWallets send owner = readRows send owner "" $ withObject "wallet" $ \row -> do
  network <- row .: "chain"
  address <- row .: "address"
  asset <- row .:? "asset"
  created <- row .: "created_at"
  pure $ Wallet <$> chain network <*> pure address <*> pure asset <*> pure created

readTransfers :: Transport -> UUID.UUID -> IO (Either Fault [Transfer])
readTransfers send owner = readRows send owner "/transfers" $ withObject "crypto transfer" $ \row -> do
  key <- row .: "id"
  network <- row .: "chain"
  asset <- row .: "asset"
  direction <- row .: "direction"
  status <- row .: "status"
  amount <- row .: "amount"
  pure $ do
    network' <- chain network
    if asset /= "USDC" then Left (UnsupportedAsset asset) else
      Transfer key network' <$> side direction <*> pure (lifecycle status) <*> units amount
  where
    side :: Text -> Either Fault Direction
    side "INCOMING" = Right Incoming
    side "OUTGOING" = Right Outgoing
    side _ = Left InvalidResponse
    lifecycle "PROCESSING" = Processing
    lifecycle "FAILED" = Failed
    lifecycle "COMPLETE" = Complete
    lifecycle other = UnrecognizedStatus other

-- Deliberately omit the asset query: it can provision a wallet on this GET.
readRows :: Transport -> UUID.UUID -> ByteString -> (Value -> Parser (Either Fault a))
         -> IO (Either Fault [a])
readRows send owner suffix parseRow = do
  (status, body) <- send (sandboxGet ("/v1/accounts/" <> UUID.toASCIIBytes owner <> "/wallets" <> suffix))
  pure $ if status /= 200 then Left (ReadStatus status)
    else if BS.length body > 16384 then Left Oversized
    else case eitherDecodeStrict' body of
      Right rows -> traverse (either (const (Left InvalidResponse)) id . parseEither parseRow) rows
      Left _ -> Left InvalidResponse

units :: Text -> Either Fault Integer
units input = case T.splitOn "." input of
  [whole] -> scaled whole ""
  [whole, fraction] | not (T.null fraction) && T.length fraction <= 6 -> scaled whole fraction
  _ -> Left InvalidAmount
  where
    scaled whole fraction
      | not (T.null whole) && T.all digit whole && T.all digit fraction && total > 0 = Right total
      | otherwise = Left InvalidAmount
      where total = T.foldl' (\n c -> n * 10 + toInteger (fromEnum c - fromEnum '0')) 0
                      (whole <> T.justifyLeft 6 '0' fraction)
    digit c = c >= '0' && c <= '9'
