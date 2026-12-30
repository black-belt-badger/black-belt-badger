{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Monad (forM_)
import Data.Aeson (eitherDecodeFileStrict', withObject, (.:))
import Data.Aeson.Types (parseEither)
import Data.Char (toUpper)
import Examples (plain, tooling)
import Replay
import Test.Hspec

main :: IO ()
main = hspec $ do
  describe "ordered plain text" $ do
    it "replays nine controls each for a merge and a squash" $
      readFile "test/plain.txt" >>= shouldReturn plain
    it "replays all nine Tools #56 observations and controls" $
      readFile "test/tools-56.txt" >>= shouldReturn tooling
  describe "evidence boundaries" $ before (loadPair "ollama-client") $ do
    it "checks identity before a missing integration" $ \(p, o) ->
      verdict p o {actual = (actual o) {pr = 0}, result = Nothing} `shouldBe` RenewReview
    it "rejects a second parent representation" $ \(p, o) ->
      verdict p o {parent = Just (base (actual o))} `shouldBe` Reconcile
    it "does not infer the workflow from successful runs" $ \(p, o) ->
      verdict p {checks = []} o `shouldBe` Pending
    it "requires a positive run and attempt and ordered timestamps" $ \(p, o) ->
      case runs o of
        [r] -> mapM_ (\x -> verdict p o {runs = [x]} `shouldBe` Pending)
          [r {runId = 0}, r {attempt = 0}, r {started = updated r, updated = started r}]
        _ -> expectationFailure "expected one recorded run"

  forM_ ["ollama-client", "sec-edgar-api"] $ \fixture ->
    describe ("Git object IDs in " ++ fixture) $ before (loadPair fixture) $ do
      it "never verifies either spelling of the PR head or base as the result" $ \(p, o) ->
        forM_ [headSha (proposed p), base (proposed p)] $ \commit ->
          forM_ [commit, upper commit] $ \alias ->
            verdict p (landedAs alias o) `shouldBe` Reconcile
      it "counts a failed rerun even when only its SHA changes case" $ \(p, o) ->
        case runs o of
          [r] -> forM_ [sha r, upper (sha r)] $ \commit -> do
            let failed = r {attempt = 2, status = "failure", sha = commit}
            verdict p o {runs = [r, failed]} `shouldBe` Pending
            verdict p o {runs = [failed, r]} `shouldBe` Pending
          _ -> expectationFailure "expected one recorded run"
      it "accepts equivalent IDs across the proposal, parents, tree, tip and push" $ \(p, o) -> do
        let i = proposed p
            proposal = p {proposed = i {base = upper (base i), headSha = upper (headSha i)}}
        verdict proposal o {tree = upper (tree o), tip = upper (tip o)} `shouldBe` Verified
        verdict p o {parents = fmap (map upper) (parents o), parent = upper <$> parent o,
                     result = upper <$> result o} `shouldBe` Verified
        verdict p o {runs = [r {sha = upper (sha r)} | r <- runs o]} `shouldBe` Verified
      it "refuses matching null IDs as evidence of integration" $ \(p, o) ->
        verdict p (landedAs (replicate 40 '0') o) `shouldBe` Reconcile
      it "requires distinct base and head objects even when the parents agree" $ \(p, o) -> do
        let b = base (proposed p)
            i = (proposed p) {headSha = upper b}
            ps = [b, upper b] <$ parents o
        verdict p {proposed = i} o {actual = i, parents = ps} `shouldBe` Reconcile
      it "keeps branch names case sensitive" $ \(p, o) -> do
        let i = actual o
        verdict p o {actual = i {branch = upper (branch i)}} `shouldBe` RenewReview

upper :: String -> String
upper = map toUpper

landedAs :: String -> Observation -> Observation
landedAs commit o = o {result = Just commit, tip = commit,
                       runs = [r {sha = commit} | r <- runs o]}

loadPair :: String -> IO (Plan, Observation)
loadPair fixture = do
  raw <- eitherDecodeFileStrict' ("fixtures/" ++ fixture ++ ".json")
  let pair = withObject "example" $ \o -> (,) <$> o .: "plan" <*> o .: "observed"
  either fail pure (raw >>= parseEither pair)
