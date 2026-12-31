module Tokenization
  ( Transport, Catalog, Observation(..), State(..), Fault(..), decodeCatalog, readStatus ) where

import Alpaca.Broker.Request (sandboxGet)
import Control.Monad (unless)
import Data.Aeson (FromJSON(parseJSON), eitherDecodeStrict', withObject, withText, (.:), (.:?))
import Data.ByteString (ByteString)
import Data.Text (Text)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request)

type Transport = Request -> IO (Int, ByteString)
data Fault = InvalidCatalog | ReadStatus Int | InvalidResponse | WrongIdentity | UnmappedAsset deriving (Eq, Show)
data Mapping = Mapping Text Text [Text]
instance FromJSON Mapping where
  parseJSON = withObject "issuer token" $ \row -> Mapping <$> row .: "underlying" <*> row .: "token" <*> row .: "networks"

newtype Tokens = Tokens [Mapping]
instance FromJSON Tokens where
  parseJSON = withObject "issuer catalog" $ \row -> Tokens <$> row .: "tokens"

data Catalog = Catalog Text [Mapping]

-- The issuer label is fixture context; the issuer's catalog body does not carry it.
decodeCatalog :: Text -> ByteString -> Either Fault Catalog
decodeCatalog issuer body = case eitherDecodeStrict' body of
  Right (Tokens rows) -> Right (Catalog issuer rows)
  Left _ -> Left InvalidCatalog

data State = Pending | Completed | Rejected | UnknownState Text deriving (Eq, Show)
instance FromJSON State where
  parseJSON = withText "tokenization status" $ \state -> pure $ case state of
    "pending" -> Pending
    "completed" -> Completed
    "rejected" -> Rejected
    other -> UnknownState other

data Observation = Observation
  { requestKind :: Text
  , underlying :: Text
  , token :: Text
  , network :: Text
  , requestState :: State
  , transferState :: Maybe State
  } deriving (Eq, Show)

data Wire = Wire UUID.UUID Text Observation
instance FromJSON Wire where
  parseJSON = withObject "tokenization request" $ \row ->
    Wire <$> row .: "tokenization_request_id" <*> row .: "issuer" <*>
      (Observation <$> row .: "type" <*> row .: "underlying_symbol" <*> row .: "token_symbol"
        <*> row .: "network" <*> row .: "status" <*> row .:? "transfer_status")

readStatus :: Transport -> Catalog -> UUID.UUID -> UUID.UUID -> IO (Either Fault Observation)
readStatus send (Catalog issuer rows) owner key = do
  let route = "/v1/accounts/" <> UUID.toASCIIBytes owner <>
              "/tokenization/requests/" <> UUID.toASCIIBytes key
  (code, body) <- send (sandboxGet route)
  pure $ if code /= 200 then Left (ReadStatus code) else do
    Wire ident label status <- either (const (Left InvalidResponse)) Right (eitherDecodeStrict' body)
    unless (ident == key) (Left WrongIdentity)
    let matches (Mapping asset symbol chains) =
          underlying status == asset && token status == symbol && network status `elem` chains
    unless (label == issuer && any matches rows) (Left UnmappedAsset)
    pure status
