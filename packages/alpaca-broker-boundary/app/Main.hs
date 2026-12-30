module Main (main) where

import AccountRead (ReadError(..), readAccount)
import Alpaca.Broker.Accounts (Account(..), AccountStatus(..), LookupError(..))
import qualified Alpaca.Broker.AuthX as Auth
import Control.Concurrent.STM (atomically, newTVarIO, readTVar, writeTVar)
import Control.Monad (unless)
import Data.ByteString (ByteString)
import Data.IORef (newIORef, readIORef, writeIORef)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (host, method, path, port, queryString, redirectCount, requestHeaders, secure)
import System.Exit (die)

check :: Eq a => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected) (die label)

require :: Either Auth.AuthError a -> IO a
require = either (die . show) pure

data Exchange = Issue (Maybe ByteString) | Get UUID.UUID ByteString Int ByteString

main :: IO ()
main = do
  let a = UUID.fromWords 0 0 0 1
      b = UUID.fromWords 0 0 0 2
      one = "BOUNDARY_PRIVATE_FIRST"
      two = "BOUNDARY_PRIVATE_SECOND"
      body key state = "{\"id\":\"" <> UUID.toASCIIBytes key <> "\",\"status\":\"" <> state <> "\"}"
      ok key state = Right (Account (UUID.toText key) (Just state))
  queue <- newIORef [Issue (Just one), Get a one 200 (body a "ACTIVE"),
                     Get b one 200 (body b "REJECTED"), Issue (Just two), Get b two 200 (body b "REJECTED"),
                     Get a two 200 (body b "REJECTED"), Get a two 403 "BOUNDARY_PRIVATE_DENIAL",
                     Get b two 429 "BOUNDARY_PRIVATE_THROTTLED", Issue Nothing]
  let next = do
        pending <- readIORef queue
        case pending of
          [] -> die "Unexpected extra exchange"
          x:xs -> writeIORef queue xs >> pure x
      issuer req = do
        check "Unexpected token route" ("POST","authx.sandbox.alpaca.markets","/v1/oauth2/token",True,443,0)
          (method req,host req,path req,secure req,port req,redirectCount req)
        next >>= \exchange -> case exchange of
          Issue (Just bearer) -> pure (Auth.TokenResponse 200 ("{\"token_type\":\"Bearer\",\"expires_in\":10,\"access_token\":\"" <> bearer <> "\"}"))
          Issue Nothing -> pure (Auth.TokenResponse 503 "BOUNDARY_PRIVATE_UNAVAILABLE")
          _ -> die "Unexpected token exchange"
      broker req = next >>= \exchange -> case exchange of
        Get key bearer status response -> do
          check "Unexpected account GET" ("GET","broker-api.sandbox.alpaca.markets",True,443,0,
              "/v1/accounts/" <> UUID.toASCIIBytes key,"",[("Authorization","Bearer " <> bearer)])
            (method req,host req,secure req,port req,redirectCount req,path req,queryString req,requestHeaders req)
          pure (status,response)
        _ -> die "Unexpected Broker dispatch"

  clock <- newTVarIO 0
  partner <- require (Auth.mkCorrespondent "fixture-correspondent")
  other <- require (Auth.mkCorrespondent "fixture-other")
  credentials <- require (Auth.mkCredentials "BOUNDARY_PRIVATE_ID" "BOUNDARY_PRIVATE_SECRET")
  let (issuerOrigin, brokerOrigin) = Auth.origins Auth.Sandbox
  config <- require (Auth.mkConfig Auth.Sandbox issuerOrigin brokerOrigin partner credentials)
  client <- Auth.newClient config (readTVar clock) issuer
  let lookupFor = readAccount client partner broker
      at seconds = atomically (writeTVar clock (seconds * 1000000000))
  lookupFor a >>= check "First account read" (ok a Active)
  at 9
  lookupFor b >>= check "Shared token, separate account" (ok b Rejected)
  readAccount client other broker a >>= check "Correspondent mismatch" (Left (Authentication Auth.WrongCorrespondent))
  at 10
  lookupFor b >>= check "Refresh at exact expiry" (ok b Rejected)
  lookupFor a >>= check "Cross-account response" (Left (Lookup InvalidLookupResponse))
  lookupFor a >>= check "Account denial" (Left (Lookup LookupDenied))
  lookupFor b >>= check "Throttled lookup stops" (Left (Lookup (LookupStatus 429)))
  at 20
  lookupFor b >>= check "Failed refresh stops dispatch" (Left (Authentication Auth.EndpointUnavailable))
  readIORef queue >>= check "Missing scripted exchanges" True . null
  putStrLn "Verified archive consumer: exact expiry, account isolation, denial and failed refresh"
