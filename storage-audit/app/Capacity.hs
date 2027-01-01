module Main (main) where

import Data.Aeson (FromJSON)
import qualified Data.ByteString as B
import Evidence.JSON (decodeEvidence)
import Storage.Host (discover, inspect, observe)
import Storage.Ledger (Action(..), transact)
import System.Directory (XdgDirectory(XdgState), getXdgDirectory)
import System.Environment (getArgs)
import System.Exit (ExitCode(..), die, exitWith)
import System.IO (hFlush, stderr, hPutStrLn, stdout)
import System.IO.Error (catchIOError)

readJSON :: FromJSON a => FilePath -> IO a
readJSON file = B.readFile file >>= either (const (die "invalid input")) pure . decodeEvidence

main :: IO ()
main = run `catchIOError` const (die "storage-capacity I/O or probe failure, hold and inspect private state")
  where
    run = do
      args <- getArgs
      case args of
        ["discover"] -> discover
        ["inspect", file] -> readJSON file >>= inspect >>= result ""
        ["check", file] -> claim Check file "fits (estimate only)"
        ["reserve", file] -> claim Reserve file "reserved"
        ["remaining", file] -> claim Remaining file "remaining growth recorded"
        _ -> die "usage: storage-capacity discover | inspect PROFILE | (check|reserve|remaining) REQUEST"
      hFlush stdout
    claim action file message = do
      state <- getXdgDirectory XdgState "bbb-capacity"
      request <- readJSON file
      transact state action observe request >>= result message
    result _ (Left reason) = hPutStrLn stderr ("hold: " ++ reason) >> exitWith (ExitFailure 2)
    result "" (Right ()) = pure ()
    result message (Right ()) = putStrLn message
