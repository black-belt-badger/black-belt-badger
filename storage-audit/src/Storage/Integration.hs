{-# LANGUAGE OverloadedStrings #-}
module Storage.Integration
  ( Policy, identity, Integration(..), inspect, collectDelivery ) where

import Control.Monad (forM)
import Data.Aeson
import qualified Data.Aeson.KeyMap as K
import Data.Aeson.Types (Parser, parseMaybe)
import Data.Char (isAscii, isAlphaNum, isHexDigit)
import Data.List (sort)
import Data.Text (Text)
import Data.Time (UTCTime)
import qualified Replay as R
import Storage.Input (check, nonempty, unique)

-- The reviewed policy is independent of the runs returned by GitHub.
data Required = Required Integer Text Text [Text]
data Policy = Policy R.Plan Integer String [Required]

identity :: Policy -> R.Identity
identity (Policy plan _ _ _) = R.proposed plan

positive :: Integer -> Parser Integer
positive n = check (n > 0) >> pure n

instance FromJSON Required where
  parseJSON = withObject "workflow" $ \o -> do
    jobs <- o .: "jobs" >>= mapM nonempty
    check (not (null jobs) && unique jobs)
    Required <$> (o .: "id" >>= positive) <*> (o .: "path" >>= nonempty)
             <*> (o .: "name" >>= nonempty) <*> pure jobs

instance FromJSON Policy where
  parseJSON = withObject "policy" $ \o -> do
    plan <- o .: "plan"
    let i = R.proposed plan
        slug s = not (null s) && s /= "." && s /= ".." &&
          all (\c -> isAscii c && (isAlphaNum c || c `elem` ("._-" :: String))) s
        (owner, repo) = break (== '/') (R.repository i)
    check (slug owner && not (null repo) && slug (drop 1 repo))
    check (R.issue i > 0 && R.pr i > 0 && R.target i == "main" && not (null (R.branch i)))
    landed <- o .: "landed"
    check (length landed == 40 && all isHexDigit landed && any (/= '0') landed)
    required <- o .: "required"
    check (not (null required) && unique [wid | Required wid _ _ _ <- required])
    Policy plan <$> (o .: "repositoryId" >>= positive) <*> pure landed <*> pure required

-- Only fixed endpoints, validated slugs, object IDs and positive numbers cross
-- the request boundary. Never follow URLs supplied by a PR or a run.
collectDelivery :: (String -> IO Value) -> Policy -> IO Value
collectDelivery get (Policy plan _ landed required) = do
  let i = R.proposed plan
      fetch suffix = get ("repos/" ++ R.repository i ++ "/" ++ suffix)
      ref = fetch "git/ref/heads/main"
  first <- ref
  pull <- fetch ("pulls/" ++ show (R.pr i))
  commit <- fetch ("git/commits/" ++ landed)
  runs <- fetch ("actions/runs?event=push&branch=main&per_page=100&head_sha=" ++ landed)
  let attempts response = do
        rs <- page "workflow_runs" response
        check (length rs <= length required)
        mapM (\r -> (,) <$> (r .: "id" >>= positive) <*> (r .: "run_attempt" >>= positive)) rs
  jobs <- forM (maybe [] id (parseMaybe attempts runs)) $ \(rid, n) ->
    fetch ("actions/runs/" ++ show rid ++ "/attempts/" ++ show n ++ "/jobs?per_page=100")
  branches <- fetch "branches?per_page=100"
  final <- ref
  pure $ object ["before" .= first, "pull" .= pull, "commit" .= commit, "runs" .= runs,
                 "jobs" .= jobs, "branches" .= branches, "after" .= final]

page :: Key -> Value -> Parser [Object]
page key = withObject "page" $ \o -> do
  rows <- o .: key
  n <- o .: "total_count"
  check (length rows == n && n <= 100)
  pure rows

data Integration = Integration
  { deliveryHolds :: [String], replayResult :: String, remoteMatches :: Bool }

-- GitHub supplies one run per required workflow, each with its own attempt
-- and jobs. Project each independently into replay's single observed CI slot.
inspect :: Policy -> UTCTime -> Value -> Parser Integration
inspect (Policy plan repositoryId landed required) now = withObject "delivery" $ \o -> do
  let i = R.proposed plan
      ref key = do
        r <- o .: key
        check (K.lookup "ref" r == Just "refs/heads/main")
        obj <- r .: "object"
        check (K.lookup "type" obj == Just "commit")
        obj .: "sha"
  before <- ref "before"
  after <- ref "after"
  pull <- o .: "pull"
  base <- pull .: "base"
  source <- pull .: "head"
  repo <- base .: "repo"
  fork <- source .: "repo"
  let sameRepo r = K.lookup "id" r == Just (toJSON repositoryId) &&
                   K.lookup "full_name" r == Just (toJSON (R.repository i))
  actual <- R.Identity <$> repo .: "full_name" <*> pure (R.issue i) <*> pull .: "number"
             <*> source .: "ref" <*> base .: "ref" <*> base .: "sha" <*> source .: "sha"
  merged <- pull .: "merged_at"
  result <- pull .: "merge_commit_sha"
  commit <- o .: "commit"
  tree <- commit .: "tree" >>= (.: "sha")
  parents <- commit .: "parents" >>= mapM (.: "sha")
  let (ps,p) = case parents of
        [one] -> (Nothing, Just one)
        _ -> (Just parents, Nothing)
      equal = before == landed && after == landed
      observation = R.Observation actual merged result after tree
        (if equal then "equal" else "unknown") (if equal then "none" else "unknown") ps p now
      origin = sameRepo repo && sameRepo fork &&
        K.lookup "default_branch" repo == Just "main" && K.lookup "merged" pull == Just (Bool True)
      pin = result == Just landed && K.lookup "sha" commit == Just (toJSON landed)
      coverage capture = do
        runs <- capture .: "runs" >>= page "workflow_runs"
        groups <- capture .: "jobs" >>= mapM (page "jobs")
        check (length runs == length required && length runs == length groups)
        ids <- mapM (.: "id") runs :: Parser [Integer]
        jobIds <- mapM (.: "id") (concat groups) :: Parser [Integer]
        check (unique ids && unique jobIds && all (>0) jobIds)
        mapM (oneRun repositoryId landed (zip runs groups)) required
      verified = parseMaybe coverage o
      verdicts = case verified of
        Nothing -> [R.verdict plan (observation [])]
        Just rs -> [R.verdict plan (observation [r]) | r <- rs]
      replay = case filter (/= R.Verified) verdicts of
        [] -> R.Verified
        v:_ -> v
      reasons = [ "repository-or-merge" | not origin ] ++
                [ "landed-revision" | not pin ] ++
                [ "main-history" | not equal ] ++
                [ "push-coverage" | Nothing <- [verified] ] ++
                [ R.render replay | replay /= R.Verified ]
  branches <- o .: "branches"
  tips <- mapM (\b -> (,,) <$> b .: "name" <*> (b .: "commit" >>= (.: "sha"))
                          <*> pure (K.lookup "protected" b)) branches
  pure (Integration reasons (R.render replay)
    ([(tip,protected) | (name,tip,protected) <- tips, name == R.branch i] ==
      [(R.headSha i,Just (Bool False))]))

oneRun :: Integer -> String -> [(Object,[Object])] -> Required -> Parser R.Run
oneRun repoId landed groups (Required wid path name expected) = do
  (r, jobs) <- case [(r,js) | (r,js) <- groups, K.lookup "workflow_id" r == Just (toJSON wid)] of
    [pair] -> pure pair
    _ -> fail "missing or ambiguous workflow"
  rid <- r .: "id" >>= positive
  attempt <- r .: "run_attempt" :: Parser Int
  let matches obj key val = K.lookup key obj == Just (toJSON val)
      successful obj = K.lookup "status" obj == Just "completed" &&
                       K.lookup "conclusion" obj == Just "success" && matches obj "head_sha" landed
      belongs job = matches job "run_id" rid && matches job "run_attempt" attempt && successful job
  repo <- r .: "repository"
  source <- r .: "head_repository"
  names <- mapM (.: "name") jobs
  check (matches repo "id" repoId && matches source "id" repoId && matches r "path" path &&
         matches r "name" name && K.lookup "head_branch" r == Just "main" &&
         successful r && all belongs jobs && sort names == sort expected)
  R.Run "CI" <$> r .: "event" <*> r .: "head_sha" <*> r .: "conclusion" <*> pure rid
    <*> pure attempt <*> r .: "run_started_at" <*> r .: "updated_at"
