{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Concurrent (myThreadId, throwTo)
import Control.Concurrent.Async (concurrently)
import Control.Concurrent.MVar (MVar, newEmptyMVar, putMVar, takeMVar)
import Control.Exception (AsyncException(UserInterrupt))
import Control.Monad (unless, when)
import Data.Aeson (Object, Value, object, withObject, (.:), (.=))
import Data.Aeson.Types (Parser, parseEither)
import Data.IORef (atomicModifyIORef', newIORef)
import Evidence.JSON (decodeEvidence)
import System.Directory (doesPathExist)
import System.Exit (ExitCode(..), die)
import System.IO (hFlush, stdout)
import System.IO.Error (catchIOError)
import System.Posix.Signals (Handler(Catch), installHandler, sigINT, sigTERM)
import System.Timeout (timeout)
import Verification.Quint
import qualified Data.ByteString.Char8 as BS

type State = (Int, Value)

-- TLC numbers its states from one. The action records repeat the endpoints.
checkPath :: Value -> Parser ()
checkPath = withObject "Counter trace" $ \root -> do
  names <- root .: "vars" :: Parser [String]
  example <- root .: "counterexample"
  states <- example .: "state" :: Parser [State]
  let expected = [(n + 1, object ["count" .= n]) | n <- [0..2]]
  unless (names == ["count"] && states == expected) $
    fail "expected count = [0,1,2]"
  actions <- example .: "action" :: Parser [(State, Object, State)]
  edges <- mapM transition actions
  unless (edges == zip expected (drop 1 expected)) $
    fail "actions disagree with the Counter states"
  where
    transition (start, action, end) = do
      name <- action .: "name" :: Parser String
      location <- action .: "location"
      source <- location .: "module" :: Parser String
      unless (source == "Counter" && name == ":=") $ fail "unexpected action"
      pure (start, end)

errors :: Result -> [BS.ByteString]
errors = filter ("Error:" `BS.isPrefixOf`) . BS.lines . diagnostics

witness :: Result -> Either String ()
witness result = do
  unless (exitCode result == ExitFailure 12) $ Left "expected TLC exit 12"
  unless (errors result == ["Error: Invariant belowTwo is violated.",
                            "Error: The behavior up to this point is:"]) $
    Left "unexpected TLC violation"
  bytes <- maybe (Left "missing Counter trace") Right (traceJSON result)
  decodeEvidence bytes >>= parseEither checkPath

verify :: Model -> IO ()
verify model = do
  let check name = runCheck model (Check "init" "step" [name] ["-workers","1","-fp","0","-seed","1"])
      reject result reason = fail (reason ++ " (" ++ show (exitCode result) ++ ")\n" ++ BS.unpack (diagnostics result))
  good <- check "bounded"
  unless (exitCode good == ExitSuccess && coverage good == Just (Coverage 4 3 0)
          && null (errors good) && traceJSON good == Nothing
          && "Model checking completed. No error has been found." `elem` BS.lines (diagnostics good)) $
    reject good "incomplete bounded run"
  bad <- check "belowTwo"
  either (reject bad) pure (witness bad)
  let refuse label result = case witness result of
        Left _ -> pure ()
        Right () -> fail ("accepted " ++ label)
  refuse "missing trace" bad {traceJSON = Nothing}
  refuse "malformed trace" bad {traceJSON = Just "{"}
  refuse "unrelated violation" bad {diagnostics = "Error: Invariant bounded is violated."}
  refuse "wrong exit" bad {exitCode = ExitSuccess}
  unknown <- check "noSuchInvariant"
  let expectedError = "Error: The invariant noSuchInvariant specified in the configuration file"
      expectedDetail = "is not defined in the specification."
      adjacentLines = zip (BS.lines (diagnostics unknown)) (drop 1 (BS.lines (diagnostics unknown)))
  unless (exitCode unknown == ExitFailure 151 && traceJSON unknown == Nothing &&
          errors unknown == [expectedError] && (expectedError, expectedDetail) `elem` adjacentLines) $
    reject unknown "expected an undefined invariant"
  refuse "undefined invariant" unknown

-- Hold both callbacks open at the barrier. A failed compile cancels its peer.
type Session = (String, FilePath)

exercise :: MVar Session -> MVar Session -> IO FilePath
exercise ready peer = withCompiledModel "Counter.qnt" $ \model -> do
  let workspace = modelWorkspace model
      endpoint = compilerEndpoint model
  putMVar ready (endpoint, workspace)
  (otherEndpoint, otherWorkspace) <- takeMVar peer
  when (endpoint == otherEndpoint || workspace == otherWorkspace) $
    fail "concurrent models shared an endpoint or workspace"
  verify model
  pure workspace

pair :: IO ()
pair = do
  left <- newEmptyMVar
  right <- newEmptyMVar
  (a, b) <- concurrently (exercise left right) (exercise right left)
  stale <- mapM doesPathExist [a, b]
  when (or stale) $ fail "model workspace survived"

main :: IO ()
main = do
  -- Group delivery and launcher forwarding can both reach us. Interrupt
  -- the owner once, so the second signal cannot interrupt its cleanup.
  owner <- myThreadId
  cancelled <- newIORef False
  let cancel = do
        already <- atomicModifyIORef' cancelled (\old -> (True, old))
        unless already (throwTo owner UserInterrupt)
  mapM_ (\sig -> installHandler sig (Catch cancel) Nothing) [sigINT, sigTERM]
  completed <- timeout (540 * 1000000) pair
  case completed of
    Nothing -> fail "Counter pair timed out"
    Just () ->
      (putStrLn "PASS two isolated runs, 4 generated / 3 distinct / 0 queued, belowTwo exit 12 [0,1,2], rejection controls and cleanup"
        >> hFlush stdout) `catchIOError` \err ->
          die ("counter-smoke: stdout: " ++ show err)
