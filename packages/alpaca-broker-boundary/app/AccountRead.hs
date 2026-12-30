-- Private consumer adapter for the scripted sandbox account lookup.
module AccountRead (readAccount, ReadError(..)) where

import Alpaca.Broker.Accounts (Account, LookupError, lookupAccount)
import qualified Alpaca.Broker.AuthX as Auth
import Data.Bifunctor (first)
import Data.ByteString (ByteString)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request, path, queryString)

data ReadError = Authentication Auth.AuthError | Lookup LookupError deriving (Eq, Show)

-- Accounts supplies the account path, query and identity check. AuthX owns
-- the destination, headers and expiry check. Both transports are injected.
readAccount :: Auth.Client -> Auth.Correspondent -> (Request -> IO (Int, ByteString))
            -> UUID.UUID -> IO (Either ReadError Account)
readAccount client correspondent send key = do
  acquired <- Auth.acquireToken client
  case acquired of
    Left err -> pure (Left (Authentication err))
    Right token -> do
      authorized <- Auth.authorizeBrokerRequest client correspondent (snd (Auth.origins Auth.Sandbox)) token
      case authorized of
        Left err -> pure (Left (Authentication err))
        Right template -> do
          let dispatch operation = send template { path = path operation, queryString = queryString operation }
          first Lookup <$> lookupAccount dispatch key
