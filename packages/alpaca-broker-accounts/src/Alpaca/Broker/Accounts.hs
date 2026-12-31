module Alpaca.Broker.Accounts
  ( Account (..)
  , AccountStatus (..)
  , ListError (..)
  , LookupError (..)
  , lookupAccount
  , EuLookupError (..)
  , lookupEuSandboxAccount
  , UkLookupError (..)
  , lookupUkSandboxAccount
  , listAccounts
  ) where

import Alpaca.Broker.Request (httpsGet, sandboxGet)
import Data.Aeson (FromJSON (parseJSON), eitherDecodeStrict', withObject, withText, (.:), (.:?))
import Data.ByteString (ByteString)
import qualified Data.ByteString.Char8 as BS
import qualified Data.Set as Set
import Data.Text (Text)
import Data.Time (UTCTime, defaultTimeLocale, formatTime)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client
  ( Request, path, setQueryString )

data AccountStatus = Submitted | ApprovalPending | Approved | Rejected | Active | UnknownStatus Text
  deriving (Eq, Show)

instance FromJSON AccountStatus where
  parseJSON = withText "Broker account status" $ \status -> pure $ case status of
    "SUBMITTED" -> Submitted
    "APPROVAL_PENDING" -> ApprovalPending
    "APPROVED" -> Approved
    "REJECTED" -> Rejected
    "ACTIVE" -> Active
    other -> UnknownStatus other

data Account = Account { accountId :: Text, accountStatus :: Maybe AccountStatus }
  deriving (Eq, Show)

instance FromJSON Account where
  parseJSON = withObject "Broker account" $ \obj -> Account <$> obj .: "id" <*> obj .:? "status"

data PageRow = PageRow Account (Maybe UTCTime)

instance FromJSON PageRow where
  parseJSON value = withObject "Broker account" (\obj ->
    PageRow <$> parseJSON value <*> obj .:? "created_at") value

data ListError = ListDenied | UnexpectedStatus Int | InvalidAccountList | PaginationStalled
  deriving (Eq, Show)

-- | Return accounts in first-seen order across inclusive creation-time boundaries.
listAccounts :: (Request -> IO (Int, ByteString)) -> IO (Either ListError [Account])
listAccounts send = fetch Nothing Set.empty []
  where
    fetch before seen reversed = do
      let query = [("created_before", Just (timestamp t)) | Just t <- [before]]
      (status, body) <- send (setQueryString query accountsRequest)
      case (status, eitherDecodeStrict' body) of
        (200, Right rows) -> do
          let (seen', reversed') = foldl' collect (seen, reversed) rows
          case compare (length rows) 1000 of
            LT -> pure (Right (reverse reversed'))
            GT -> pure (Left InvalidAccountList)
            EQ -> case last rows of
              PageRow _ (Just t) | maybe True (t <) before -> fetch (Just t) seen' reversed'
              _ -> pure (Left PaginationStalled)
        (200, Left _) -> pure (Left InvalidAccountList)
        (403, _) -> pure (Left ListDenied)
        _ -> pure (Left (UnexpectedStatus status))

    collect (seen, acc) (PageRow account _) =
      let key = accountId account
      in if Set.member key seen
         then (seen, acc)
         else (Set.insert key seen, account : acc)

    timestamp = BS.pack . formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%QZ"

accountsRequest :: Request
accountsRequest = sandboxGet "/v1/accounts"

data LookupError = LookupDenied | LookupStatus Int | InvalidLookupResponse
  deriving (Eq, Show)

-- | Fetch a single account and check the returned identity.
lookupAccount :: (Request -> IO (Int, ByteString)) -> UUID.UUID -> IO (Either LookupError Account)
lookupAccount = lookupAt accountsRequest

data EuLookupError = MissingEuOrigin | InvalidEuOrigin | EuLookupFailed LookupError
  deriving (Eq, Show)

-- | Offline EU sandbox boundary. Both complete origins must be explicit.
-- The caller owns transport. This function does not acquire or attach a token.
lookupEuSandboxAccount :: (Request -> IO (Int, ByteString)) -> Maybe ByteString -> Maybe ByteString
                       -> UUID.UUID -> IO (Either EuLookupError Account)
lookupEuSandboxAccount = lookupRegionalSandbox
  "authx.sandbox.eu.alpaca.markets" "broker-api.sandbox.eu.alpaca.markets"
  MissingEuOrigin InvalidEuOrigin EuLookupFailed

data UkLookupError = MissingUkOrigin | InvalidUkOrigin | UkLookupFailed LookupError
  deriving (Eq, Show)

-- | Offline UK sandbox boundary. Require the exact UK pair before dispatch.
-- The caller owns transport. This function does not acquire or attach a token.
lookupUkSandboxAccount :: (Request -> IO (Int, ByteString)) -> Maybe ByteString -> Maybe ByteString
                       -> UUID.UUID -> IO (Either UkLookupError Account)
lookupUkSandboxAccount = lookupRegionalSandbox
  "authx.sandbox.uk.alpaca.markets" "broker-api.sandbox.uk.alpaca.markets"
  MissingUkOrigin InvalidUkOrigin UkLookupFailed

lookupRegionalSandbox :: ByteString -> ByteString -> err -> err -> (LookupError -> err)
                      -> (Request -> IO (Int, ByteString)) -> Maybe ByteString -> Maybe ByteString
                      -> UUID.UUID -> IO (Either err Account)
lookupRegionalSandbox authHost brokerHost missing invalid readError send auth broker key =
  case (auth, broker) of
    (Just authOrigin, Just brokerOrigin)
      | BS.null authOrigin || BS.null brokerOrigin -> pure (Left missing)
      | authOrigin == "https://" <> authHost
      , brokerOrigin == "https://" <> brokerHost ->
          either (Left . readError) Right <$> lookupAt (httpsGet brokerHost "/v1/accounts") send key
      | otherwise -> pure (Left invalid)
    _ -> pure (Left missing)

lookupAt :: Request -> (Request -> IO (Int, ByteString)) -> UUID.UUID -> IO (Either LookupError Account)
lookupAt target send key = do
  (status, body) <- send target
    { path = path target <> "/" <> UUID.toASCIIBytes key }
  pure $ case status of
    200 -> case eitherDecodeStrict' body of
      Right account | UUID.fromText (accountId account) == Just key -> Right account
      _ -> Left InvalidLookupResponse
    403 -> Left LookupDenied
    _ -> Left (LookupStatus status)
