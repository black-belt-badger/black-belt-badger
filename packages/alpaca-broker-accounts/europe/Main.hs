module Main (main) where

import Alpaca.Broker.Accounts
import Control.Monad (unless)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString.Lazy as LBS
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Text (Text)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (host, method, path, port, queryString, redirectCount, requestHeaders, secure)
import System.Exit (die)

check :: Eq a => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected) (die label)

account :: UUID.UUID
account = UUID.fromWords 0 0 0 49

main :: IO ()
main = do
  let euAuth = Just "https://authx.sandbox.eu.alpaca.markets"
      euBroker = Just "https://broker-api.sandbox.eu.alpaca.markets"
      usAuth = Just "https://authx.sandbox.alpaca.markets"
      usBroker = Just "https://broker-api.sandbox.alpaca.markets"
      noCall _ = die "Invalid regional configuration dispatched a request"
      missing (auth, broker) =
        lookupEuSandboxAccount noCall auth broker account >>= check "Missing EU configuration" (Left MissingEuOrigin)
      invalid (auth, broker) =
        lookupEuSandboxAccount noCall auth broker account >>= check "Invalid EU origin pair" (Left InvalidEuOrigin)
  mapM_ missing [(Nothing, Nothing), (Nothing, euBroker), (euAuth, Nothing), (Just "", euBroker), (euAuth, Just "")]
  mapM_ invalid [(usAuth, euBroker), (euAuth, usBroker), (usAuth, usBroker),
                 (Just "https://authx.eu.alpaca.markets", euBroker),
                 (euAuth, Just "https://broker-api.eu.alpaca.markets"),
                 (euAuth, Just "https://data.sandbox.eu.alpaca.markets")]

  let run :: Int -> Value -> IO (Either EuLookupError Account)
      run status body = do
        called <- newIORef False
        result <- lookupEuSandboxAccount (send called) euAuth euBroker account
        readIORef called >>= check "Missing EU GET" True
        pure result
        where
          send called request = do
            readIORef called >>= check "Unexpected retry or fallback" False
            writeIORef called True
            check "EU account route, origin, and headers"
              ("GET", "broker-api.sandbox.eu.alpaca.markets", True, 443, 0,
               "/v1/accounts/00000000-0000-0000-0000-000000000031", "", [])
              (method request, host request, secure request, port request, redirectCount request,
               path request, queryString request, requestHeaders request)
            pure (status, LBS.toStrict (encode body))
      report key = object ["id" .= key, "status" .= ("ACTIVE" :: Text),
                           "currency" .= ("EUR" :: Text), "enabled_assets" .= (["us_equity"] :: [Text])]
  run 200 (report account) >>= check "Synthetic EU account identity and status"
    (Right (Account (UUID.toText account) (Just Active)))
  run 200 (report UUID.nil) >>= check "Wrong EU account identity" (Left (EuLookupFailed InvalidLookupResponse))
  run 403 (object []) >>= check "EU denial stops without fallback" (Left (EuLookupFailed LookupDenied))
  run 302 (object []) >>= check "EU redirect stops without fallback" (Left (EuLookupFailed (LookupStatus 302)))
  putStrLn "Verified EU account routing: explicit EU sandbox pair, one GET, zero US fallback"
