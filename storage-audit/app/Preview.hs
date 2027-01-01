{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Collector (collect, installCancellation)
import Data.Aeson (Value(..), (.:), withObject)
import Data.Aeson.Types (parseMaybe)
import qualified Data.ByteString as B
import Data.Time (getCurrentTime)
import Evidence.JSON (decodeEvidence)
import Storage.Integration (collectDelivery)
import Storage.Preview (Preview(..), policy, preview)
import System.Environment (getArgs)
import System.Exit (ExitCode(ExitSuccess), die)
import System.IO (IOMode(ReadMode), hFlush, stdout, withBinaryFile)
import System.IO.Error (catchIOError)
import System.Timeout (timeout)

main :: IO ()
main = run `catchIOError` const (die "storage-preview I/O failure, hold and recheck privately")

run :: IO ()
run = do
  args <- getArgs
  let (expected, rest) = case args of
        "--expect":stamp:xs -> (Just stamp, xs)
        xs -> (Nothing, xs)
      finish mode raw time delivery = do
        result <- either die pure (preview mode expected raw time delivery)
        putStr (report result)
        hFlush stdout
  case rest of
    ["offline", file, receipt] -> do
      raw <- input file
      delivery <- input receipt >>= decode
      time <- maybe (die "invalid offline time") pure $
        parseMaybe (withObject "delivery" (.: "observedAt")) delivery
      finish "offline" raw time delivery
    ["experiment", file] -> do
      raw <- input file
      now <- getCurrentTime
      finish "experiment" raw now Null
    ["github", file] -> do
      raw <- input file
      req <- decode raw
      plan <- maybe (die "delivery policy required") pure (policy req)
      installCancellation
      delivery <- timeout 120000000 (collectDelivery get plan) >>= maybe unavailable pure
      now <- getCurrentTime
      finish "github" raw now delivery
    _ -> die "usage: storage-preview [--expect GENERATION] (offline CASE RECEIPT | github CASE | experiment CASE)"
  where
    input file = withBinaryFile file ReadMode $ \h -> do
      bytes <- B.hGet h (limit + 1)
      if B.length bytes > limit then die "oversized private input" else pure bytes
    decode bytes = either (const (die "invalid private input")) pure (decodeEvidence bytes)
    limit = 16 * 1024 * 1024
    unavailable = die "GitHub evidence unavailable, hold and recheck privately" :: IO Value
    get endpoint = do
      response <- collect 20 ["api","--hostname","github.com","--method","GET",endpoint]
      case response of
        Just (ExitSuccess, bytes, _) | B.length bytes <= limit -> decode bytes
        _ -> unavailable
