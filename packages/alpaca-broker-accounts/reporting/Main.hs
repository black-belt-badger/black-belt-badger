module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as B8
import qualified Data.ByteString.Lazy as LBS
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Text (Text)
import Data.Time (Day, fromGregorian)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request, host, method, path, port, queryString, redirectCount, requestHeaders, secure)
import Network.HTTP.Types.URI (Query, parseQuery)
import Reporting
import System.Exit (die)

-- Only fixture labels reach stderr on assertion failure.
check :: Eq a => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected) (die label)

owner, statementId, confirmationId :: UUID.UUID
owner = UUID.fromWords 0 0 0 390
statementId = UUID.fromWords 0 0 0 391
confirmationId = UUID.fromWords 0 0 0 392

jan, feb :: Int -> Day
jan = fromGregorian 2026 1
feb = fromGregorian 2026 2

docRow :: UUID.UUID -> Text -> Day -> Value
docRow key kind day = object ["id" .= key, "type" .= kind, "date" .= day,
                              "name" .= ("fixture-private-name" :: Text),
                              "sub_type" .= ("fixture-private-subtype" :: Text)]

activity :: UUID.UUID -> Text -> Text -> Value
activity key ident kind = object ["id" .= ident, "account_id" .= key, "activity_type" .= kind]

data Target = Broker BS.ByteString Query | Storage

signedLink :: BS.ByteString
signedLink = "https://documents.example.invalid/fixture-private-object?signature=fixture-private-query"

-- Every scripted exchange must be made once. The caller must consume exactly
-- the specified chunks; an unread tail or an extra pull fails the fixture.
exchange :: Target -> Int -> Maybe BS.ByteString -> [Either Fault BS.ByteString]
         -> (Transport -> IO a) -> IO a
exchange target status location chunks run = do
  called <- newIORef False
  remaining <- newIORef chunks
  let pull = do
        pending <- readIORef remaining
        case pending of
          [] -> die "Unexpected body read"
          x:xs -> writeIORef remaining xs >> pure x
      send req = do
        readIORef called >>= check "Unexpected extra GET" False
        writeIORef called True
        checkRequest target req
        pure (Reply status location pull)
  value <- run send
  readIORef called >>= check "Missing GET" True
  readIORef remaining >>= check "Unconsumed response chunks" []
  pure value

checkRequest :: Target -> Request -> IO ()
checkRequest target req = do
  let (origin, route, query, headers) = case target of
        Broker p q -> ("broker-api.sandbox.alpaca.markets", p, q, [("Authorization","Bearer fixture-private-token")])
        Storage -> ("documents.example.invalid", "/fixture-private-object", [("signature",Just "fixture-private-query")], [])
  check "Unexpected request or forwarded credential"
    ("GET", True, 443, 0, origin, route, query, headers)
    (method req, secure req, port req, redirectCount req, host req, path req, parseQuery (queryString req), requestHeaders req)

withFixtureBearer :: Transport -> Transport
withFixtureBearer send req = send req { requestHeaders = [("Authorization", "Bearer fixture-private-token")] }

noCall :: Transport
noCall _ = die "Unexpected transport call"

docPath :: BS.ByteString
docPath = "/v1/accounts/00000000-0000-0000-0000-000000000186/documents"

documentQuery :: Day -> Day -> Target
documentQuery start end = Broker docPath [("start", Just (B8.pack (show start))), ("end", Just (B8.pack (show end)))]

json :: [Value] -> [Either Fault BS.ByteString]
json rows = [Right (LBS.toStrict (encode rows)), Right ""]

documents :: Day -> Day -> [Either Fault BS.ByteString] -> IO (Either Fault [Document])
documents start end chunks = exchange (documentQuery start end) 200 Nothing chunks $ \send ->
  listDocuments (withFixtureBearer send) owner start end

activities :: [Value] -> IO (Either Fault [ActivityKind])
activities rows =
  exchange (Broker "/v1/accounts/activities" [("account_id", Just (UUID.toASCIIBytes owner)),
            ("date", Just "2026-02-01"), ("page_size", Just "10")]) 200 Nothing (json rows) $ \send ->
    listActivities (withFixtureBearer send) owner (feb 1)

main :: IO ()
main = do
  let statement = Document owner statementId Statement (jan 31)
      confirmation = Document owner confirmationId Confirmation (feb 1)
      first = docRow statementId "account_statement" (jan 31)
      lastDay = docRow confirmationId "trade_confirmation" (feb 1)
  documents (jan 31) (feb 1) (json []) >>= check "Empty document inventory" (Right [])
  docs <- documents (jan 31) (feb 1) (json [first,lastDay])
  check "Inclusive document date endpoints and metadata" (Right [statement,confirmation]) docs
  (selected, selectedConfirm) <- case docs of
    Right [doc,confirm] -> pure (doc,confirm)
    _ -> die "Missing selected document"
  documents (feb 1) (feb 1) (json [lastDay]) >>= check "Single-day inventory" (Right [confirmation])
  mapM_ (\day -> documents (jan 31) (feb 1) (json [docRow statementId "account_statement" day])
         >>= check "Outside date range" (Left InvalidMetadata)) [jan 30,feb 2]
  listDocuments noCall owner (feb 1) (jan 31) >>= check "Reversed interval" (Left InvalidRange)

  activities [] >>= check "Empty activity inventory" (Right [])
  let trade = activity owner "fixture-private-fill" "FILL"
  activities [trade, activity owner "fixture-private-div" "DIV"] >>= check "Activity inventory" (Right [Trade, OtherActivity])
  activities [activity confirmationId "fixture-private-other" "DIV"] >>= check "Activity scope" (Left WrongAccount)
  activities (replicate 10 trade) >>= check "Truncated activity inventory" (Left IncompleteInventory)

  let padded = "[]" <> BS.replicate (metadataLimit - 2) 32
  documents (feb 1) (feb 1) [Right padded,Right ""] >>= check "Metadata exact limit" (Right [])
  documents (feb 1) (feb 1) [Right padded,Right " "] >>= check "Oversized metadata" (Left ResponseTooLarge)
  badJson <- documents (feb 1) (feb 1) [Right "fixture-private-malformed",Right ""]
  check "Malformed metadata" (Left InvalidMetadata) badJson

  let route = Broker (docPath <> "/00000000-0000-0000-0000-000000000187/download") []
      redirected code chunks = exchange route 301 (Just signedLink) [] $ \broker ->
        exchange Storage code Nothing chunks $ \storage -> download (withFixtureBearer broker) storage selected
      stopped code dest = exchange route code dest [] $ \broker -> download (withFixtureBearer broker) noCall selected
      prefix = "%PDF-1.4 fixture-private-content\n"
      suffix = BS.replicate (downloadLimit - BS.length prefix) 32
  redirected 200 [Right prefix,Right suffix,Right ""] >>= check "Exact PDF byte limit" (Right downloadLimit)
  let confirmRoute = Broker (docPath <> "/00000000-0000-0000-0000-000000000188/download") []
  confirmSize <- exchange confirmRoute 301 (Just signedLink) [] $ \broker ->
    exchange Storage 200 Nothing [Right prefix,Right ""] $ \storage ->
      download (withFixtureBearer broker) storage selectedConfirm
  check "Confirmation download receipt" (Right (BS.length prefix)) confirmSize
  over <- redirected 200 [Right prefix,Right suffix,Right "!"]
  check "Oversized download" (Left ResponseTooLarge) over
  redirected 200 [Right ""] >>= check "Empty file" (Left EmptyDownload)
  failed <- redirected 200 [Right prefix, Left ReadFailed]
  check "Interrupted body" (Left ReadFailed) failed
  denied <- redirected 403 []
  check "Storage failure" (Left DownloadFailed) denied
  stopped 404 Nothing >>= check "Missing document" (Left DownloadMissing)
  badRedirect <- stopped 301 (Just "https://other.invalid/private?signature=fixture-private-other")
  check "Unapproved redirect" (Left InvalidRedirect) badRedirect
  stopped 301 Nothing >>= check "Missing location" (Left InvalidRedirect)
  -- Exercise the same error rendering emitted as CLI diagnostics. The shell
  -- verifier independently compares the entire combined output to its allowlist.
  either print (const (die "Expected redacted metadata failure")) badJson
  mapM_ (either print (const (die "Expected redacted failure"))) [over,failed,denied,badRedirect]
  putStrLn "Verified fictional activities, document dates, bounded downloads and redacted failures"
