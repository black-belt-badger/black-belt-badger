{-# LANGUAGE OverloadedStrings #-}

module Replay
  ( Identity(..), Plan(..), Observation(..), Run(..)
  , Verdict(..), verdict, render, readReceipt
  ) where

import Data.Aeson
import Data.Aeson.Types (Parser)
import Data.Char (isHexDigit)
import Data.Time (UTCTime)
import System.Exit (die)

data Identity = Identity
  { repository :: String, issue :: Int, pr :: Int, branch :: String
  , target :: String, base :: String, headSha :: String
  } deriving (Eq, Show)

data Plan = Plan
  { proposed :: Identity, method :: String, expectedTree :: String
  , checks :: [Value]
  } deriving Show

data Observation = Observation
  { actual :: Identity, mergedAt :: Maybe UTCTime, result :: Maybe String
  , tip :: String, tree :: String, ancestry :: String, intervening :: String
  , parents :: Maybe [String], parent :: Maybe String
  , observedAt :: UTCTime, runs :: [Run]
  } deriving Show

data Run = Run
  { name :: String, event :: String, sha :: String, status :: String
  , runId :: Integer, attempt :: Int, started :: UTCTime, updated :: UTCTime
  } deriving Show

data Verdict = RenewReview | Reconcile | Pending | Verified deriving (Eq, Show)

render :: Verdict -> String
render RenewReview = "renew review"
render Reconcile = "reconcile integration"
render Pending = "integrated, push CI pending"
render Verified = "verified main"

-- Keep the order of the gates. A matching run cannot repair a changed
-- proposal or establish which integration was actually observed.
verdict :: Plan -> Observation -> Verdict
verdict plan seen
  | proposed plan /= actual seen = RenewReview
  | Just landed <- result seen
  , Just merged <- mergedAt seen
  , target ident == "main"
  , correctParents
  , landed `notElem` [base ident, headSha ident]
  , tree seen == expectedTree plan
  , tip seen == landed
  , ancestry seen == "equal"
  , intervening seen == "none" = checkPush landed merged
  | otherwise = Reconcile
  where
    ident = proposed plan
    correctParents = case method plan of
      "merge" -> parents seen == Just [base ident, headSha ident] && parent seen == Nothing
      "squash" -> parent seen == Just (base ident) && parents seen == Nothing
      _ -> False

    -- One observed workflow only. Do not select the newest of several attempts.
    checkPush landed merged
      | checks plan == [object ["name" .= nameCI, "event" .= push, "level" .= String "observed"]]
      , [r] <- [x | x <- runs seen, name x == nameCI, event x == push, sha x == landed]
      , status r == "success", runId r > 0, attempt r > 0
      , merged <= started r, started r <= updated r, updated r <= observedAt seen = Verified
      | otherwise = Pending
    nameCI = "CI"
    push = "push"

readReceipt :: FromJSON a => FilePath -> IO a
readReceipt path = eitherDecodeFileStrict' path >>= either (die . ((path ++ ": ") ++)) pure

oid :: String -> Parser String
oid s | length s == 40 && all isHexDigit s = pure s
      | otherwise = fail "expected a full Git object ID"

identity :: Object -> Parser Identity
identity o = Identity <$> o .: "repository" <*> o .: "issue" <*> o .: "pr"
  <*> o .: "branch" <*> o .: "target" <*> (o .: "base" >>= oid) <*> (o .: "head" >>= oid)

instance FromJSON Plan where
  parseJSON = withObject "plan" $ \o -> Plan <$> identity o <*> o .: "method"
    <*> (o .: "tree" >>= oid) <*> o .: "checks"

instance FromJSON Observation where
  parseJSON = withObject "observation" $ \o -> Observation <$> identity o
    <*> o .: "merged_at" <*> (o .: "result" >>= traverse oid)
    <*> (o .: "tip" >>= oid) <*> (o .: "tree" >>= oid)
    <*> o .: "ancestry" <*> o .: "intervening"
    <*> o .:! "parents" <*> o .:! "parent"
    <*> o .: "observed_at" <*> o .: "checks"

instance FromJSON Run where
  parseJSON = withObject "CI run" $ \o -> Run <$> o .: "name" <*> o .: "event"
    <*> (o .: "sha" >>= oid) <*> o .: "status" <*> o .: "run" <*> o .: "attempt"
    <*> o .: "started" <*> o .: "updated"
