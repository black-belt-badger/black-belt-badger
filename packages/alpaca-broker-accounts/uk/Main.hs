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
account = UUID.fromWords 0 0 0 50

main :: IO ()
main = do
  let ukAuth = Just "https://authx.sandbox.uk.alpaca.markets"
      ukBroker = Just "https://broker-api.sandbox.uk.alpaca.markets"
      euAuth = Just "https://authx.sandbox.eu.alpaca.markets"
      euBroker = Just "https://broker-api.sandbox.eu.alpaca.markets"
      usAuth = Just "https://authx.sandbox.alpaca.markets"
      usBroker = Just "https://broker-api.sandbox.alpaca.markets"
      noCall _ = die "Invalid regional configuration dispatched a request"
      missing (auth, broker) =
        lookupUkSandboxAccount noCall auth broker account >>= check "Missing UK configuration" (Left MissingUkOrigin)
      invalid (auth, broker) =
        lookupUkSandboxAccount noCall auth broker account >>= check "Invalid UK origin pair" (Left InvalidUkOrigin)
  mapM_ missing [(Nothing, Nothing), (Nothing, ukBroker), (ukAuth, Nothing), (Just "", ukBroker), (ukAuth, Just "")]
  mapM_ invalid [(euAuth, ukBroker), (ukAuth, euBroker), (euAuth, euBroker),
                 (Just "https://authx.sandbox.uk.alpaca.markets/", ukBroker),
                 (usAuth, ukBroker), (ukAuth, usBroker), (usAuth, usBroker),
                 (Just "https://authx.uk.alpaca.markets", ukBroker),
                 (ukAuth, Just "https://broker-api.uk.alpaca.markets"),
                 (ukAuth, Just "https://data.sandbox.uk.alpaca.markets")]

  let run :: Int -> Value -> IO (Either UkLookupError Account)
      run status body = do
        called <- newIORef False
        result <- lookupUkSandboxAccount (send called) ukAuth ukBroker account
        readIORef called >>= check "Missing UK GET" True
        pure result
        where
          send called request = do
            readIORef called >>= check "Unexpected retry or fallback" False
            writeIORef called True
            check "UK account route, origin, and headers"
              ("GET", "broker-api.sandbox.uk.alpaca.markets", True, 443, 0,
               "/v1/accounts/00000000-0000-0000-0000-000000000032", "", [])
              (method request, host request, secure request, port request, redirectCount request,
               path request, queryString request, requestHeaders request)
            pure (status, LBS.toStrict (encode body))
      report key = object ["id" .= key, "status" .= ("ACTIVE" :: Text),
                           "currency" .= ("GBP" :: Text), "enabled_assets" .= (["us_equity"] :: [Text])]
  run 200 (report account) >>= check "Synthetic UK account identity and status"
    (Right (Account (UUID.toText account) (Just Active)))
  run 200 (report UUID.nil) >>= check "Wrong UK account identity" (Left (UkLookupFailed InvalidLookupResponse))
  run 403 (object []) >>= check "UK denial stops without fallback" (Left (UkLookupFailed LookupDenied))
  run 302 (object []) >>= check "UK redirect stops without fallback" (Left (UkLookupFailed (LookupStatus 302)))
  putStrLn "Verified UK account routing: explicit UK sandbox pair, one GET, zero cross-region fallback"
