{-# LANGUAGE OverloadedStrings #-}
module CapacitySpec (spec, state, fixture) where

import Control.Concurrent (threadDelay)
import Control.Monad (forM_, void)
import qualified Data.ByteString.Char8 as B
import Data.Either (isLeft)
import qualified Data.Map.Strict as M
import Data.Text (Text)
import Evidence.JSON (decodeEvidence)
import Storage.Capacity
import Storage.Host (parseFree)
import Storage.Ledger (Action(..), replay, transact)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (createLink, setFileMode)
import System.Posix.IO.ByteString (closeFd, createPipe, fdRead, fdWrite)
import System.Posix.Process (ProcessStatus(..), exitImmediately, forkProcess, getProcessStatus)
import System.Posix.Signals (Handler(Default), installHandler, realTimeAlarm, scheduleAlarm)
import Test.Hspec

system, extra, memory :: Mount
system = Mount "/" "ext4" (Just "sample-system") "8:1" 11 "/" True
extra = Mount "/sample/disk" "ext4" (Just "sample-extra") "8:2" 12 "/" True
memory = Mount "/tmp" "tmpfs" Nothing "0:8" 13 "/" True

sampleDisks :: Profile -> M.Map Text Sample
sampleDisks p = M.intersection disks (volumes p)
  where
    disks = M.fromList [(name, Sample m (Just (Amount 2000 20))) |
                        (name,m) <- [("internal",system),("external",extra),("temp",memory)]]

locations :: Profile -> M.Map Text Mount
locations p = M.mapWithKey mount (roots p)
  where
    disk = if kind p == "external-volume" then extra else system
    mount "runner" _ = disk { mountId = 99, target = "/sample/native/runner", fsRoot = "/managed" }
    mount "scratch" _ = disk
    mount "tmp" _ = memory
    mount _ _ = system

fixture :: Profile -> Either String Spaces
fixture p = validate p (sampleDisks p) (locations p)

request :: Text -> Integer -> Integer -> Request
request name b i = Request name (M.singleton "scratch" (Amount b i))

state :: B.ByteString -> (FilePath -> IO a) -> IO a
state config action = withSystemTempDirectory "capacity-fixture" $ \dir -> do
  let write name content = B.writeFile (dir </> name) content >> setFileMode (dir </> name) 0o600
  write "profile.json" config
  write "claims.jsonl" ""
  action dir

-- Two OS processes start together. Keep the measurement window open to
-- expose an unlocked read/decide/append. Bound even a stuck child.
race :: FilePath -> IO ()
race dir = do
  (reader, writer) <- createPipe
  let start name = forkProcess $ do
        void (installHandler realTimeAlarm Default Nothing)
        void (scheduleAlarm 5)
        closeFd writer
        void (fdRead reader 1)
        closeFd reader
        decision <- transact dir Reserve (\p -> threadDelay 80000 >> pure (fixture p)) (request name 700 2)
        exitImmediately $ case decision of
          Right () -> ExitSuccess
          Left "low bytes" -> ExitFailure 2
          _ -> ExitFailure 3
  children <- mapM start ["one","two"]
  closeFd reader
  void (fdWrite writer "go")
  closeFd writer
  results <- mapM (getProcessStatus True False) children
  results `shouldMatchList` map (Just . Exited) [ExitSuccess, ExitFailure 2]
  records <- B.readFile (dir </> "claims.jsonl")
  fmap M.size (replay records) `shouldBe` Right 1

spec :: Spec
spec = do
  describe "capacity probes" $ do
    it "uses available blocks and preserves exhausted inodes" $
      parseFree "4096 12 350 0" `shouldBe` Just (Amount 49152 0)
    it "holds unknown, malformed or inconsistent capacity" $
      map parseFree ["4096 1 0 0", "4096 -1 2 0", "4096 1 2 3", "?"] `shouldBe` replicate 4 Nothing
    it "rejects duplicate keys, unknown estimates and negative counts" $ do
      let bad b = isLeft (decodeEvidence b :: Either String Request)
      mapM_ (`shouldSatisfy` bad)
        ["{\"run\":\"a\",\"run\":\"b\",\"growth\":{}}",
         "{\"run\":\"a\",\"growth\":{\"scratch\":{\"bytes\":null,\"inodes\":1}}}",
         "{\"run\":\"a\",\"growth\":{\"scratch\":{\"bytes\":1,\"inodes\":-1}}}"]
  forM_ ["internal-only","external-volume"] $ \name -> describe name $ do
    config <- runIO (B.readFile ("example/" ++ name ++ ".json"))
    p <- runIO (either fail pure (decodeEvidence config))
    let disks = sampleDisks p
        places = locations p
        disk = if name == "internal-only" then "internal" else "external"
        decide req = do
          spaces <- fixture p
          ask <- resolve p req
          admit (slots p) spaces M.empty ask
        adjust f = validate p (M.adjust f disk disks) places
        claim dir action = transact dir action (pure . fixture)
    it "accepts ordinary reuse at the reserve and queues a larger isolated proof" $ do
      decide (request "reuse" 1000 10) `shouldBe` Right ()
      decide (request "proof" 1001 10) `shouldBe` Left "low bytes"
    it "adds growth across bind aliases, without pooling tmpfs" $ do
      let pair other = Request "run" (M.fromList [("scratch",Amount 700 3),(other,Amount 400 2)])
      decide (pair "runner") `shouldBe` Left "low bytes"
      decide (pair "tmp") `shouldBe` Right ()
    it "holds exhausted inodes even with free bytes" $ do
      let measured = adjust (\(Sample m _) -> Sample m (Just (Amount 2000 0)))
      (measured >>= \s -> resolve p (request "run" 1 1) >>= admit (slots p) s M.empty)
        `shouldBe` Left "low inodes"
    it "holds unknown capacity and missing media" $ do
      adjust (\(Sample m _) -> Sample m Nothing) `shouldBe` Left "unknown capacity"
      validate p (M.delete disk disks) places `shouldBe` Left "missing volume"
    it "refuses a second pool for a mounted alias" $
      validate p (M.insert "temp" (Sample system (Just (Amount 2000 20))) disks) places
        `shouldBe` Left "duplicate filesystem"
    it "requires a known destination, a nonzero estimate and an explicit device" $ do
      decide (Request "run" (M.singleton "elsewhere" (Amount 1 1))) `shouldBe` Left "unknown destination"
      decide (request "run" 0 0) `shouldBe` Left "missing estimate"
      adjust (\(Sample m free) -> Sample (m { fsUUID = Nothing }) free) `shouldSatisfy` isLeft
    it "refuses wrong UUIDs, substituted mounts and read-only aliases" $ do
      let change f = adjust (\(Sample m free) -> Sample (f m) free)
      change (\m -> m { fsUUID = Just "other" }) `shouldBe` Left "wrong or read-only volume"
      change (\m -> m { target = "/other" }) `shouldBe` Left "wrong or read-only volume"
      validate p disks (M.adjust (\m -> m { writable = False }) "runner" places) `shouldSatisfy` isLeft
      validate p disks (M.insert "scratch" (if disk == "external" then system else extra) places)
        `shouldBe` Left "root on wrong or read-only volume"
    it "grants just one of two simultaneous starts" $ state config race
    it "leaves no partial claim when one filesystem cannot fit" $ state config $ \dir -> do
      let mixed = Request "trial" (M.fromList [("scratch",Amount 1 1),("tmp",Amount 2000 1)])
      claim dir Reserve mixed `shouldReturn` Left "low bytes"
      claim dir Check (request "trial" 100 1) `shouldReturn` Right ()
      B.readFile (dir </> "claims.jsonl") `shouldReturn` ""
    it "charges remaining growth once and cannot enlarge or replay a spent claim" $ state config $ \dir -> do
      claim dir Reserve (request "one" 700 2) `shouldReturn` Right ()
      claim dir Check (request "two" 400 2) `shouldReturn` Left "low bytes"
      claim dir Remaining (request "one" 701 2) `shouldReturn` Left "invalid remaining growth"
      claim dir Remaining (request "one" 500 1) `shouldReturn` Right ()
      claim dir Check (request "two" 500 9) `shouldReturn` Right ()
      claim dir Remaining (Request "one" M.empty) `shouldReturn` Right ()
      claim dir Check (request "two" 1000 10) `shouldReturn` Right ()
      claim dir Reserve (request "one" 1 1) `shouldReturn` Left "run already recorded"
    it "queues a start once all configured slots are occupied" $ state config $ \dir -> do
      forM_ (take (slots p) ["one","two","three"]) $ \run ->
        claim dir Reserve (request run 1 1) `shouldReturn` Right ()
      claim dir Reserve (request "next" 1 1) `shouldReturn` Left "concurrency limit"
    it "leaves an interrupted journal untouched" $ state config $ \dir -> do
      let journal = dir </> "claims.jsonl"
      B.writeFile journal "{\"new\":"
      claim dir Reserve (request "one" 1 1) `shouldReturn` Left "incomplete ledger"
      B.readFile journal `shouldReturn` "{\"new\":"
    it "holds a claim when the volume cannot be measured under lock" $ state config $ \dir -> do
      let failed _ = pure (Left "unknown capacity")
      transact dir Reserve failed (request "one" 1 1) `shouldReturn` Left "unknown capacity"
      B.readFile (dir </> "claims.jsonl") `shouldReturn` ""
    it "rejects a shared ledger inode" $ state config $ \dir -> do
      createLink (dir </> "claims.jsonl") (dir </> "alias")
      claim dir Reserve (request "one" 1 1) `shouldThrow` anyIOException
