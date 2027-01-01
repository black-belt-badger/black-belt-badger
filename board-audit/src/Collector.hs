module Collector (collect, requestSeconds, installCancellation) where

import Control.Concurrent (myThreadId, threadDelay, throwTo)
import Control.Concurrent.Async (concurrently)
import Control.Exception (AsyncException(UserInterrupt), bracket, finally, uninterruptibleMask_)
import Control.Monad (unless, when)
import qualified Data.ByteString as BS
import Data.IORef (atomicModifyIORef', newIORef)
import GHC.Clock (getMonotonicTimeNSec)
import System.Environment (lookupEnv)
import System.Exit (ExitCode, die)
import System.IO (hClose)
import System.Posix.Signals (Handler(Catch), installHandler, sigINT, sigKILL, sigTERM, signalProcess)
import System.Process
import System.Timeout (timeout)
import Text.Read (readMaybe)

requestSeconds :: IO Int
requestSeconds = do
  configured <- lookupEnv "BOARD_AUDIT_GH_TIMEOUT_SECONDS"
  case maybe (Just 60) readMaybe configured of
    Just n | n >= 1 && n <= 3600 -> pure n
    _ -> die "BOARD_AUDIT_GH_TIMEOUT_SECONDS must be an integer from 1 to 3600"

-- Live CLI only. Deliver one cancellation to the owner, including between reads.
installCancellation :: IO ()
installCancellation = do
  owner <- myThreadId
  cancelled <- newIORef False
  let cancel = do
        already <- atomicModifyIORef' cancelled (\old -> (True, old))
        unless already (throwTo owner UserInterrupt)
  mapM_ (\sig -> installHandler sig (Catch cancel) Nothing) [sigINT, sigTERM]

collect :: Int -> [String] -> IO (Maybe (ExitCode, BS.ByteString, BS.ByteString))
collect seconds args = bracket start release $ \(_, output, errors, child) ->
  case (output, errors) of
    (Just out, Just err) -> timeout (seconds * 1000000) $ do
      (bytes, diagnostics) <- concurrently (BS.hGetContents out) (BS.hGetContents err)
      code <- poll child
      pure (code, bytes, diagnostics)
    _ -> ioError (userError "missing GitHub output pipes")
  where
    start = createProcess (proc "gh" args) {std_in = NoStream, std_out = CreatePipe, std_err = CreatePipe}
    -- Only this thread polls or signals the child. An unreaped PID cannot
    -- be reused. A completed poll clears the ProcessHandle's PID.
    release (_, out, err, child) =
      stopAndReap child `finally` (mapM_ hClose out `finally` mapM_ hClose err)

poll :: ProcessHandle -> IO ExitCode
poll child = getProcessExitCode child >>= maybe (threadDelay 10000 >> poll child) pure

stopAndReap :: ProcessHandle -> IO ()
stopAndReap child = uninterruptibleMask_ $ do
  pid <- getPid child
  case pid of
    Nothing -> pure ()
    Just owned -> do
      signalProcess sigKILL owned
      start <- getMonotonicTimeNSec
      let reap = do
            result <- getProcessExitCode child
            case result of
              Just _ -> pure ()
              Nothing -> do
                now <- getMonotonicTimeNSec
                when (now - start >= 2000000000) $
                  ioError (userError "GitHub child still awaiting kernel exit after SIGKILL")
                threadDelay 10000
                reap
      reap
