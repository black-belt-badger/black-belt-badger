module JointProcess
  ( installCancellation, buildDeadline, captureProcess, streamProcess
  , loggedProcess, commandFailure, solverDiagnostic
  ) where

import Control.Concurrent (myThreadId, throwTo)
import Control.Concurrent.Async (concurrently_)
import Control.Exception (Exception, bracket, displayException, onException)
import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.IORef (atomicModifyIORef', newIORef)
import Data.List (find, isInfixOf)
import System.Exit (ExitCode(..))
import System.IO (Handle, SeekMode(AbsoluteSeek), hClose, hFileSize, hSeek, stderr, stdout)
import System.IO.Error (tryIOError)
import System.Posix.Files (getFdStatus, getFileStatus, isRegularFile)
import System.Posix.IO (OpenMode(ReadOnly), closeFd, defaultFileFlags, fdToHandle, nofollow,
                        nonBlock, openFd)
import System.Posix.Signals (Handler(Catch), installHandler, sigINT, sigTERM)
import System.Process (CreateProcess(..), CmdSpec(..), proc)
import Verification.Process.Interactive

data Cancelled = Cancelled deriving Show
instance Exception Cancelled

-- Multiple delivery paths may see the same cancellation. Interrupt the
-- owner once, so it can finish the shared runner's process-group cleanup.
installCancellation :: IO ()
installCancellation = do
  owner <- myThreadId
  cancelled <- newIORef False
  let cancel = do
        already <- atomicModifyIORef' cancelled (\old -> (True, old))
        unless already (throwTo owner Cancelled)
  mapM_ (\signal -> installHandler signal (Catch cancel) Nothing) [sigINT, sigTERM]

buildDeadline :: Int
buildDeadline = 30 * 60 * 1000000

captureProcess :: Int -> CreateProcess -> IO (ExitCode, (B.ByteString, B.ByteString))
captureProcess deadline spec = withChild deadline spec (\pipes -> communicate pipes B.empty)

streamProcess :: Int -> CreateProcess -> IO ExitCode
streamProcess deadline spec = fst <$> withChild deadline spec (\pipes -> do
    hClose (childInput pipes)
    concurrently_ (copy (childOutput pipes) stdout) (copy (childError pipes) stderr))
  where
    copy input output = do
      bytes <- B.hGetSome input 32768
      unless (B.null bytes) (B.hPut output bytes >> copy input output)

-- The shared runner owns its pipes. Open the combined log in the child so
-- both Cabal streams share one descriptor and retain their observed order.
loggedProcess :: Int -> FilePath -> CreateProcess -> IO ExitCode
loggedProcess deadline path spec = case cmdspec spec of
  RawCommand tool args ->
    let redirects = proc "sh" (["-c", "log=$1; shift; exec \"$@\" > \"$log\" 2>&1", "joint-log", path, tool] ++ args)
    in streamProcess deadline spec {cmdspec = cmdspec redirects}
  ShellCommand _ -> fail "expected a direct command for the combined log"

-- Check both the pathname and the opened object. A nonblocking open also
-- prevents a changed pathname from hanging us before the descriptor check.
withRegularLog :: FilePath -> (Handle -> IO a) -> IO a
withRegularLog path = bracket acquire hClose
  where
    requireRegular info = unless (isRegularFile info) $ fail ("expected a regular log file: " ++ path)
    acquire = do
      getFileStatus path >>= requireRegular
      fd <- openFd path ReadOnly defaultFileFlags {nonBlock = True, nofollow = True}
      (getFdStatus fd >>= requireRegular >> fdToHandle fd) `onException` closeFd fd

-- Keep the command status first. Log collection can contribute a bounded
-- excerpt or a secondary error, but cannot replace the original status.
reportFailure :: [String] -> ExitCode -> Maybe (Either IOError B.ByteString) -> IO a
reportFailure command code snapshot =
  fail (unwords command ++ " failed: " ++ show code ++ maybe "" details snapshot)
  where
    details (Left err) = "\nCould not read build log: " ++ displayException err
    details (Right bytes) = "\n" ++ C.unpack (B.drop (max 0 (B.length bytes - 4000)) bytes)

commandFailure :: [String] -> ExitCode -> Maybe FilePath -> IO a
commandFailure command code logPath = do
  snapshot <- traverse (tryIOError . readTail) logPath
  reportFailure command code snapshot
  where
    readTail path = withRegularLog path $ \handle -> do
      size <- hFileSize handle
      hSeek handle AbsoluteSeek (max 0 (size - 4000))
      B.hGet handle 4000

-- Parse and report from the same bounded snapshot. An unreadable or oversized
-- solver log cannot certify the expected rejection.
solverDiagnostic :: ExitCode -> FilePath -> IO String
solverDiagnostic ExitSuccess _ = fail "unexpected success solving the incompatible Hekate profile"
solverDiagnostic code path = do
  let limit = 1024 * 1024
  snapshot <- tryIOError $ withRegularLog path $ \handle -> do
    bytes <- B.hGet handle (limit + 1)
    unless (B.length bytes <= limit) $ fail "solver log exceeds 1 MiB"
    pure bytes
  case snapshot of
    Right bytes | Just line <- find expected (lines (C.unpack bytes)) -> pure line
    _ -> reportFailure ["cabal", "build", "--dry-run (expected Ollama Client constraint)"] code (Just snapshot)
  where
    expected line = all (`isInfixOf` line) ["rejecting:", "2.3.3.0", "ollama-client => aeson>=2.2 && <2.3"]
