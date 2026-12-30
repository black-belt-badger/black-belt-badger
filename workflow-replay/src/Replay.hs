{-# LANGUAGE OverloadedStrings #-}

module Replay
  ( Identity(..), Plan(..), Observation(..), Run(..)
  , Verdict(..), verdict, render, readReceipt
  ) where

import Data.Aeson
import Data.Aeson.Types (Parser)
import qualified Data.ByteString as BS
import Evidence.JSON (decodeEvidence)
import Data.Char (isHexDigit, toLower)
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

-- A zero ID can describe missing evidence but cannot name a Git object.
-- Check here as well as at the JSON boundary because callers can construct
-- records directly. Only Git IDs are case insensitive.
fullOid :: String -> Bool
fullOid s = length s == 40 && all isHexDigit s

objectId :: String -> Maybe String
objectId s
  | fullOid s && any (/= '0') s = Just (map toLower s)
  | otherwise = Nothing

canonicalIdentity :: Identity -> Maybe Identity
canonicalIdentity i = do
  b <- objectId (base i)
  h <- objectId (headSha i)
  pure i {base = b, headSha = h}

-- Keep the order of the gates. A matching run cannot repair a changed
-- proposal or establish which integration was actually observed.
verdict :: Plan -> Observation -> Verdict
verdict plan seen
  | Just ident <- canonicalIdentity (proposed plan)
  , canonicalIdentity (actual seen) == Just ident = integration ident
  | otherwise = RenewReview
  where
    integration ident
      | Just landed <- result seen >>= objectId
      , Just merged <- mergedAt seen
      , target ident == "main"
      , base ident /= headSha ident
      , correctParents ident
      , landed `notElem` [base ident, headSha ident]
      , Just expected <- objectId (expectedTree plan)
      , objectId (tree seen) == Just expected
      , objectId (tip seen) == Just landed
      , ancestry seen == "equal"
      , intervening seen == "none" = checkPush landed merged
      | otherwise = Reconcile
    correctParents ident = case (method plan, parents seen, parent seen) of
      ("merge", Just ps, Nothing) -> traverse objectId ps == Just [base ident, headSha ident]
      ("squash", Nothing, Just p) -> objectId p == Just (base ident)
      _ -> False

    -- One observed workflow only. Do not select the newest of several attempts.
    checkPush landed merged
      | checks plan == [object ["name" .= nameCI, "event" .= push, "level" .= String "observed"]]
      , [r] <- [x | x <- runs seen, name x == nameCI, event x == push, objectId (sha x) == Just landed]
      , status r == "success", runId r > 0, attempt r > 0
      , merged <= started r, started r <= updated r, updated r <= observedAt seen = Verified
      | otherwise = Pending
    nameCI = "CI"
    push = "push"

readReceipt :: FromJSON a => FilePath -> IO a
readReceipt path = BS.readFile path >>= either (die . ((path ++ ": ") ++)) pure . decodeEvidence

oid :: String -> Parser String
oid s | fullOid s = pure s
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
    <*> (o .:! "parents" >>= traverse (traverse oid)) <*> (o .:! "parent" >>= traverse oid)
    <*> o .: "observed_at" <*> o .: "checks"

instance FromJSON Run where
  parseJSON = withObject "CI run" $ \o -> Run <$> o .: "name" <*> o .: "event"
    <*> (o .: "sha" >>= oid) <*> o .: "status" <*> o .: "run" <*> o .: "attempt"
    <*> o .: "started" <*> o .: "updated"
