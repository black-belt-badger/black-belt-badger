-- Private offline consumer. A scripted transport owns the response stream.
module Reporting
  ( Reply(..), Transport, Fault(..), Document(..), Kind(..), ActivityKind(..)
  , listDocuments, listActivities, download, metadataLimit, downloadLimit
  ) where

import Alpaca.Broker.Request (sandboxGet)
import Control.Monad (unless)
import Data.Aeson (FromJSON(parseJSON), eitherDecodeStrict', withObject, withText, (.:))
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as B8
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time (Day)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request, host, parseRequest, port, redirectCount, requestHeaders, secure, setQueryString)

data Fault = InvalidRange | InvalidMetadata | WrongAccount | IncompleteInventory
           | ResponseTooLarge | DownloadMissing | DownloadFailed | ReadFailed
           | InvalidRedirect | EmptyDownload deriving (Eq, Show)

-- Nothing in an error or printable diagnostic carries a URL, identifier or body.
data Reply = Reply Int (Maybe ByteString) (IO (Either Fault ByteString))
type Transport = Request -> IO Reply

metadataLimit, downloadLimit :: Int
metadataLimit = 4096
downloadLimit = 1024

-- An empty chunk marks EOF. Stop pulling as soon as the aggregate budget is exceeded.
consume :: Int -> (a -> ByteString -> a) -> a -> IO (Either Fault ByteString) -> IO (Either Fault (Int, a))
consume limit step initial pull = loop 0 initial
  where
    loop used acc = do
      chunk <- pull
      case chunk of
        Left err -> pure (Left err)
        Right bytes
          | BS.null bytes -> pure (Right (used, acc))
          | BS.length bytes > limit - used -> pure (Left ResponseTooLarge)
          | otherwise -> let next = step acc bytes in next `seq` loop (used + BS.length bytes) next

metadata :: FromJSON a => Transport -> Request -> IO (Either Fault [a])
metadata send req = do
  Reply status _ pull <- send req
  if status /= 200 then pure (Left InvalidMetadata) else do
    body <- consume metadataLimit (flip (:)) [] pull
    pure $ do
      (_, chunks) <- body
      either (const (Left InvalidMetadata)) Right (eitherDecodeStrict' (BS.concat (reverse chunks)))

data Kind = Statement | Confirmation | OtherDocument deriving (Eq, Show)
instance FromJSON Kind where
  parseJSON = withText "document type" $ \t -> pure $ case t of
    "account_statement" -> Statement
    "trade_confirmation" -> Confirmation
    _ -> OtherDocument

-- Free-form names and subtypes are deliberately absent from the projection.
data Document = Document { documentOwner :: UUID.UUID, documentId :: UUID.UUID, documentKind :: Kind, documentDate :: Day } deriving Eq
data WireDocument = WireDocument UUID.UUID Kind Day
instance FromJSON WireDocument where
  parseJSON = withObject "document" $ \o -> WireDocument <$> o .: "id" <*> o .: "type" <*> o .: "date"

documentsPath :: UUID.UUID -> ByteString
documentsPath account = "/v1/accounts/" <> UUID.toASCIIBytes account <> "/documents"

listDocuments :: Transport -> UUID.UUID -> Day -> Day -> IO (Either Fault [Document])
listDocuments send account start end
  | start > end = pure (Left InvalidRange)
  | otherwise = do
      let query = [("start", Just (B8.pack (show start))), ("end", Just (B8.pack (show end)))]
      result <- metadata send (setQueryString query (sandboxGet (documentsPath account)))
      pure $ do
        rows <- result
        unless (all (\(WireDocument _ _ day) -> day >= start && day <= end) rows) (Left InvalidMetadata)
        pure [Document account key kind day | WireDocument key kind day <- rows]

data ActivityKind = Trade | OtherActivity deriving (Eq, Show)
data Activity = Activity UUID.UUID ActivityKind
instance FromJSON Activity where
  parseJSON = withObject "activity" $ \o -> do
    key <- o .: "id"
    unless (not (T.null key)) (fail "Empty activity identifier")
    owner <- o .: "account_id"
    kind <- o .: "activity_type"
    pure (Activity owner (if kind == ("FILL" :: Text) then Trade else OtherActivity))

-- A single date-filtered page is enough for the fixture. Refuse an ambiguous full page.
listActivities :: Transport -> UUID.UUID -> Day -> IO (Either Fault [ActivityKind])
listActivities send owner day = do
  let query = [("account_id", Just (UUID.toASCIIBytes owner)), ("date", Just (B8.pack (show day))),
               ("page_size", Just "10")]
  result <- metadata send (setQueryString query (sandboxGet "/v1/accounts/activities"))
  pure $ do
    rows <- result
    unless (all (\(Activity key _) -> key == owner) rows) (Left WrongAccount)
    unless (length rows < 10) (Left IncompleteInventory)
    pure [kind | Activity _ kind <- rows]

-- Only the fictional storage origin can receive the second scripted GET. Start
-- with a fresh request and use a separate transport with no Broker credentials.
download :: Transport -> Transport -> Document -> IO (Either Fault Int)
download broker storage doc = do
  let path = documentsPath (documentOwner doc) <> "/" <> UUID.toASCIIBytes (documentId doc) <> "/download"
  Reply status location _ <- broker (sandboxGet path)
  case status of
    404 -> pure (Left DownloadMissing)
    301 -> case location >>= storageRequest of
      Nothing -> pure (Left InvalidRedirect)
      Just req -> do
        Reply code _ pull <- storage req
        if code /= 200 then pure (Left DownloadFailed) else do
          result <- consume downloadLimit (\() _ -> ()) () pull
          pure $ case result of
            Right (0, ()) -> Left EmptyDownload
            _ -> fst <$> result
    _ -> pure (Left DownloadFailed)

storageRequest :: ByteString -> Maybe Request
storageRequest url = do
  unless (BS.length url <= 2048 && "https://documents.example.invalid/" `BS.isPrefixOf` url) Nothing
  req <- parseRequest (B8.unpack url)
  unless (secure req && port req == 443 && host req == "documents.example.invalid"
          && null (requestHeaders req)) Nothing
  pure req { redirectCount = 0 }
