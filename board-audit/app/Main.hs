module Main (main) where

import Collector (installCancellation, requestSeconds)
import Audit (audit)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Except (runExceptT, throwError)
import Evidence.JSON (decodeEvidence)
import qualified Data.ByteString as BS
import Data.IORef (newIORef, atomicModifyIORef')
import GHC.IO.Encoding (setLocaleEncoding)
import GitHub (readGitHub)
import Snapshot (Scope(owner))
import System.Environment (getArgs)
import System.Exit (die)
import System.FilePath ((</>))
import System.IO.Error (catchIOError)
import System.IO (hFlush, hSetEncoding, stderr, stdout, utf8)
import Text.Printf (printf)

main :: IO ()
main = do
  setLocaleEncoding utf8
  mapM_ (`hSetEncoding` utf8) [stdout, stderr]
  args <- getArgs
  case args of
    ["offline", file, directory] -> do
      next <- newIORef (1 :: Int)
      run file $ \_ _ -> do
        index <- liftIO $ atomicModifyIORef' next (\i -> (i+1, i))
        liftIO $ BS.readFile (directory </> printf "%02d.json" index)
    ["live", file] -> do
      installCancellation
      seconds <- requestSeconds
      run file $ \org request -> do
        response <- liftIO (readGitHub seconds org request)
        either throwError pure response
    _ -> die "usage: board-audit offline SCOPE.json DIRECTORY | board-audit live SCOPE.json"
  where
    run file source = do
      scope <- BS.readFile file >>= either (die . ((file ++ ": ") ++)) pure . decodeEvidence
      outcome <- runExceptT (audit scope (source (owner scope)) (liftIO . writeLine))
      case outcome of
        Left err -> die ("ValueError: " ++ err)
        Right () -> hFlush stdout `catchIOError` outputFailure

    writeLine line = putStrLn line `catchIOError` outputFailure
    outputFailure err = die ("board-audit: stdout: " ++ show err)
