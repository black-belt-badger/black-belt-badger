-- | Client credentials for the paired US Broker and AuthX origins.
module Alpaca.Broker.AuthX
  ( Environment (..)
  , Correspondent
  , Credentials
  , Config
  , Client
  , Token
  , TokenResponse (..)
  , Denial (..)
  , AuthError (..)
  , origins
  , mkCorrespondent
  , mkCredentials
  , mkConfig
  , newClient
  , acquireToken
  , acquireBrokerRequest
  , authorizeBrokerRequest
  ) where

import Control.Concurrent.STM
  ( STM, TMVar, TVar, atomically, newEmptyTMVar, newTVarIO
  , putTMVar, readTMVar, readTVar, writeTVar
  )
import Control.Exception
  ( SomeAsyncException, SomeException, evaluate, fromException, mask
  , onException, tryJust
  )
import Control.Monad (guard)
import Data.Aeson (Value, decodeStrict', withObject, (.:))
import Data.Aeson.Decoding (toEitherValue)
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens (Tokens (TkText))
import Data.Aeson.Types (Parser, parseMaybe)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BSC
import Data.Maybe (isNothing)
import Data.Text (Text, toCaseFold)
import Data.Text.Encoding (encodeUtf8)
import Network.HTTP.Client
  ( Request, defaultRequest, host, path, port, redirectCount, requestHeaders
  , responseTimeout, responseTimeoutMicro, secure, urlEncodedBody
  )
import Numeric.Natural (Natural)

data Environment = Sandbox | Production
  deriving (Eq, Show)

newtype Correspondent = Correspondent ByteString
  deriving (Eq)

data Credentials = Credentials !ByteString !ByteString
data Config = Config !Environment !Correspondent !Credentials

-- Each cache and its tokens belong to one immutable configured client instance.
-- The private cell is compared by reference identity and is never written.
newtype Scope = Scope (TVar ())
  deriving (Eq)

data Client = Client !Config !Scope !(STM Natural) !(Request -> IO TokenResponse) !(TVar Cache)
data Token = Token !Scope !ByteString !Natural

data TokenResponse = TokenResponse !Int !ByteString

data Denial = InvalidClient | InvalidGrant | AccessDenied
  deriving (Eq, Show)

data AuthError
  = InvalidCorrespondent
  | InvalidCredentials
  | InvalidOrigins
  | WrongCorrespondent
  | WrongClient
  | Denied !Denial
  | RedirectRejected
  | UnexpectedStatus
  | EndpointUnavailable
  | ResponseTooLarge
  | MalformedTokenResponse
  | TransportFailure
  | RefreshInterrupted
  | TokenExpired
  deriving (Eq, Show)

type Result = Either AuthError Token

data Cache = Empty | Cached !Token | Refreshing !(TMVar Result)
data Acquisition = Reuse !Token | Join !(TMVar Result) | Own !Natural !(TMVar Result)

-- | Canonical HTTPS origins in (AuthX, Broker) order.
origins :: Environment -> (ByteString, ByteString)
origins environment =
  let (authx, broker) = originHosts environment
  in ("https://" <> authx, "https://" <> broker)

originHosts :: Environment -> (ByteString, ByteString)
originHosts Sandbox = ("authx.sandbox.alpaca.markets", "broker-api.sandbox.alpaca.markets")
originHosts Production = ("authx.alpaca.markets", "broker-api.alpaca.markets")

mkCorrespondent :: ByteString -> Either AuthError Correspondent
mkCorrespondent label
  | BS.null label = Left InvalidCorrespondent
  | otherwise = Right (Correspondent label)

mkCredentials :: ByteString -> ByteString -> Either AuthError Credentials
mkCredentials clientId secret
  | BS.null clientId || BS.null secret = Left InvalidCredentials
  | otherwise = Right (Credentials clientId secret)

mkConfig :: Environment -> ByteString -> ByteString -> Correspondent -> Credentials -> Either AuthError Config
mkConfig environment authx broker correspondent credentials
  | (authx, broker) == origins environment = Right (Config environment correspondent credentials)
  | otherwise = Left InvalidOrigins

-- | The clock is a total, nonblocking STM read of monotonic nanoseconds.
-- The trusted transport performs one exchange and exposes its first final
-- response. It must preserve cancellation and must never log raw inputs.
newClient :: Config -> STM Natural -> (Request -> IO TokenResponse) -> IO Client
newClient config clock transport =
  Client config <$> (Scope <$> newTVarIO ()) <*> pure clock <*> pure transport <*> newTVarIO Empty

-- | One owner per refresh. Attached callers observe that exchange's result,
-- even when an explicit later call has already started another exchange.
acquireToken :: Client -> IO (Either AuthError Token)
acquireToken (Client config owner clock transport cache) = mask $ \restore -> do
  acquisition <- atomically $ do
    now <- clock
    state <- readTVar cache
    case state of
      Cached token | isValid now token -> pure (Reuse token)
      Refreshing result -> pure (Join result)
      _ -> do
        result <- newEmptyTMVar
        writeTVar cache (Refreshing result)
        pure (Own now result)
  case acquisition of
    Reuse token -> pure (Right token)
    Join shared -> restore $ atomically $ do
      result <- readTMVar shared
      checkExpiry <$> clock <*> pure result
    Own started shared ->
      let publish result = do
            writeTVar cache (either (const Empty) Cached result)
            putTMVar shared result
      in (do
            response <- restore $ tryJust synchronous $ do
              raw <- transport (tokenRequest config)
              evaluate (interpret owner started raw)
            atomically $ do
              now <- clock
              let result = checkExpiry now (either (const (Left TransportFailure)) id response)
              publish result
              pure result
         ) `onException` atomically (publish (Left RefreshInterrupted))

synchronous :: SomeException -> Maybe ()
synchronous exception = case fromException exception :: Maybe SomeAsyncException of
  Just _ -> Nothing
  Nothing -> Just ()

isValid :: Natural -> Token -> Bool
isValid now (Token _ _ expires) = now < expires

checkExpiry :: Natural -> Result -> Result
checkExpiry now (Right token) | not (isValid now token) = Left TokenExpired
checkExpiry _ result = result

tokenRequest :: Config -> Request
tokenRequest (Config environment _ (Credentials clientId secret)) =
  urlEncodedBody
    [ ("grant_type", "client_credentials")
    , ("client_id", clientId)
    , ("client_secret", secret)
    ]
    defaultRequest
      { host = fst (originHosts environment)
      , secure = True
      , port = 443
      , path = "/v1/oauth2/token"
      , redirectCount = 0
      , responseTimeout = responseTimeoutMicro 1000000
      }

interpret :: Scope -> Natural -> TokenResponse -> Result
interpret owner started (TokenResponse status body)
  | status >= 300 && status < 400 = Left RedirectRejected
  | BS.length body > 16384 = Left ResponseTooLarge
  | status == 200 = parseToken owner started body
  | status == 400 || status == 401 || status == 403 =
      case decodeStrict' body >>= parseMaybe denialCode of
        Just "invalid_client" -> Left (Denied InvalidClient)
        Just "invalid_grant" -> Left (Denied InvalidGrant)
        _ | status /= 400 -> Left (Denied AccessDenied)
        _ -> Left UnexpectedStatus
  | status == 429 || (status >= 500 && status < 600) = Left EndpointUnavailable
  | otherwise = Left UnexpectedStatus

denialCode :: Value -> Parser Text
denialCode = withObject "denial" (.: "error")

parseToken :: Scope -> Natural -> ByteString -> Result
parseToken owner started body =
  maybe (Left MalformedTokenResponse) Right $ do
    (kind, lifetime, bearer) <- tokenFields body
    guard (toCaseFold kind == "bearer" && validBearer bearer)
    pure (Token owner bearer (started + lifetime * 1000000000))

-- Walk the top-level members before an object decoder can merge duplicate keys.
-- Aeson handles string escapes and the syntax of extension values.
tokenFields :: ByteString -> Maybe (Text, Natural, ByteString)
tokenFields body = do
  ('{', rest) <- BSC.uncons (skipJsonSpace body)
  member (Nothing, Nothing, Nothing) rest
  where
    member fields input = do
      (key, afterKey) <- jsonString input
      (':', afterColon) <- BSC.uncons (skipJsonSpace afterKey)
      (updated, afterValue) <- field key fields afterColon
      case (BSC.uncons (skipJsonSpace afterValue), updated) of
        (Just (',', rest), _) -> member updated rest
        (Just ('}', rest), (Just kind, Just lifetime, Just bearer))
          | BS.null (skipJsonSpace rest) -> Just (kind, lifetime, bearer)
        _ -> Nothing

    field key fields@(kind, lifetime, bearer) input = case key of
      "token_type" -> do
        guard (isNothing kind)
        (value, rest) <- jsonString input
        pure ((Just value, lifetime, bearer), rest)
      "expires_in" -> do
        guard (isNothing lifetime)
        (value, rest) <- expirySeconds (skipJsonSpace input)
        pure ((kind, Just value, bearer), rest)
      "access_token" -> do
        guard (isNothing bearer)
        (value, rest) <- jsonString input
        pure ((kind, lifetime, Just (encodeUtf8 value)), rest)
      _ -> case toEitherValue (bsToTokens input) of
        Right (_, rest) -> Just (fields, rest)
        Left _ -> Nothing

jsonString :: ByteString -> Maybe (Text, ByteString)
jsonString input = case bsToTokens input of
  TkText value rest -> Just (value, rest)
  _ -> Nothing

skipJsonSpace :: ByteString -> ByteString
skipJsonSpace = BSC.dropWhile (\c -> c == ' ' || c == '\t' || c == '\n' || c == '\r')

-- A Scientific exponent can wrap before we check the range. Parse the wire
-- exponent as Integer and bound the result before raising ten to any power.
expirySeconds :: ByteString -> Maybe (Natural, ByteString)
expirySeconds input = do
  let (whole, afterWhole) = BSC.span digit input
  (leading, more) <- BSC.uncons whole
  guard (leading /= '0' || BS.null more)
  (fraction, afterFraction) <- case BSC.uncons afterWhole of
    Just ('.', rest) -> do
      let (digits, suffix) = BSC.span digit rest
      guard (not (BS.null digits))
      pure (digits, suffix)
    _ -> pure (BS.empty, afterWhole)
  (power, rest) <- case BSC.uncons afterFraction of
    Just (marker, exponentBytes) | marker == 'e' || marker == 'E' ->
      BSC.readInteger exponentBytes
    _ -> pure (0, afterFraction)
  -- After removing trailing zeros a negative scale always means a fraction.
  let significant = BSC.dropWhile (== '0') (whole <> fraction)
      digits = BSC.dropWhileEnd (== '0') significant
      scale = power + toInteger (BS.length significant - BS.length digits - BS.length fraction)
  guard (not (BS.null digits) && scale >= 0 && toInteger (BS.length digits) + scale <= 4)
  (coefficient, _) <- BSC.readInteger digits
  let seconds = coefficient * 10 ^ scale
  guard (seconds <= 3600)
  pure (fromInteger seconds, rest)
  where
    digit c = c >= '0' && c <= '9'

-- RFC 6750 bearer syntax, including optional trailing padding.
validBearer :: ByteString -> Bool
validBearer bearer =
  let (value, padding) = BS.break (== 61) bearer
      allowed c = (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
               || (c >= 48 && c <= 57) || c `elem` [45, 46, 95, 126, 43, 47]
  in BS.length bearer <= 8192 && not (BS.null value)
     && BS.all allowed value && BS.all (== 61) padding

-- | Validate the intended destination before consulting the cache or issuing
-- an exchange. Authorize the selected token immediately before use.
acquireBrokerRequest :: Client -> Correspondent -> ByteString -> IO (Either AuthError Request)
acquireBrokerRequest client correspondent origin =
  case checkDestination client correspondent origin of
    Left err -> pure (Left err)
    Right () -> acquireToken client >>= either (pure . Left) (requestForToken client)

checkDestination :: Client -> Correspondent -> ByteString -> Either AuthError ()
checkDestination (Client (Config environment expected _) _ _ _ _) correspondent origin
  | origin /= snd (origins environment) = Left InvalidOrigins
  | correspondent /= expected = Left WrongCorrespondent
  | otherwise = Right ()

-- | Produce a fresh HTTPS Broker request template with redirects disabled.
-- Callers can supply the operation path, method and query on the returned
-- request. Treat it as sensitive and preserve its destination and headers.
authorizeBrokerRequest :: Client -> Correspondent -> ByteString -> Token -> IO (Either AuthError Request)
authorizeBrokerRequest client correspondent origin token =
  case checkDestination client correspondent origin of
    Left err -> pure (Left err)
    Right () -> requestForToken client token

requestForToken :: Client -> Token -> IO (Either AuthError Request)
requestForToken (Client (Config environment _ _) owner clock _ _) token@(Token tokenOwner bearer _)
  | tokenOwner /= owner = pure (Left WrongClient)
  | otherwise = atomically $ do
      now <- clock
      pure $ if isValid now token
        then Right defaultRequest
          { host = snd (originHosts environment)
          , secure = True
          , port = 443
          , redirectCount = 0
          , requestHeaders = [("Authorization", "Bearer " <> bearer)]
          }
        else Left TokenExpired
