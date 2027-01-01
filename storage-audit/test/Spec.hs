{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import qualified Data.ByteString.Char8 as B
import Data.List (isInfixOf)
import qualified CapacitySpec
import qualified PreviewSpec
import qualified RunSpec
import Storage.Audit (Report(..), audit)
import Test.Hspec

-- Make each negative control fail visibly if the fixture changes under it.
replace :: B.ByteString -> B.ByteString -> B.ByteString -> B.ByteString
replace old new input = case B.breakSubstring old input of
  (_, rest) | B.null rest -> error "fixture marker absent"
  (first, rest) -> first <> new <> B.drop (B.length old) rest

main :: IO ()
main = do
  reg <- B.readFile "example/register.json"
  inv <- B.readFile "example/inventory.json"
  golden <- readFile "example/report.txt"
  let empty = "{\"version\":1,\"runs\":[]}"
      expect owners inventory fragment = case audit False owners inventory of
        Left err -> expectationFailure err
        Right r -> (summary r ++ detail r) `shouldContain` fragment
      reject input = audit False reg input `shouldBe` Left "invalid inventory"
      badRegister input = audit False input inv `shouldBe` Left "invalid register"
  hspec $ do
    CapacitySpec.spec
    PreviewSpec.spec
    RunSpec.spec
    describe "reconciliation" $ do
      it "matches the ranked example, counting the shared store once" $
        fmap (\r -> summary r ++ detail r) (audit False reg inv) `shouldBe` Right golden
      it "accepts a legacy scan without granting ownership to mentioned runs" $
        expect empty inv "Unregistered 2 512"
      it "keeps the previous part attached to the suspended run" $
        expect reg inv "Shared packages fs1 suspended,held"
      it "honours activity even when the registered state says finished" $
        expect reg (replace "\"review\", \"phase\": \"suspended\"" "\"trial\", \"phase\": \"running\"" inv)
          "Declared build fs2 active"
      it "holds a conflict between a controller and the experiment" $
        expect reg (replace "\"owners\": []" "\"owners\": [\"review\"]" inv) "Disputed 1 512"
      it "holds exclusive claims competing for the same store" $
        expect (replace "\"shared\": true" "\"shared\": false" reg) inv "Disputed 1 1024"
      it "holds inconsistent filesystem claims" $
        expect (replace "disk-a" "other" reg) inv "Disputed 1 1024"
      it "holds an outer build containing another run's evidence" $
        expect (replace "/sample/results" "/sample/build/plan.json" reg) inv "Disputed 1 512"
      it "keeps a failed run visible even when the native run is finished" $
        expect (replace "suspended" "failed" reg) (replace "suspended" "finished" inv) "fs1 failed,held"
      it "distinguishes missing from observed zero" $
        expect reg inv "Unregistered 1 0\nMissing roots 1"
      it "preserves integer precision past 2^53" $
        expect reg (replace "1024" "9007199254740993" inv) "bytes 9007199254741505"
    describe "coverage and confidentiality" $ do
      it "makes collector warnings visible even when JSON looks complete" $
        fmap partial (audit True reg inv) `shouldBe` Right True
      it "preserves partial coverage for unreadable parts" $
        fmap partial (audit False reg (replace "\"unreadable_parts\": []" "\"unreadable_parts\": [\"x\"]" inv))
          `shouldBe` Right True
      it "never forwards private names, paths, errors or metadata" $ do
        let input = replace "\"errors\": []" "\"errors\": [\"secret-example\"]" inv
        case audit False reg input of
          Left err -> expectationFailure err
          Right r -> do
            partial r `shouldBe` True
            mapM_ (\k -> (summary r ++ detail r) `shouldNotSatisfy` isInfixOf k)
              ["secret-example","example-author","/sample","previous-review","disk-a","example/project"]
            summary r `shouldNotContain` "Row Bytes"
    describe "input boundary" $ do
      it "rejects a future contract version" $ badRegister (replace "\"version\": 1" "\"version\": 2" reg)
      it "rejects ambiguous run lineages" $ badRegister (replace "previous-review" "trial" reg)
      it "rejects a missing work identity" $ badRegister (replace "\"issue\"" "\"other\"" reg)
      it "rejects path traversal" $ reject (replace "/sample/build" "/sample/../build" inv)
      it "rejects negative allocation" $ reject (replace "512" "-1" inv)
      it "rejects duplicate roots" $ reject (replace "/sample/other" "/sample/build" inv)
      it "rejects nested roots even with a lexical neighbour" $
        reject (replace "/sample/other" "/sample/build/output" (replace "/sample/packages" "/sample/build-alt" inv))
      it "rejects escaped duplicate JSON keys" $ reject (replace "\"mode\":" "\"m\\u006fde\":\"audit\",\"mode\":" inv)
      it "rejects unrelated or trailing JSON" $ reject (inv <> "{}")
      it "rejects a preview without relying on its byte counts" $ reject (replace "\"audit\"" "\"preview\"" inv)
      it "rejects a removal receipt" $ reject (replace "\"removed_bytes\": 0" "\"removed_bytes\": 1" inv)
      it "rejects planned removals" $ reject (replace "\"planned_bytes\": 0" "\"planned_bytes\": 1" inv)
