{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value, encode)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy.Char8 as L
import qualified Data.Text as T
import Storage.Handoff (report)
import Storage.Host (observe)
import Storage.Run (launch, readBook, record, recover, register, sample, signal)
import System.Directory (XdgDirectory(XdgState), getXdgDirectory)
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (IOMode(ReadMode), hFlush, stdin, stdout, withBinaryFile)
import System.IO.Error (catchIOError)

input :: Int -> FilePath -> IO B.ByteString
input limit path = withBinaryFile path ReadMode $ \h -> do
  raw <- B.hGet h (limit + 1)
  unless (B.length raw <= limit) (die "input too large")
  pure raw

output :: Either String Value -> IO ()
output = either die (L.putStrLn . encode)

main :: IO ()
main = run `catchIOError` const (die "storage-run I/O failure. Hold and reconcile private state.")
  where
    run = do
      args <- getArgs
      dir <- getXdgDirectory XdgState "bbb-capacity"
      let book = readBook dir
          accepted msg = either die (const (putStrLn msg))
          view f = book >>= output . fmap f
          large = input (16 * 1024 * 1024)
      case args of
        ["start",file] -> input 65536 file >>= launch dir observe >>= accepted "registered and reserved"
        ["record",file] -> input 65536 file >>= record dir >>= accepted "recorded"
        ["signal"] -> B.hGet stdin 4097 >>= output . signal
        ["sample",ident,part,coverage,inventory,git] | coverage `elem` ["complete","partial"] -> do
          scan <- large inventory
          trees <- large git
          sample dir (T.pack ident) (T.pack part) (coverage == "partial") scan trees >>= accepted "recorded"
        ["register"] -> view register
        ["recover"] -> view recover
        [mode,ident] | mode `elem` ["summary","local"] -> do
          loaded <- book
          either die putStr (loaded >>= report (mode == "summary") (T.pack ident))
        _ -> die "usage: storage-run start PLAN | record EVENT | signal | sample RUN PART (complete|partial) INVENTORY GIT | register | recover | (summary|local) RUN"
      hFlush stdout
