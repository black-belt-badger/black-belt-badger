module Main (main) where

import Alpaca.Broker.Accounts (Account (..), AccountStatus (..), ListError (ListDenied, PaginationStalled), LookupError (LookupDenied), listAccounts, lookupAccount)
import Control.Monad (unless)
import Data.Aeson (encode, object, (.=))
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy.Char8 as LBS
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request, host, method, path, port, queryString, secure)
import Network.HTTP.Types.URI (Query, parseQuery)
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (hPutStrLn, stderr)

-- Each entry is one expected GET query and its scripted HTTP status and body.
type Exchange = (Query, Int, BS.ByteString)

fixture :: [String] -> IO ([Exchange], Either ListError [Account])
fixture args = case args of
  [] -> pure ( [([], 200, "[]")], Right [] )
  ["--two-page"] -> pure ( [first, (boundary, 200, page secondRows)]
                         , Right [Account key Nothing | key <- map fst firstRows ++ ["fixture-z", "fixture-a"]] )
  ["--no-progress"] -> pure ( [first, (boundary, 200, fullPage)], Left PaginationStalled )
  ["--unknown-status"] -> pure
    ( [([], 200, statusPage)]
    , Right [ Account "fixture-future" (Just (UnknownStatus "FUTURE_Review-v2"))
            , Account "fixture-active" (Just Active) ]
    )
  ["--list-denial"] -> pure ( [([], 403, "synthetic list denial")], Left ListDenied )
  _ -> die "Usage: broker-accounts-empty-list [--two-page | --no-progress | --unknown-status | --list-denial | --lookup | --lookup-denial]"
  where
    statusPage = LBS.toStrict $ encode
      [ object ["id" .= key, "status" .= value]
      | (key, value) <- [("fixture-future", "FUTURE_Review-v2"), ("fixture-active", "ACTIVE")] :: [(Text, Text)] ]
    fullPage = page firstRows
    first = ([], 200, fullPage)
    boundary = [("created_before", Just "2020-01-02T00:00:00Z")]

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--lookup"] -> lookupExample ([], 200, lookupBody) (Right (Account lookupId (Just Active)))
    ["--lookup-denial"] -> lookupExample ([], 403, "synthetic lookup denial") (Left LookupDenied)
    _ -> listExample args

type Transport = Request -> IO (Int, BS.ByteString)

withScript :: BS.ByteString -> [Exchange] -> (Transport -> IO a) -> IO a
withScript expectedPath exchanges run = do
  calls <- newIORef (0 :: Int)
  let scripted request = do
        index <- atomicModifyIORef' calls (\n -> (n + 1, n))
        unless (secure request && port request == 443
                && host request == "broker-api.sandbox.alpaca.markets"
                && method request == "GET" && path request == expectedPath)
          (die "Unexpected account request method or destination")
        case drop index exchanges of
          [] -> die "Unexpected extra GET"
          (query, status, body) : _ -> do
            let raw = queryString request
            unless (if null query then raw == "" else parseQuery raw == query)
              (die "Unexpected query")
            pure (status, body)

  actual <- run scripted
  count <- readIORef calls
  unless (count == length exchanges) (die "Wrong number of account requests")
  hPutStrLn stderr ((if count == 1 then "Verified one GET " else "Verified two GETs ") ++
                    BS8.unpack expectedPath)
  pure actual

lookupId :: Text
lookupId = "00000000-0000-4000-8000-000000000036"

lookupBody :: BS.ByteString
lookupBody = LBS.toStrict (encode (object ["id" .= lookupId, "status" .= ("ACTIVE" :: Text)]))

lookupExample :: Exchange -> Either LookupError Account -> IO ()
lookupExample exchange expected = do
  key <- maybe (die "Invalid synthetic account UUID") pure (UUID.fromText lookupId)
  actual <- withScript "/v1/accounts/00000000-0000-4000-8000-000000000036" [exchange]
    (\send -> lookupAccount send key)
  unless (actual == expected) (die "Unexpected typed account lookup result")
  either print print actual

listExample :: [String] -> IO ()
listExample args = do
  (exchanges, expected) <- fixture args
  actual <- withScript "/v1/accounts" exchanges listAccounts
  unless (actual == expected) (die "Unexpected typed account-list result")
  case actual of
    Right accounts | args == ["--unknown-status"] ->
      mapM_ (print . accountStatus) accounts
    Right accounts -> LBS.putStrLn (encode (map accountId accounts))
    Left err -> print err

firstRows, secondRows :: [(Text, Text)]
firstRows = [("fixture-" <> Text.pack (show n), "2020-01-03T00:00:00Z") | n <- [999,998..1 :: Int]]
         ++ [("fixture-boundary", "2020-01-02T00:00:00Z")]
secondRows = [ ("fixture-boundary", "2020-01-02T00:00:00Z")
             , ("fixture-z", "2020-01-02T00:00:00Z")
             , ("fixture-a", "2020-01-01T00:00:00Z") ]

page :: [(Text, Text)] -> BS.ByteString
page rows = LBS.toStrict $ encode [object ["id" .= key, "created_at" .= t] | (key, t) <- rows]
