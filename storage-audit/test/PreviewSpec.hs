{-# LANGUAGE OverloadedStrings #-}
module PreviewSpec (spec) where

import Control.Monad (forM_)
import Data.Aeson
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.Either (isLeft)
import Storage.Integration (collectDelivery)
import Storage.Preview (Preview(..), policy, preview)
import Test.Hspec

-- Descend through the first row of each array. Missing fixture fields
-- must fail the test instead of silently turning a control into a no-op.
edit :: [Key] -> (Value -> Value) -> Value -> Value
edit [] f v = f v
edit (k:ks) f (Object o) | Just v <- K.lookup k o =
  Object (K.insert k (edit ks f v) o)
edit ks f v@(Array _) | Success (x:xs) <- fromJSON v = toJSON (edit ks f x : xs)
edit _ _ _ = error "missing fixture marker"

set :: [Key] -> Value -> Value -> Value
set path = edit path . const

spec :: Spec
spec = do
  sample <- runIO (readSample "example/preview.json")
  receipt <- runIO (readSample "example/delivery.json")
  let check mode stamp req = preview mode stamp (L.toStrict (encode req)) (read "2026-01-02 00:10:00 UTC")
      simulate = check "offline" Nothing
      ok = either error id
      rendered r d = report (ok (simulate r d))
      original = ok (simulate sample receipt)
      stale = Just (generation original)
      wrong = String "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      noReady text = text `shouldNotContain` "review only"
      holding req delivery reason = do
        let text = rendered req delivery
        noReady text
        reviewableOutputs (ok (simulate req delivery)) `shouldBe` []
        text `shouldContain` reason
      local path value reason = holding (set path value sample) receipt reason
      run = ["runs","workflow_runs"]
      job = ["jobs","jobs"]
      git = ["git"]
      decl = ["register","runs"]
      end = object ["experiment" .= String "short test"]
      experiment = set ["policy"] Null . set (decl ++ ["work"]) end .
        set ["native","work"] end . set ["native","delivery"] Null .
        edit ["native"] (addEnd True) $ sample
      addEnd closed (Object o) = Object (K.union (K.fromList
        [("ended",Bool closed),("sourceChanges",Bool False),("needsIntegration",Bool False)]) o)
      addEnd _ _ = error "missing native capture"
      trial req = report (ok (check "experiment" Nothing req Null))
  describe "integration and review-only dispositions" $ do
    it "only collects fixed repository reads including the exact run attempt" $ do
      let fixture key = case receipt of
            Object o | Just v <- K.lookup key o -> v
            _ -> error "missing receipt"
          get url = case url of
            "repos/example/project/git/ref/heads/main" -> pure (fixture "before")
            "repos/example/project/pulls/8" -> pure (fixture "pull")
            "repos/example/project/branches?per_page=100" -> pure (fixture "branches")
            "repos/example/project/actions/runs/80/attempts/1/jobs?per_page=100" ->
              case fromJSON (fixture "jobs") of
                Success [page] -> pure page
                _ -> fail "job page missing"
            _ | url == "repos/example/project/git/commits/" ++ replicate 40 '3' -> pure (fixture "commit")
              | url == "repos/example/project/actions/runs?event=push&branch=main&per_page=100&head_sha=" ++
                        replicate 40 '3' -> pure (fixture "runs")
              | otherwise -> fail "unexpected endpoint"
      case fromJSON sample of
        Success req | Just p <- policy req -> do
          observed <- collectDelivery get p
          rendered sample observed `shouldContain` "Delivery checks passed"
        _ -> expectationFailure "invalid policy"
    it "accepts a pinned squash and distinguishes the five owners" $ do
      let text = report original
      reviewableOutputs original `shouldBe` [0]
      text `shouldContain` "Replay verified main"
      text `shouldContain` "private output [0] bytes=8192 review only"
      text `shouldContain` "local checkout [1] bytes=4096 review only"
      text `shouldContain` "local branch bytes=unknown hold checked-out"
      text `shouldContain` "remote ref bytes=unknown review only"
      text `shouldContain` "managed app state bytes=unknown hold native-owner-only"
      text `shouldContain` "retained [2] bytes=128 hold"
      forM_ ["example-7","/sample","example-agent","uuid:","successor","example/project"] $
        \private -> text `shouldNotContain` private
    it "checks both ordered parents for a merge" $ do
      let request = set ["policy","plan","method"] "merge" sample
          parent c = object ["sha" .= replicate 40 c]
          merged a b = set ["commit","parents"] (toJSON [parent a, parent b]) receipt
      rendered request (merged '1' '2') `shouldContain` "Replay verified main"
      holding request (merged '2' '1') "reconcile integration"
    forM_ [(["pull","head","sha"],wrong,"renew review"),
           (["pull","base","sha"],wrong,"renew review"),
           (["pull","number"],Number 9,"renew review"),
           (["pull","head","repo","id"],Number 124,"repository-or-merge"),
           (["pull","base","repo","default_branch"],"other","repository-or-merge"),
           (["pull","merged"],Bool False,"repository-or-merge"),
           (["pull","merge_commit_sha"],wrong,"landed-revision"),
           (["commit","sha"],wrong,"landed-revision"),
           (["commit","parents","sha"],wrong,"reconcile integration"),
           (["commit","tree","sha"],wrong,"reconcile integration"),
           (["before","object","sha"],wrong,"main-history"),
           (["after","object","sha"],wrong,"main-history")] $ \(path,value,reason) ->
      it ("holds changed " ++ show path) $ holding sample (set path value receipt) reason
    it "refuses a second required workflow missing from the response" $ do
      let extra (Array xs) = Array (xs <> pure (object ["id" .= (111::Int),"name" .= String "extra",
                                "path" .= String "extra.yml","jobs" .= [String "other"]]))
          extra _ = error "missing policy"
      holding (edit ["policy","required"] extra sample) receipt "push-coverage"
    it "requires two independent verdicts for two workflows with disjoint job IDs" $ do
      let duplicate f (Array xs) = Array (xs <> fmap f xs)
          duplicate _ _ = error "missing array"
          request = edit ["policy","required"] (duplicate (set ["id"] (Number 74))) sample
          otherRun = set ["id"] (Number 81) . set ["workflow_id"] (Number 74)
          otherJob (Object o) | Just (Number key) <- K.lookup "id" o =
            Object (K.insert "id" (Number (key+10)) (K.insert "run_id" (Number 81) o))
          otherJob _ = error "missing job"
          otherJobs (Array xs) = Array (fmap otherJob xs)
          otherJobs _ = error "missing jobs"
          two f = edit ["jobs"] (duplicate (edit ["jobs"] otherJobs)) .
            edit run (duplicate (f . otherRun)) . set ["runs","total_count"] (Number 2) $ receipt
      rendered request (two id) `shouldContain` "Delivery checks passed"
      holding request (two (set ["event"] "pull_request")) "integrated, push CI pending"
    forM_ [(run ++ ["event"],"pull_request"),(run ++ ["head_sha"],wrong),
           (run ++ ["workflow_id"],Number 81),(run ++ ["head_branch"],"other"),
           (run ++ ["status"],"in_progress"),(run ++ ["conclusion"],"failure"),
           (run ++ ["path"],"other.yml"),(run ++ ["repository","id"],Number 222),
           (run ++ ["updated_at"],"2026-01-02T00:15:00Z"),
           (["runs","workflow_runs"],toJSON ([]::[Value])),(["jobs","total_count"],Number 5),
           (job ++ ["name"],"test"),(job ++ ["run_id"],Number 33),(job ++ ["head_sha"],wrong),
           (job ++ ["run_attempt"],Number 2),(job ++ ["status"],"queued"),(job ++ ["conclusion"],"skipped")] $
      \(path,value) -> it ("requires complete successful push evidence " ++ show path) $
        holding sample (set path value receipt) "integrated, push CI pending"
    it "holds missing, advanced or protected remote refs independently" $
      forM_ [set ["branches"] (toJSON ([]::[Value])), set ["branches","commit","sha"] wrong,
             set ["branches","protected"] (Bool True)] $ \alter -> do
        let text = rendered sample (alter receipt)
        text `shouldContain` "remote ref bytes=unknown hold remote-tip-or-protection"
        text `shouldContain` "private output [0] bytes=8192 review only"
    it "requires a valid repository slug before live collection" $
      simulate (set ["policy","plan","repository"] "../other" sample) receipt `shouldSatisfy` isLeft
  describe "native observations and recheck" $ do
    forM_ [(["native","owner"],"other","owner-or-lineage"),
           (["native","parts"],toJSON [String "successor"],"owner-or-lineage"),
           (["native","delivery","revision"],wrong,"delivery-owner"),
           (["native","observedDigest"],wrong,"retained-evidence"),
           (["native","hold"],"review","explicit-hold"),
           (["native","readersComplete"],Null,"incomplete-use-check"),
           (["native","mountsComplete"],Bool False,"incomplete-use-check"),
           (["inventory","runs","phase"],"running","unfinished-part"),
           (["inventory","errors"],toJSON [String "gap"],"incomplete-inventory"),
           (decl ++ ["state"],"suspended","unfinished-part"),
           (decl ++ ["state"],"failed","unfinished-part")] $
      \(path,value,reason) -> it ("holds " ++ show (path,value)) $ local path value reason
    forM_ [("mounted",Bool False),("sameRoot",Bool False),("readers",Number 1),("leased",Bool True),
           ("otherUsers",Number 1),("exclusive",Null),("outputsOnly",Bool False),("managed",Bool True)] $
      \(key,value) -> it ("requires private scratch " ++ show key) $
        rendered (set ["probes",key] value sample) receipt `shouldContain` "private output [0] bytes=8192 hold"
    it "does not grant ownership from a log association" $
      rendered (set ["inventory","roots","owners"] (toJSON [String "stranger"]) sample) receipt
        `shouldContain` "ownership-or-shared"
    it "holds mixed checkout and scratch even if the probe labels it as output" $
      rendered (set (decl ++ ["checkout"]) "/sample/output/private" sample) receipt
        `shouldContain` "output-only"
    forM_ ([(k,Bool True) | k <- ["dirty","ignored","untracked","locked","prunable","managed",
                                  "protected","default","release","stacked","shared","unpushed","active"]] ++
           [("allVolumesPresent",Bool False),("submodulesClean",Null),("head",wrong),
            ("localTip",wrong),("otherUsers",Number 1)]) $ \(key,value) ->
      it ("holds Git state on " ++ show key) $ do
        let text = rendered (set (git ++ [key]) value sample) receipt
        text `shouldContain` "local checkout [1] bytes=4096 hold"
        text `shouldContain` "remote ref bytes=unknown hold"
    it "binds all resources and remote observations to the same generation" $ do
      generation (ok (check "offline" stale sample receipt)) `shouldBe` generation original
      let changed req delivery = do
            let text = report (ok (check "offline" stale req delivery))
            reviewableOutputs (ok (check "offline" stale req delivery)) `shouldBe` []
            noReady text
            text `shouldContain` "generation-changed"
      changed (set ["inventory","roots","bytes"] (Number 999) sample) receipt
      changed sample (set (job ++ ["id"]) (Number 777) receipt)
      simulate (set ["git","capture"] "other" sample) receipt `shouldSatisfy` isLeft
    it "allows only explicitly ended experiments without outstanding source or delivery" $ do
      trial experiment `shouldContain` "private output [0] bytes=8192 review only"
      trial experiment `shouldNotContain` "remote ref bytes=unknown review only"
      forM_ [("ended",Bool False),("sourceChanges",Bool True),("needsIntegration",Null),
             ("delivery",String "pending")] $ \(key,v) -> noReady (trial (set ["native",key] v experiment))
      check "experiment" Nothing sample Null `shouldSatisfy` isLeft
    it "rejects duplicate evidence keys" $ do
      let bad = "{\"part\":\"other\"," <> B.drop 1 (L.toStrict (encode sample))
      preview "offline" Nothing bad (read "2026-01-02 00:10:00 UTC") receipt `shouldSatisfy` isLeft
  where
    readSample file = either fail pure . eitherDecodeStrict' =<< B.readFile file
