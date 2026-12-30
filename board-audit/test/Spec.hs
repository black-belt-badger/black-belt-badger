{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Audit (audit)
import Control.Monad.Except (runExceptT)
import Control.Monad.Writer.Strict (runWriter, tell)
import Data.Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Lazy as BL
import Data.List (isInfixOf)
import Snapshot
import Test.Hspec

type Pages = [Value]
type Transcript = (Either String (), String)

-- Change a field in the synthetic responses before decoding and checking them.
change :: Key -> Value -> Value -> Pages -> Pages
change key old new = map walk
  where
    walk (Array xs) = Array (fmap walk xs)
    walk (Object fields) = Object (KeyMap.mapWithKey replace fields)
    walk x = x
    replace k v | k == key && v == old = new
                | otherwise = walk v

load :: FromJSON a => FilePath -> IO a
load path = eitherDecodeFileStrict' ("example/" ++ path ++ ".json") >>= either fail pure

main :: IO ()
main = do
  scope <- load "scope"
  api <- load "01" :: IO Pages
  demo <- load "02" :: IO Pages
  family <- load "03" :: IO Pages
  delivery <- load "04" :: IO Pages
  expected <- readFile "example/report.txt"
  let replay a f d =
        let input (Issues "sample-api") = a
            input (Issues "sample-demo") = demo
            input (Cards 3 False) = f
            input (Cards 4 True) = d
            input _ = []
            fetch = pure . BL.toStrict . encode . input
            (result, output) = runWriter $ runExceptT $ audit scope fetch (tell . pure)
        in (result, unlines output) :: Transcript
      run f = replay api f delivery
      inProgress = change "status" (object ["name" .= String "Done"])
                                (object ["name" .= String "In Progress"]) family
      summary = "2 issues | {'CLOSED': 1, 'OPEN': 1}\n"
      incomplete = (Left "Incomplete or changing inventory. Re-read before drawing conclusions.", summary)
      failed = (Left "Incomplete GitHub response for {'project': 3, 'delivery': 'false'}", summary)
  hspec $ do
    describe "offline parity" $ do
      it "unchanged: matches the whole ordered report" $
        run family `shouldBe` (Right (), expected)
      it "in-progress: previews exactly one change without applying it" $ do
        let (rc, output) = run inProgress
        rc `shouldBe` Right ()
        output `shouldContain` "Preview | https://example.invalid/example/sample-api/issues/1 CLOSED/COMPLETED | In Progress -> Done"
        output `shouldContain` "1 Status proposals"
      it "archived: counts the card but only requests review" $ do
        let (rc, output) = run (change "isArchived" (Bool False) (Bool True) inProgress)
        rc `shouldBe` Right ()
        output `shouldContain` "Review | example/sample-api#1 CLOSED/COMPLETED | In Progress, archived=True"
        output `shouldContain` "sample-api | 1 issues, 0 unarchived, 1 archived, 0 absent"
        output `shouldNotSatisfy` isInfixOf "Preview |"
      it "drift: preserves output up to the inconsistent issue" $
        run (change "state" "CLOSED" "OPEN" family) `shouldBe`
          (Left "Concurrent issue change for example/sample-api#1. Re-read.",
           summary ++ "\nProject 3 | 2 unarchived, 0 archived\nDraft | unset | Check café ☕\n")
      it "partial: rejects a missing final page" $ run (take 1 family) `shouldBe` incomplete
      it "repeated: rejects a repeated item ID at constant count" $
        run (change "id" "completed" "draft" family) `shouldBe` incomplete
      it "graphql-error: refuses partial data" $
        run (object ["errors" .= [String "failed"]] : family) `shouldBe` failed
      it "missing: refuses an empty response" $ run [] `shouldBe` failed
    describe "delivery and disposition" $ do
      it "keeps the original closure reason in a preview" $ do
        let duplicate = change "stateReason" "COMPLETED" "DUPLICATE"
        snd (replay (duplicate api) (duplicate inProgress) delivery) `shouldContain` "CLOSED/DUPLICATE |"
      it "excludes parked work from the queue while retaining the parent dependency" $ do
        let parked = change "horizon" Null (object ["name" .= String "Parked"]) delivery
            (rc, output) = replay api family parked
        rc `shouldBe` Right ()
        output `shouldContain` "In Progress (0)"
        output `shouldContain` "example/sample-demo#1 | example/sample-api#2"
      it "refuses incomplete blocker lists" $
        fst (replay api family (change "totalCount" (Number 3) (Number 4) delivery))
          `shouldBe` Left "Incomplete blockers for example/sample-demo#1"
      it "refuses changed workflow options" $
        fst (run (change "name" "Done" "Other" family)) `shouldBe` Left "Project 3 Status options changed"
      it "rejects a second card for one repository-qualified issue" $
        case family of
          [_, second] -> fst (run (change "hasNextPage" (Bool False) (Bool True)
                         (change "id" "completed" "another" [second]) ++ [second]))
            `shouldBe` Left "Multiple cards for example/sample-api#1 in project 3"
          _ -> expectationFailure "expected two synthetic pages"
