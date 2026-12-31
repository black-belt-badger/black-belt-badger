module Main (main) where

import Control.Exception (bracket, try)
import Control.Monad (forM_, unless, when)
import Data.List (isInfixOf)
import JointProcess (captureProcess, loggedProcess, commandFailure, solverDiagnostic)
import System.Directory (doesPathExist)
import System.Exit (ExitCode(..))
import System.IO.Error (ioeGetErrorString, tryIOError)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (createNamedPipe, ownerModes)
import System.Posix.IO (OpenMode(ReadWrite), closeFd, defaultFileFlags, openFd)
import System.Process (proc)
import System.Timeout (timeout)
import Verification.Process.Interactive (ChildTimeout(..))

main :: IO ()
main = do
  completed <- timeout (15 * 1000000) checks
  maybe (fail "offline process tests exceeded watchdog") pure completed

checks :: IO ()
checks = withSystemTempDirectory "joint-process-test" $ \directory -> do
  let marker = directory </> "pid"
  outcome <- try $
    captureProcess 1000000 $
      proc "sh" ["-c", "trap '' TERM; echo $$ > \"$1\"; exec sleep 15", "test-worker", marker]
  case outcome of
    Left (ChildTimeout _) -> pure ()
    Right _ -> fail "expected an owned worker deadline"
  pids <- lines <$> readFile marker
  pid <- case pids of
    [value] -> pure value
    _ -> fail "missing worker readiness marker"
  remains <- doesPathExist ("/proc" </> pid)
  when remains $ fail "TERM-resistant worker survived the deadline"
  putStrLn "PASS deadline stopped and reaped a TERM-resistant worker"

  forM_ [False, True] $ \removeLog -> do
    let path = directory </> "build.log"
        action = if removeLog then "echo diagnostic; unlink \"$1\"; exit 17"
                 else "echo diagnostic; exit 17"
    code <- loggedProcess 1000000 path (proc "sh" ["-c", action, "test-cabal", path])
    unless (code == ExitFailure 17) $ fail ("expected synthetic Cabal status 17, got " ++ show code)
    result <- tryIOError (commandFailure ["cabal","build"] code (Just path) :: IO ())
    message <- either (pure . ioeGetErrorString) (const (fail "false command success")) result
    let detail = if removeLog then "Could not read build log" else "diagnostic"
    unless ("cabal build failed: ExitFailure 17" `isInfixOf` message && detail `isInfixOf` message) $
      fail ("unexpected diagnostic: " ++ message)
    putStrLn ("PASS original exit 17 with " ++ if removeLog then "missing log" else "readable log")

  let solverLog = directory </> "solver.log"
      fifo = directory </> "open-fifo"
      expected = "rejecting: aeson-2.3.3.0 (ollama-client => aeson>=2.2 && <2.3)"
      solve script args = loggedProcess 1000000 solverLog (proc "sh" (["-c", script, "test-solver"] ++ args))
      expectFailure code primary secondary = do
        result <- tryIOError (solverDiagnostic code solverLog)
        case result of
          Left err | all (`isInfixOf` ioeGetErrorString err) [primary, secondary] -> pure ()
          _ -> fail ("unexpected solver outcome: " ++ show result)
      primaryFailure = "cabal build --dry-run (expected Ollama Client constraint) failed: ExitFailure 17"

  code <- solve "printf '%s\\n' \"$1\"; exit 17" [expected]
  found <- solverDiagnostic code solverLog
  unless (code == ExitFailure 17 && found == expected) $ fail "expected the pinned solver conflict"
  expectFailure ExitSuccess "unexpected success solving the incompatible Hekate profile" ""

  missing <- solve "unlink \"$1\"; exit 17" [solverLog]
  expectFailure missing primaryFailure "Could not read build log"

  createNamedPipe fifo ownerModes
  bracket (openFd fifo ReadWrite defaultFileFlags) closeFd $ \_ -> do
    replaced <- solve "unlink \"$1\"; ln -s \"$2\" \"$1\"; exit 17" [solverLog, fifo]
    completed <- timeout 2000000 $ expectFailure replaced primaryFailure "expected a regular log file"
    maybe (fail "solver log read blocked on an open FIFO") pure completed
  putStrLn "PASS expected conflict, unexpected success, missing log and held-open FIFO"
