module Main (main) where

import Alpaca.Broker.AuthX
import Control.Concurrent (ThreadId, forkFinally, killThread, yield)
import Control.Concurrent.MVar
import Control.Concurrent.STM
  ( TVar, atomically, modifyTVar', newTVarIO, readTVar, readTVarIO, writeTVar )
import Control.Exception (AsyncException (ThreadKilled), SomeException, fromException, throwIO)
import Control.Monad (filterM, forM_, replicateM, unless)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import GHC.Conc (BlockReason (BlockedOnSTM), ThreadStatus (ThreadBlocked), threadStatus)
import Network.HTTP.Client
import Network.HTTP.Types.URI (parseQuery)
import Numeric.Natural (Natural)
import System.Timeout (timeout)

data Step = Step !ByteString !ByteString !ByteString (IO TokenResponse)
data Script = Script (TVar [Step]) (TVar Int) (TVar Int)

sandboxHost, productionHost, fixtureId, fixtureSecret, firstBearer, secondBearer :: ByteString
sandboxHost = "authx.sandbox.alpaca.markets"
productionHost = "authx.alpaca.markets"
fixtureId = "AUTHX_PRIVATE_ID+&"
fixtureSecret = "AUTHX_PRIVATE_SECRET= ?%"
firstBearer = "AUTHX_PRIVATE_FIRST"
secondBearer = "AUTHX_PRIVATE_SECOND"

main :: IO ()
main = mapM_ runCase
  [ ("form POST and exact expiry", expiry)
  , ("eight overlapping callers share one refresh in each of two expiry windows", concurrent)
  , ("invalid_client", denial "invalid_client" InvalidClient 401)
  , ("invalid_grant", denial "invalid_grant" InvalidGrant 400)
  , ("expired cache and denied refresh", deniedRefresh)
  , ("environment, correspondent and credential isolation", isolation)
  , ("invalid destinations and redirect rejection", destinations)
  , ("response validation and redaction", validation)
  , ("ambiguous token fields and overflowing expiry leave the cache empty", ambiguousTokenResponse)
  , ("shared transient failure and later explicit recovery", transient)
  , ("completion at expiration and explicit recovery", late)
  , ("owner cancellation releases waiters and cache", ownerCancelled)
  , ("waiter cancellation leaves refresh in place", waiterCancelled)
  , ("thrown transport exception is redacted", transportException)
  ]
  where
    runCase (label, action) = do
      putStrLn ("Checking " <> label)
      finished <- timeout 10000000 action
      assert "fixture completion deadline" (finished == Just ())
      putStrLn "  passed"

assert :: String -> Bool -> IO ()
assert label ok = unless ok (fail label)

right :: Either AuthError a -> IO a
right = either (fail . show) pure

expectError :: AuthError -> Either AuthError a -> IO ()
expectError expected result = case result of
  Right _ -> fail "expected an AuthError"
  Left actual -> do
    assert "typed AuthError" (expected == actual)
    let rendered = show actual
    assert "redacted AuthError" (not (contains "AUTHX_PRIVATE_" rendered))
    putStrLn ("  received " <> rendered)
  where
    contains needle = BS.isInfixOf needle . BS.pack . map (fromIntegral . fromEnum)

newScript :: [Step] -> IO Script
newScript steps = Script <$> newTVarIO steps <*> newTVarIO 0 <*> newTVarIO 0

runScript :: Script -> Request -> IO TokenResponse
runScript (Script pending count checked) req = do
  step <- atomically $ do
    modifyTVar' count (+ 1)
    queue <- readTVar pending
    case queue of
      [] -> pure Nothing
      current : remaining -> do
        writeTVar pending remaining
        pure (Just current)
  case step of
    Nothing -> fail "unexpected exchange"
    Just (Step expectedHost clientId secret respond) -> do
      assert "exact AuthX origin" (host req == expectedHost && secure req && port req == 443)
      assert "token method and route" (method req == "POST" && path req == "/v1/oauth2/token" && BS.null (queryString req))
      assert "no redirects" (redirectCount req == 0)
      assert "only form header" (requestHeaders req == [("Content-Type", "application/x-www-form-urlencoded")])
      let expected = [("grant_type", Just "client_credentials"), ("client_id", Just clientId), ("client_secret", Just secret)]
          checkForm body = let fields = parseQuery body
                           in length fields == length expected && all (`elem` fields) expected
      case requestBody req of
        RequestBodyBS body -> assert "exact decoded form fields" (checkForm body)
        RequestBodyLBS body -> assert "exact decoded form fields" (checkForm (LBS.toStrict body))
        _ -> fail "expected an encoded body"
      atomically (modifyTVar' checked (+ 1))
      respond

requests :: Script -> Int -> IO ()
requests (Script _ count checked) expected = do
  readTVarIO count >>= assert "exact exchange count" . (== expected)
  readTVarIO checked >>= assert "all exchanges matched the fixture request" . (== expected)

fixture :: IO TokenResponse -> Step
fixture = Step sandboxHost fixtureId fixtureSecret

success :: ByteString -> ByteString -> TokenResponse
success bearer seconds = TokenResponse 200 $
  "{\"token_type\":\"Bearer\",\"access_token\":\"" <> bearer <> "\",\"expires_in\":" <> seconds <> "}"

seed, refresh :: IO TokenResponse
seed = pure (success firstBearer "10")
refresh = pure (success secondBearer "10")

setup :: [Step] -> IO (Client, Correspondent, TVar Natural, Script)
setup steps = do
  clock <- newTVarIO 0
  script <- newScript steps
  correspondent <- right (mkCorrespondent "fixture-correspondent-a")
  client <- configured Sandbox correspondent fixtureId fixtureSecret clock script
  pure (client, correspondent, clock, script)

configured :: Environment -> Correspondent -> ByteString -> ByteString -> TVar Natural -> Script -> IO Client
configured environment correspondent clientId secret clock script = do
  credentials <- right (mkCredentials clientId secret)
  let (authx, broker) = origins environment
  config <- right (mkConfig environment authx broker correspondent credentials)
  newClient config (readTVar clock) (runScript script)

at :: TVar Natural -> Natural -> IO ()
at clock seconds = atomically (writeTVar clock (seconds * 1000000000))

brokerSandbox, brokerProduction :: ByteString
brokerSandbox = "https://broker-api.sandbox.alpaca.markets"
brokerProduction = "https://broker-api.alpaca.markets"

assertBearer :: Client -> Correspondent -> ByteString -> ByteString -> Token -> IO ()
assertBearer client correspondent origin expected token = do
  req <- authorizeBrokerRequest client correspondent origin token >>= right
  assert "bound Broker origin" ("https://" <> host req == origin && secure req && port req == 443)
  assert "Bearer bound to request" (requestHeaders req == [("Authorization", "Bearer " <> expected)])
  assert "Broker redirects disabled" (redirectCount req == 0)

expiry :: IO ()
expiry = do
  (client, correspondent, clock, script) <- setup [fixture seed, fixture refresh]
  old <- acquireToken client >>= right
  requests script 1
  assertBearer client correspondent brokerSandbox firstBearer old
  at clock 9
  acquireToken client >>= right >>= assertBearer client correspondent brokerSandbox firstBearer
  requests script 1
  atomically (writeTVar clock 9999999999)
  acquireToken client >>= right >>= assertBearer client correspondent brokerSandbox firstBearer
  requests script 1
  at clock 10
  authorizeBrokerRequest client correspondent brokerSandbox old >>= expectError TokenExpired
  acquireToken client >>= right >>= assertBearer client correspondent brokerSandbox secondBearer
  requests script 2

denied :: Int -> ByteString -> TokenResponse
denied status code = TokenResponse status $
  "{\"error\":\"" <> code <> "\",\"error_description\":\"AUTHX_PRIVATE_BODY AUTHX_PRIVATE_FIRST AUTHX_PRIVATE_ID AUTHX_PRIVATE_SECRET\"}"

denial :: ByteString -> Denial -> Int -> IO ()
denial code expected status = do
  (client, _, _, script) <- setup [fixture (pure (denied status code))]
  acquireToken client >>= expectError (Denied expected)
  requests script 1

deniedRefresh :: IO ()
deniedRefresh = do
  (client, correspondent, clock, script) <- setup [fixture seed, fixture (pure (denied 403 "denied"))]
  old <- acquireToken client >>= right
  at clock 10
  acquireToken client >>= expectError (Denied AccessDenied)
  authorizeBrokerRequest client correspondent brokerSandbox old >>= expectError TokenExpired
  requests script 2

isolation :: IO ()
isolation = do
  (original, a, clock, originalScript) <- setup [fixture seed]
  originalToken <- acquireToken original >>= right
  requests originalScript 1
  b <- right (mkCorrespondent "fixture-correspondent-b")
  forM_
    [ (Production, a, productionHost, brokerProduction, fixtureId, fixtureSecret)
    , (Sandbox, b, sandboxHost, brokerSandbox, fixtureId, fixtureSecret)
    , (Sandbox, a, sandboxHost, brokerSandbox, "AUTHX_PRIVATE_ID_B", "AUTHX_PRIVATE_SECRET_B")
    , (Sandbox, a, sandboxHost, brokerSandbox, fixtureId, fixtureSecret)
    ] $ \(environment, correspondent, authx, broker, clientId, secret) -> do
      script <- newScript [Step authx clientId secret refresh]
      client <- configured environment correspondent clientId secret clock script
      authorizeBrokerRequest client correspondent broker originalToken >>= expectError WrongClient
      requests script 0
      token <- acquireToken client >>= right
      assertBearer client correspondent broker secondBearer token
      authorizeBrokerRequest original a brokerSandbox token >>= expectError WrongClient
      acquireToken client >>= right >>= assertBearer client correspondent broker secondBearer
      requests script 1
  authorizeBrokerRequest original b brokerSandbox originalToken >>= expectError WrongCorrespondent
  authorizeBrokerRequest original a brokerProduction originalToken >>= expectError InvalidOrigins
  assertBearer original a brokerSandbox firstBearer originalToken
  requests originalScript 1

destinations :: IO ()
destinations = do
  (client, correspondent, _, script) <- setup [fixture seed, fixture (pure (TokenResponse 302 "AUTHX_PRIVATE_LOCATION"))]
  credentials <- right (mkCredentials fixtureId fixtureSecret)
  let (authx, _) = origins Sandbox
  forM_
    [ (authx, brokerProduction)
    , (fst (origins Production), brokerSandbox)
    , (authx, "https://paper-api.alpaca.markets")
    , ("http://authx.sandbox.alpaca.markets", brokerSandbox)
    , (authx <> ":444", brokerSandbox)
    , (authx <> ".fixture.invalid", brokerSandbox)
    , (authx <> "@fixture.invalid", brokerSandbox)
    , (authx <> "/", brokerSandbox)
    ] $ \(issuer, broker) -> expectError InvalidOrigins (mkConfig Sandbox issuer broker correspondent credentials)
  requests script 0
  token <- acquireToken client >>= right
  forM_ ["https://paper-api.alpaca.markets", brokerSandbox <> ".fixture.invalid",
         "http://broker-api.sandbox.alpaca.markets", brokerSandbox <> ":444"] $ \origin ->
    authorizeBrokerRequest client correspondent origin token >>= expectError InvalidOrigins
  requests script 1
  clock <- newTVarIO 0
  second <- configured Sandbox correspondent fixtureId fixtureSecret clock script
  acquireToken second >>= expectError RedirectRejected
  requests script 2

validation :: IO ()
validation = do
  forM_
    [ TokenResponse 200 "AUTHX_PRIVATE_MALFORMED"
    , TokenResponse 200 "{\"token_type\":\"Bearer\",\"expires_in\":1}"
    , TokenResponse 200 "{\"token_type\":\"Basic\",\"expires_in\":1,\"access_token\":\"AUTHX_PRIVATE_BODY\"}"
    , success "" "1"
    , success "AUTHX_PRIVATE_B A" "10"
    , success "AUTHX_PRIVATE_B=Y" "10"
    , success "AUTHX_PRIVATE_B\\r\\n" "10"
    , success (BS.replicate 8193 65) "10"
    , success firstBearer "0"
    , success firstBearer "-1"
    , success firstBearer "3601"
    , success firstBearer "999999999999999999999999999999"
    , success firstBearer "1.5"
    , success firstBearer "1e-1"
    , success firstBearer "1e"
    , success firstBearer "1e+"
    , success firstBearer "1e--1"
    , success firstBearer "1e 0"
    , success firstBearer "01"
    , success firstBearer "1."
    , success firstBearer "3600.00000000000000000001"
    , success firstBearer "\"10\""
    ] $ \response -> check response MalformedTokenResponse
  check (TokenResponse 200 (BS.replicate 16385 65)) ResponseTooLarge
  check (TokenResponse 403 (BS.replicate 16385 65)) ResponseTooLarge
  forM_ ["3600", "3600.000", "36.00e+2", "36000E-01"] $ \lifetime -> do
    (client, correspondent, clock, script) <- setup
      [fixture (pure (success "AUTHX_PRIVATE_+/==" lifetime))]
    token <- acquireToken client >>= right
    at clock 3599
    assertBearer client correspondent brokerSandbox "AUTHX_PRIVATE_+/==" token
    at clock 3600
    authorizeBrokerRequest client correspondent brokerSandbox token >>= expectError TokenExpired
    requests script 1
  let validBody = " {\n \"extra\" : [{\"expires_in\":1},true,null], \"access_token\" : \""
        <> firstBearer <> "\", \"expires_\\u0069n\" : 10, \"token_type\" : \"Bearer\" }"
      atLimit = validBody <> BS.replicate (16384 - BS.length validBody) 32
  check (TokenResponse 200 (validBody <> "{}")) MalformedTokenResponse
  check (TokenResponse 200 (BS.init validBody <> ",}")) MalformedTokenResponse
  check (TokenResponse 200 (atLimit <> " ")) ResponseTooLarge
  (client, correspondent, _, script) <- setup [fixture (pure (TokenResponse 200 atLimit))]
  token <- acquireToken client >>= right
  assertBearer client correspondent brokerSandbox firstBearer token
  requests script 1
  where
    check response expected = do
      (client, _, _, script) <- setup [fixture (pure response)]
      acquireToken client >>= expectError expected
      requests script 1

ambiguousTokenResponse :: IO ()
ambiguousTokenResponse = do
  forM_ ["1e18446744073709551616", "1e-18446744073709551616",
         "1.0e9223372036854775808", "1.0e-9223372036854775809"] $ \lifetime ->
    rejects (success firstBearer lifetime)
  let kind = "\"token_type\":\"Bearer\""
      bearer = "\"access_token\":\"" <> firstBearer <> "\""
      expires = "\"expires_in\":3600"
      fieldPairs =
        [ ([kind, bearer], expires, "\"expires_in\":0")
        , ([kind, bearer], expires, "\"expires_in\":1")
        , ([kind, expires], bearer, "\"access_token\":\"" <> secondBearer <> "\"")
        , ([bearer, expires], kind, "\"token_type\":\"Basic\"")
        , ([kind, bearer], expires, "\"expires_\\u0069n\":3600")
        , ([kind, expires], bearer, "\"access_\\u0074oken\":\"" <> firstBearer <> "\"")
        , ([bearer, expires], kind, "\"token_\\u0074ype\":\"Bearer\"")
        ]
  forM_ fieldPairs $ \(otherFields, a, b) ->
    forM_ [(a, b), (b, a)] $ \(first, lastField) ->
      rejects (TokenResponse 200 ("{" <> BS.intercalate "," ([first] <> otherFields <> [lastField]) <> "}"))
  where
    rejects response = do
      (client, correspondent, _, script) <- setup [fixture (pure response), fixture refresh]
      acquireToken client >>= expectError MalformedTokenResponse
      requests script 1
      recovered <- acquireToken client >>= right
      assertBearer client correspondent brokerSandbox secondBearer recovered
      requests script 2
      reused <- acquireToken client >>= right
      assertBearer client correspondent brokerSandbox secondBearer reused
      requests script 2

type Caller = (ThreadId, MVar (Either SomeException (Either AuthError Token)))

startCaller :: Client -> IO Caller
startCaller = forkCaller . acquireToken

forkCaller :: IO (Either AuthError Token) -> IO Caller
forkCaller action = do
  result <- newEmptyMVar
  tid <- forkFinally action (putMVar result)
  pure (tid, result)

awaitResult :: Caller -> IO (Either AuthError Token)
awaitResult (_, result) = takeMVar result >>= either throwIO pure

awaitKilled :: Caller -> IO ()
awaitKilled (_, result) = do
  outcome <- takeMVar result
  case outcome of
    Left err -> assert "original asynchronous cancellation propagated" (fromException err == Just ThreadKilled)
    Right _ -> fail "expected asynchronous cancellation"

awaitJoined :: Caller -> IO ()
awaitJoined caller = do
  waiting <- isJoined caller
  unless waiting (yield >> awaitJoined caller)

-- The transport owner is at its MVar gate, and the fixture clock never blocks.
isJoined :: Caller -> IO Bool
isJoined (tid, _) = (== ThreadBlocked BlockedOnSTM) <$> threadStatus tid

data BlockedRefresh = BlockedRefresh Client Correspondent Script Caller (MVar ())

blockedRefresh :: IO TokenResponse -> IO BlockedRefresh
blockedRefresh response = do
  entered <- newEmptyMVar
  release <- newEmptyMVar
  let blocked = putMVar entered () >> takeMVar release >> response
  (client, correspondent, clock, script) <- setup [fixture seed, fixture blocked]
  acquireToken client >>= right >>= assertBearer client correspondent brokerSandbox firstBearer
  at clock 10
  owner <- startCaller client
  takeMVar entered
  pure (BlockedRefresh client correspondent script owner release)

concurrent :: IO ()
concurrent = do
  entered <- newEmptyMVar
  release <- newEmptyMVar
  let gated bearer = fixture (putMVar entered () >> takeMVar release >> pure (success bearer "10"))
      thirdBearer = "AUTHX_PRIVATE_THIRD"
  (client, correspondent, clock, script) <- setup [fixture seed, gated secondBearer, gated thirdBearer]
  acquireToken client >>= right >>= assertBearer client correspondent brokerSandbox firstBearer
  let wave deadline expectedTotal bearer = do
        at clock deadline
        callers <- replicateM 8 (startCaller client)
        takeMVar entered
        let awaitSeven = do
              waiting <- filterM isJoined callers
              unless (length waiting == 7) (yield >> awaitSeven)
        awaitSeven
        requests script expectedTotal
        putMVar release ()
        forM_ callers $ \caller ->
          awaitResult caller >>= right >>= assertBearer client correspondent brokerSandbox bearer
        at clock (deadline + 9)
        acquireToken client >>= right >>= assertBearer client correspondent brokerSandbox bearer
        requests script expectedTotal
  wave 10 2 secondBearer
  wave 20 3 thirdBearer

transient :: IO ()
transient = do
  BlockedRefresh client _ script owner release <-
    blockedRefresh (pure (TokenResponse 503 "AUTHX_PRIVATE_TRANSIENT"))
  waiters <- replicateM 7 (startCaller client)
  mapM_ awaitJoined waiters
  putMVar release ()
  -- The expired seed and this failed exchange consume the two-attempt trial.
  forM_ (owner : waiters) $ \caller -> awaitResult caller >>= expectError EndpointUnavailable
  requests script 2
  entered <- newEmptyMVar
  resume <- newEmptyMVar
  let throttled = putMVar entered () >> takeMVar resume >>
        pure (TokenResponse 429 "AUTHX_PRIVATE_THROTTLED")
  (fresh, freshCorrespondent, _, freshScript) <- setup [fixture throttled, fixture refresh]
  freshOwner <- startCaller fresh
  takeMVar entered
  freshWaiter <- startCaller fresh
  awaitJoined freshWaiter
  putMVar resume ()
  awaitResult freshOwner >>= expectError EndpointUnavailable
  requests freshScript 1
  acquireToken fresh >>= right >>= assertBearer fresh freshCorrespondent brokerSandbox secondBearer
  awaitResult freshWaiter >>= expectError EndpointUnavailable
  requests freshScript 2

late :: IO ()
late = do
  entered <- newEmptyMVar
  release <- newEmptyMVar
  let delayed = putMVar entered () >> takeMVar release >> pure (success firstBearer "1")
  (client, correspondent, clock, script) <- setup [fixture delayed, fixture refresh]
  owner <- startCaller client
  takeMVar entered
  waiter <- startCaller client
  awaitJoined waiter
  at clock 1
  putMVar release ()
  awaitResult owner >>= expectError TokenExpired
  awaitResult waiter >>= expectError TokenExpired
  requests script 1
  acquireToken client >>= right >>= assertBearer client correspondent brokerSandbox secondBearer
  requests script 2

ownerCancelled :: IO ()
ownerCancelled = do
  -- Start empty so cancellation and the next explicit success fit in two exchanges.
  entered <- newEmptyMVar
  never <- newEmptyMVar
  (client, correspondent, _, script) <- setup
    [fixture (putMVar entered () >> takeMVar never), fixture refresh]
  owner <- startCaller client
  takeMVar entered
  waiters <- replicateM 7 (startCaller client)
  mapM_ awaitJoined waiters
  killThread (fst owner)
  awaitKilled owner
  requests script 1
  acquireToken client >>= right >>= assertBearer client correspondent brokerSandbox secondBearer
  forM_ waiters $ \waiter -> awaitResult waiter >>= expectError RefreshInterrupted
  requests script 2

waiterCancelled :: IO ()
waiterCancelled = do
  BlockedRefresh client correspondent script owner release <- blockedRefresh refresh
  cancelled <- startCaller client
  survivor <- startCaller client
  mapM_ awaitJoined [cancelled, survivor]
  killThread (fst cancelled)
  awaitKilled cancelled
  putMVar release ()
  forM_ [owner, survivor] $ \caller ->
    awaitResult caller >>= right >>= assertBearer client correspondent brokerSandbox secondBearer
  requests script 2

transportException :: IO ()
transportException = do
  (client, correspondent, _, script) <- setup
    [fixture (fail "AUTHX_PRIVATE_EXCEPTION"), fixture refresh]
  acquireToken client >>= expectError TransportFailure
  requests script 1
  acquireToken client >>= right >>= assertBearer client correspondent brokerSandbox secondBearer
  requests script 2
