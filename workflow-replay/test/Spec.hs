{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Data.Aeson (eitherDecodeFileStrict', withObject, (.:))
import Data.Aeson.Types (parseEither)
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
  describe "evidence boundaries" $ before loadPair $ do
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

loadPair :: IO (Plan, Observation)
loadPair = do
  raw <- eitherDecodeFileStrict' "fixtures/ollama-client.json"
  let pair = withObject "example" $ \o -> (,) <$> o .: "plan" <*> o .: "observed"
  either fail pure (raw >>= parseEither pair)
