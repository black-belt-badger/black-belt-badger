module Main (main) where

import qualified Data.ByteString as BS
import Storage.Audit (Report(..), audit)
import System.Environment (getArgs)
import System.Exit (ExitCode(..), die, exitWith)
import System.IO (hFlush, stdout)
import System.IO.Error (catchIOError)

main :: IO ()
main = run `catchIOError` const (die "storage-audit input or output failure")
  where
    run = do
      args <- getArgs
      let (short, rest) = case args of
            "--summary":xs -> (True, xs)
            xs -> (False, xs)
      case rest of
        [coverage, register, inventory] | coverage `elem` ["--complete","--partial"] -> do
          owners <- BS.readFile register
          observations <- BS.readFile inventory
          report <- either die pure (audit (coverage == "--partial") owners observations)
          putStr (summary report ++ if short then "" else detail report)
          hFlush stdout
          if partial report then exitWith (ExitFailure 2) else pure ()
        _ -> die "usage: storage-audit [--summary] (--complete|--partial) REGISTER.json INVENTORY.json"
