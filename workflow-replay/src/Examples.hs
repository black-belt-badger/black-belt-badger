{-# LANGUAGE OverloadedStrings #-}

module Examples (plain, tooling) where

import Control.Monad (unless)
import Data.Aeson
import Data.Time (UTCTime)
import Paths_workflow_replay (getDataFileName)
import Replay
import System.Exit (die)

data Example = Example Plan Observation UTCTime String
data Timeline = Timeline Example UTCTime UTCTime UTCTime String UTCTime

instance FromJSON Example where
  parseJSON = withObject "example" $ \o -> do
    seen <- o .: "observed"
    Example <$> o .: "plan" <*> parseJSON seen <*> o .: "closed_at"
      <*> withObject "receipt" (.: "issue_state") seen

instance FromJSON Timeline where
  parseJSON value = withObject "timeline" (\o -> Timeline <$> parseJSON value
    <*> o .: "premature_done" <*> o .: "back_in_progress" <*> o .: "done"
    <*> o .: "later_tip" <*> o .: "advanced_at") value

-- The case labels describe one changed input each. A negative case passing
-- means that the recorded problem was detected.
type Case = (String, Plan, Observation, Verdict)

report :: Example -> (Run -> [Case]) -> IO String
report (Example p o closed state) scenarios = do
  let ident = proposed p
      repo = reverse (takeWhile (/= '/') (reverse (repository ident)))
      label = repo ++ " PR #" ++ show (pr ident)
  case (mergedAt o, result o, runs o) of
    (Just merged, Just landed, [r])
      | state == "closed", merged <= closed, closed < started r -> do
          linesOut <- mapM (check label) (scenarios r)
          pure $ unlines ((label ++ " (" ++ method p ++ ") at " ++ landed) : linesOut)
    _ -> die (label ++ ": expected issue closure before CI started")
  where
    check label (title, plan, observation, expected) = do
      let outcome = verdict plan observation
      unless (outcome == expected) $
        die (label ++ " " ++ title ++ ": expected " ++ render expected ++ ", got " ++ render outcome)
      pure ("  " ++ title ++ " -> " ++ render outcome)

plain :: IO String
plain = concat <$> mapM replay ["ollama-client", "sec-edgar-api"]
  where
    replay repo = do
      e@(Example p o _ _) <- getDataFileName ("fixtures/" ++ repo ++ ".json") >>= readReceipt
      let ident = proposed p
          wrong = case method p of
            "merge" -> o {parents = Just [headSha ident, base ident]}
            _ -> o {parent = Just (headSha ident)}
      report e $ \r ->
        [ ("closed issue, no push", p, o {runs = []}, Pending)
        , ("green PR head", p, o {runs = [r {sha = headSha ident}]}, Pending)
        , ("wrong event", p, o {runs = [r {event = "pull_request"}]}, Pending)
        , ("ambiguous attempts", p, o {runs = [r, r {attempt = 2}]}, Pending)
        , ("lost merge receipt", p, o {result = Nothing}, Reconcile)
        , ("changed base", p {proposed = ident {base = replicate 40 '0'}}, o, RenewReview)
        , ("different tree", p, o {tree = replicate 40 '0'}, Reconcile)
        , ("wrong parents", p, wrong, Reconcile)
        , ("recorded push", p, o, Verified)
        ]

tooling :: IO String
tooling = do
  Timeline e@(Example p o closed _) early back done later advanced <-
    getDataFileName "fixtures/haskell-verification-tools.json" >>= readReceipt
  case runs o of
    [r] | started r <= early, early < back, back < updated r, updated r <= done, done < advanced -> pure ()
    _ -> die "Tools #56: status changes must straddle the completed push"

  let final = o {observedAt = done}
  report e $ \r ->
    let during t = o {observedAt = t, runs = [r {status = "in_progress", updated = t}]}
    in [ ("closed-before-start", p, o {observedAt = closed, runs = []}, Pending)
       , ("premature-done", p, during early, Pending)
       , ("reverted-to-in-progress", p, during back, Pending)
       , ("missing-push", p, final {runs = []}, Pending)
       , ("green-on-pr-head", p, final {runs = [r {sha = headSha (proposed p)}]}, Pending)
       , ("failed-push", p, final {runs = [r {status = "failure"}]}, Pending)
       , ("receipt-from-future", p, o {observedAt = early}, Pending)
       , ("green-on-landed", p, final, Verified)
       , ("later-main-tip", p, o {tip = later, ancestry = "ancestor", intervening = "present",
                                   observedAt = advanced}, Reconcile)
       ]
