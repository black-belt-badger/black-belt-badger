module Offerings
  ( Transport, Availability(..), Offering(..), Page(..), Fault(..)
  , AccountEvidence(..), Window(..), Assessment(..), assess, listPage, readOffering ) where

import Alpaca.Broker.Request (sandboxGet)
import Data.Aeson (FromJSON(parseJSON), eitherDecodeStrict', withObject, withText, (.:), (.:?))
import Data.ByteString (ByteString)
import Data.Char (isControl)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import Data.Time (UTCTime)
import Network.HTTP.Client (Request, setQueryString)
import Network.HTTP.Types.URI (urlEncode)

type Transport = Request -> IO (Int, ByteString)
data Fault = ReadStatus Int | InvalidResponse | InvalidReference | WrongOffering deriving (Eq, Show)
data Availability = Available | Upcoming | Closed | UnknownAvailability Text deriving (Eq, Show)
instance FromJSON Availability where
  parseJSON = withText "IPO availability" $ \value -> pure $ case value of
    "available" -> Available
    "not_available" -> Upcoming
    "closed" -> Closed
    other -> UnknownAvailability other

data Offering = Offering
  { reference :: Text
  , name :: Text
  , ticker :: Maybe Text
  , offeringType :: Text
  , availability :: Availability
  , minPrice :: Text
  , maxPrice :: Text
  , noNewOrders :: Bool
  , withdrawalExpiry :: Maybe UTCTime
  } deriving (Eq, Show)
instance FromJSON Offering where
  parseJSON = withObject "offering" $ \row -> Offering
    <$> row .: "ipo_reference" <*> row .: "name" <*> row .:? "ticker_symbol" <*> row .: "offering_type"
    <*> row .: "availability" <*> row .: "min_price" <*> row .: "max_price" <*> row .: "no_new_orders"
    <*> row .:? "sixty_minute_expiration_time"

data Page = Page [Offering] (Maybe Text) deriving (Eq, Show)
instance FromJSON Page where
  parseJSON = withObject "offering page" $ \row -> Page <$> row .: "data" <*> row .: "next_page_token"

newtype Detail = Detail Offering
instance FromJSON Detail where
  parseJSON = withObject "offering detail" $ \row -> Detail <$> row .: "data"

-- Account evidence comes from the caller's separate fixture. A public
-- offering snapshot does not report account permissions or reserve shares.
data AccountEvidence = FixtureEligible | Restricted | EligibilityUnknown deriving (Eq, Show)
data Window = NewEntryOpen | NotYetOpen | OfferingClosed | NewEntryStopped | WindowUnknown deriving (Eq, Show)
data Assessment = Assessment Window AccountEvidence deriving (Eq, Show)

assess :: Offering -> AccountEvidence -> Assessment
assess offering = Assessment window
  where
    window = case availability offering of
      Closed -> OfferingClosed
      Upcoming -> NotYetOpen
      Available | noNewOrders offering -> NewEntryStopped
                | otherwise -> NewEntryOpen
      UnknownAvailability _ -> WindowUnknown

-- Fetch exactly one page. Pass the server's next token to another explicit read.
listPage :: Transport -> Maybe Text -> IO (Either Fault Page)
listPage send token =
  readResponse send (setQueryString query (sandboxGet "/v1/ipos"))
  where
    query = [("limit", Just "2")] ++ [("page_token", Just (encodeUtf8 key)) | Just key <- [token]]

readOffering :: Transport -> Text -> IO (Either Fault Offering)
readOffering send key
  | T.null (T.strip key) || key `elem` [".", ".."] || T.any isControl key = pure (Left InvalidReference)
  | otherwise = do
      result <- readResponse send (sandboxGet ("/v1/ipos/" <> urlEncode True (encodeUtf8 key)))
      pure $ do
        Detail offering <- result
        if reference offering == key then Right offering else Left WrongOffering

readResponse :: FromJSON a => Transport -> Request -> IO (Either Fault a)
readResponse send request = do
  (status, body) <- send request
  pure $ if status /= 200 then Left (ReadStatus status)
    else either (const (Left InvalidResponse)) Right (eitherDecodeStrict' body)
