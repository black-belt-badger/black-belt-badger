{-# LANGUAGE OverloadedStrings #-}
module RunSpec (spec) where

import CapacitySpec (fixture, state)
import Control.Monad (forM_)
import Data.Aeson (encode)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import Data.Either (isLeft)
import qualified Data.Map.Strict as M
import Storage.Audit (audit, summary)
import Storage.Capacity (Amount(..), Request(..))
import Storage.Handoff (report)
import Storage.Ledger (reserveAfter)
import Storage.Run
import System.FilePath ((</>))
import System.Posix.Files (setFileMode)
import Test.Hspec hiding (before)

change :: B.ByteString -> B.ByteString -> B.ByteString -> B.ByteString
change old new raw = case B.breakSubstring old raw of
  (_, rest) | B.null rest -> error "absent fixture marker"
  (prefix, rest) -> prefix <> new <> B.drop (B.length old) rest

git :: B.ByteString
git = "worktree /sample/native/runner/job\0HEAD " <> B.replicate 40 '1' <>
      "\0branch refs/heads/example-7\0\0"

spec :: Spec
spec = do
  let load name = runIO (B.readFile ("example/" ++ name ++ ".json"))
  profile <- load "internal-only"
  job <- load "launch"
  trial <- load "trial"
  resume <- load "resume"
  handoff <- load "handoff"
  scan <- load "sample"
  let sandbox action = state profile $ \dir -> do
        let logPath = dir </> "runs.jsonl"
        B.writeFile logPath ""
        setFileMode logPath 0o600
        action dir
      start dir = launch dir (pure . fixture)
      ok op = op `shouldReturn` Right ()
      reject op = op `shouldSatisfyIO` isLeft
      book dir = readBook dir >>= either fail pure
      journal dir = B.readFile (dir </> "runs.jsonl")
      export dir = L.toStrict . encode . register <$> book dir
      preview dir = book dir >>= either fail pure . report True "job"
      run dir = ok (start dir job)
      snapshot dir = sample dir "job" "job" False
      later = change "1700" "1480" (change "300" "500" scan)
  describe "registration and admission" $ do
    it "refuses an unsafe register before touching the capacity journal" $ sandbox $ \dir -> do
      setFileMode (dir </> "runs.jsonl") 0o644
      start dir job `shouldThrow` anyIOException
      B.readFile (dir </> "claims.jsonl") `shouldReturn` ""
    it "requires a hold owner, an active launch and matching growth" $ sandbox $ \dir -> do
      reject (start dir (change "nextOwner" "unowned" job))
      reject (start dir (change "active" "finished" job))
      reject (start dir (change "/sample/private/job" "/sample/private-other/job" job))
      reject (start dir (change "uuid:sample-system" "uuid:wrong" job))
      reject (start dir (change "700" "2000" job))
      journal dir `shouldReturn` ""
      B.readFile (dir </> "claims.jsonl") `shouldReturn` ""
    it "records one claim and one readable v1 entry despite duplicate starts" $ sandbox $ \dir -> do
      run dir
      reject (start dir job)
      length . B.lines <$> journal dir `shouldReturn` 1
      length . B.lines <$> B.readFile (dir </> "claims.jsonl") `shouldReturn` 1
      reg <- export dir
      fmap summary (audit False reg scan) `shouldSatisfy` either (const False) (elem "Declared 1 300" . lines)
    it "preserves incomplete history and refuses another grant" $ sandbox $ \dir -> do
      B.writeFile (dir </> "runs.jsonl") "{"
      reject (start dir job)
      journal dir `shouldReturn` "{"
      B.readFile (dir </> "claims.jsonl") `shouldReturn` ""
  describe "ZeroShot lineage and read-only handoff" $ do
    it "recovers an absent closeout even though the native phase says finished" $ sandbox $ \dir -> do
      run dir
      ok (snapshot dir scan git)
      setFileMode (dir </> "profile.json") 0o400
      before <- journal dir
      held <- L.toStrict . encode . recover <$> book dir
      held `shouldSatisfy` B.isInfixOf "sample-owner"
      preview dir `shouldSatisfyIO` ("Handoff missing" `inText`)
      journal dir `shouldReturn` before
    it "cannot acknowledge a grant if registration fails" $ sandbox $ \dir -> do
      let failed _ = ioError (userError "synthetic receipt error")
      reserveAfter dir failed (pure . fixture) (Request "blocked" (M.singleton "scratch" (Amount 1 1)))
        `shouldThrow` anyIOException
      B.readFile (dir </> "claims.jsonl") `shouldReturn` ""
    it "follows exact parts through delivery, reports once and preserves earlier ownership" $ sandbox $ \dir -> do
      run dir
      ok (snapshot dir scan git)
      ok (record dir resume)
      ok (sample dir "job" "successor" False later (change "example-7" "private-new-ref" git))
      ok (record dir handoff)
      reg <- export dir
      reg `shouldSatisfy` B.isInfixOf "\"previousParts\":[\"job\"]"
      reg `shouldSatisfy` B.isInfixOf "sample-reviewer"
      fmap summary (audit False reg scan) `shouldSatisfy` either (const False) (elem "Declared 1 300" . lines)
      before <- journal dir
      before `shouldSatisfy` B.isInfixOf "example/project#8"
      ok (record dir handoff)
      before `shouldSatisfy` (not . B.isInfixOf "/sample/unrelated")
      msg <- preview dir
      forM_ ["Parts 2","Handoff recorded","registration changed","Residual bytes 500",
             "Allocation change 200","fs1 -220","Remote branch present"] $ \t -> msg `shouldContain` t
      forM_ ["example","private","sample","job","successor","111111","222222","10000"] $ \t ->
        msg `shouldNotContain` t
      preview dir `shouldReturn` msg
      journal dir `shouldReturn` before
      L.toStrict . encode . recover <$> book dir `shouldReturn` "[]"
    it "rejects broken, repeated, stale and cross-run parts" $ sandbox $ \dir -> do
      run dir
      ok (start dir trial)
      reject (record dir (change "\"resumedFrom\": \"job\"" "\"resumedFrom\": \"unknown\"" resume))
      reject (record dir (change "successor" "trial" resume))
      reject (record dir handoff)
      ok (record dir resume)
      reject (record dir resume)
      reject (snapshot dir scan git)
      reject (record dir (change "nextOwner" "unknown" handoff))
      ok (record dir handoff)
      reject (record dir (change "present" "absent" handoff))
    it "keeps partial coverage, missing and disputed rows out of residual totals" $ sandbox $ \dir -> do
      run dir
      ok (sample dir "job" "job" True scan git)
      preview dir `shouldSatisfyIO` ("Residual bytes unknown" `inText`)
      ok (snapshot dir (change "/sample/private/job" "/sample/other" scan) git)
      preview dir `shouldSatisfyIO` ("Coverage 0/1" `inText`)
      ok (snapshot dir (change "[\"job\"]" "[\"trial\"]" scan) git)
      preview dir `shouldSatisfyIO` ("Residual bytes unknown" `inText`)
    it "refuses a cleanup receipt and malformed or ambiguous Git input" $ sandbox $ \dir -> do
      run dir
      reject (snapshot dir (change "\"removed_bytes\": 0" "\"removed_bytes\": 1" scan) git)
      reject (snapshot dir scan (B.init git))
      reject (snapshot dir scan (git <> git))
  describe "Codex experiments and hook signals" $ do
    it "keeps a trial local and distinct from an ordinary issue" $ sandbox $ \dir -> do
      ok (start dir trial)
      ok (sample dir "trial" "trial" False scan "")
      let end = "{\"type\":\"handoff\",\"run\":\"trial\",\"part\":\"trial\",\"state\":\"finished\",\
                \\"delivery\":null,\"remote\":\"unknown\",\"hold\":{\"nextOwner\":\"reviewer\",\
                \\"reason\":\"local only\",\"recheck\":\"review\"}}"
      ok (record dir end)
      history <- book dir
      report True "trial" history `shouldBe` Left "experiment stays local"
      either fail pure (report False "trial" history) `shouldSatisfyIO` ("Residual bytes 90" `inText`)
      reject (record dir (change "\"job\"" "\"trial\"" resume))
    it "accepts bounded notices only, with no command, path or closing authority" $ do
      let info = "{\"signal\":\"stopped\",\"part\":\"job\",\"run\":\"job\"}"
      signal info `shouldSatisfy` either (const False) (const True)
      mapM_ (\raw -> signal raw `shouldSatisfy` isLeft)
        [B.replicate 4097 ' ', change "stopped" "finished" info,
         change "job" "/tmp/job" info, change "{" "{\"command\":\"x\"," info]

shouldSatisfyIO :: Show a => IO a -> (a -> Bool) -> Expectation
shouldSatisfyIO action predicate = action >>= (`shouldSatisfy` predicate)

inText :: String -> String -> Bool
inText needle body = B.pack needle `B.isInfixOf` B.pack body
