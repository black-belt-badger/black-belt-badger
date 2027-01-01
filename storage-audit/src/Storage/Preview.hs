{-# LANGUAGE OverloadedStrings #-}
module Storage.Preview (Request, policy, Preview(..), preview) where

import qualified Crypto.Hash.SHA256 as SHA
import Data.Aeson
import qualified Data.Aeson.KeyMap as K
import Data.Aeson.Types (Parser, parseMaybe)
import qualified Data.ByteString.Base16 as Hex
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import Data.Char (isHexDigit)
import Data.List (intercalate, sortOn)
import Data.Ord (Down(..))
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time (UTCTime)
import Evidence.JSON (decodeEvidence)
import qualified Replay as R
import Storage.Audit (Status(Declared), ownership)
import Storage.Input
import Storage.Integration

data Request = Request
  { policy :: Maybe Policy, document :: Object, registry :: [Run], observed :: Inventory
  , selected :: Run, declaration :: Object, native :: Object, probes :: [Object] }

instance FromJSON Request where
  parseJSON = withObject "request" $ \o -> do
    check (K.lookup "version" o == Just (Number 1))
    Register runs <- o .: "register"
    rows <- o .: "register" >>= (.: "runs")
    target <- o .: "part" >>= nonempty
    (r, d) <- case [(r,d) | (r@(Run i _ _ _ _),d) <- zip runs rows, i == target] of
      [one] -> pure one
      _ -> fail "unknown part"
    capture <- o .: "capture" >>= nonempty
    control <- o .: "native"
    inv <- o .: "inventory"
    git <- o .: "git" :: Parser Object
    facts <- o .: "probes"
    paths <- mapM (\f -> f .: "path" >>= absolute) facts
    check (unique paths && all (\f -> K.lookup "capture" f == Just (String capture))
           (control:inv:git:facts))
    p <- o .: "policy"
    work <- d .: "work" :: Parser Object
    check (K.member "experiment" work == maybe True (const False) p)
    Request p o runs <$> parseJSON (Object inv) <*> pure r <*> pure d <*> pure control <*> pure facts

-- Indices into the selected declaration. This is a review result only.
data Preview = Preview
  { generation :: String, report :: String, reviewableOutputs :: [Int] } deriving Show
data Kind = Other String | PrivateOutput Int
data Row = Row Kind (Maybe Integer) [String]

-- The generation binds the full local inputs, policy, mode and observations,
-- not merely the rendered counters. It is a change detector, never authority.
preview :: String -> Maybe String -> B.ByteString -> UTCTime -> Value -> Either String Preview
preview mode expected raw now delivery = do
  req <- either (const (Left "invalid private request")) Right (decodeEvidence raw)
  proof <- case (mode, policy req, delivery) of
    ("experiment", Nothing, Null) -> Right Nothing
    (m, Just p, _) | m `elem` ["github","offline"] ->
      maybe (Left "incomplete delivery evidence") (Right . Just) (parseMaybe (inspect p now) delivery)
    _ -> Left "mode does not match registered work"
  let stamp = B.unpack . Hex.encode . SHA.hash . L.toStrict . encode $
        ("preview-v1" :: String, mode, Object (document req), delivery)
      changed = ["generation-changed" | maybe False (/= stamp) expected]
      common = changed ++ ownerHolds req ++ maybe [] deliveryHolds proof
      rows = candidates req proof common
      result = case proof of
        Nothing -> ["Experiment without delivery"]
        Just integration -> ["Replay " ++ replayResult integration,
          if null (deliveryHolds integration) then "Delivery checks passed"
          else "Delivery hold " ++ intercalate ", " (deliveryHolds integration)]
      label (Other s) = s
      label (PrivateOutput i) = "private output [" ++ show i ++ "]"
      line (Row kind size reasons) = label kind ++ " bytes=" ++ maybe "unknown" show size ++
        if null reasons then " review only" else " hold " ++ intercalate ", " reasons
      text = unlines $ ["Read-only " ++ mode ++ " preview. No action authorized.",
        "Generation " ++ stamp] ++ result ++
        map line (sortOn (\(Row _ bytes _) -> Down bytes) rows) ++
        ["Recheck ownership, evidence, activity, mounts, Git tips and delivery before any separate decision."]
  pure (Preview stamp text [i | Row (PrivateOutput i) _ [] <- rows])

matches :: ToJSON a => Object -> Key -> a -> Bool
matches o k value = K.lookup k o == Just (toJSON value)

-- Missing, null and unknown signals all withhold a positive observation.
require :: String -> Bool -> [String]
require reason ok = [reason | not ok]

ownerHolds :: Request -> [String]
ownerHolds req =
  require "incomplete-inventory" (not partial && matches n "complete" True) ++
  require "owner-or-lineage" (K.lookup "owner" d == K.lookup "owner" n &&
    matches n "parts" parts && matches n "run" controller && matches n "part" ident &&
    K.lookup "work" d == K.lookup "work" n) ++
  require "unfinished-part" (state == "finished" && matches n "state" ("finished" :: Text)
    && all (\i -> lookup i phases == Just "finished") parts) ++
  ["explicit-hold" | hold || K.lookup "hold" n /= Just Null] ++
  require "retained-evidence" (evidenceReady req) ++
  require "incomplete-use-check" (matches n "readersComplete" True &&
    matches n "mountsComplete" True && matches n "usersComplete" True) ++
  case policy req of
    Nothing -> require "experiment-end" (matches n "ended" True && K.lookup "delivery" n == Just Null &&
      matches n "sourceChanges" False && matches n "needsIntegration" False)
    Just p ->
      let i = identity p
          number f = R.repository i ++ "#" ++ show (f i)
      in require "delivery-owner" (matches d "work" (object ["issue" .= number R.issue]) &&
          matches d "branch" (R.branch i) && matches n "delivery"
            (object ["pr" .= number R.pr, "revision" .= R.headSha i]) &&
          matches n "repository" (R.repository i) && matches n "branch" (R.branch i) &&
          matches d "revision" (R.base i) && R.branch i /= R.target i)
  where
    Run ident prev state hold _ = selected req
    parts = prev ++ [ident]
    controller = case prev of
      first:_ -> first
      [] -> ident
    Inventory phases _ partial = observed req
    d = declaration req
    n = native req

-- Verify that a separate evidence claim was inventoried and its manifest
-- was rechecked by the trusted local collector outside the disposable roots.
evidenceReady :: Request -> Bool
evidenceReady req = case parseMaybe parseEvidence (native req) of
  Nothing -> False
  Just (path,digest) -> T.length digest == 64 && T.all isHexDigit digest &&
    T.any (/= '0') digest && matches (native req) "observedDigest" digest &&
    [p | Claim p "evidence" _ _ <- claims] == [path] && any (retained path) claims
  where
    Run _ _ _ _ claims = selected req
    parseEvidence n = (,) <$> (n .: "evidence" >>= absolute) <*> document req .: "expectedDigest"
    retained path claim@(Claim p kind _ _) = p == path && kind == "evidence" &&
      null (snd (resource req claim))

resource :: Request -> Claim -> (Maybe Integer, [String])
resource req (Claim path _ fs shared) = case (roots, facts) of
  ([row@(Root _ bytes owners)], [f]) ->
    (Just bytes, require "ownership-or-shared" (not shared && not (null owners) &&
        ownership (registry req) row == Declared) ++
      require "mount-or-identity" (fs /= Nothing && matches f "filesystem" fs &&
        matches f "mounted" True && matches f "sameRoot" True) ++
      require "readers-or-users" (matches f "readers" (0::Int) && matches f "otherUsers" (0::Int)) ++
      require "native-lock-or-lease" (matches f "locked" False && matches f "leased" False) ++
      require "mixed-or-uncertain" (matches f "exclusive" True && matches f "complete" True &&
        matches f "managed" False))
  _ -> (Nothing, ["missing-observation"])
  where
    Inventory _ allRoots _ = observed req
    roots = [r | r@(Root p _ _) <- allRoots, p == path]
    facts = [f | f <- probes req, matches f "path" path]

candidates :: Request -> Maybe Integration -> [String] -> [Row]
candidates req proof common = map output (zip [0::Int ..] claims) ++ gitRows
  where
    Run _ _ _ _ claims = selected req
    git = case K.lookup "git" (document req) of
      Just (Object g) -> g
      _ -> K.empty
    checkout path = matches (declaration req) "checkout" path && matches git "checkout" path
    gitClaims = [p | Claim p "git" _ _ <- claims, checkout p]
    gitSafe = common ++ require "git-inventory" (matches git "complete" True &&
        matches git "allVolumesPresent" True && length gitClaims == 1) ++
      require "git-head-or-ref" (case policy req of
        Nothing -> False
        Just p -> let i = identity p in matches git "repository" (R.repository i) &&
          matches git "branch" (R.branch i) && matches git "head" (R.headSha i) &&
          matches git "localTip" (R.headSha i)) ++
      require "dirty" (matches git "dirty" False) ++
      require "untracked" (matches git "untracked" False) ++
      require "ignored" (matches git "ignored" False) ++
      require "submodules" (matches git "submodulesClean" True) ++
      require "native-registration" (matches git "registered" True && matches git "prunable" False &&
        matches git "locked" False && matches git "managed" False) ++
      require "protected-or-stacked" (all (\k -> matches git k False)
        ["protected","release","default","stacked","shared","unpushed"]) ++
      require "git-users" (matches git "active" False && matches git "otherUsers" (0::Int))
    refChecks = gitSafe ++ concat [snd (resource req c) | c@(Claim p "git" _ _) <- claims, checkout p]
    gitRows =
      [Row (Other "local checkout") Nothing (gitSafe ++ ["missing-checkout"]) | null gitClaims] ++
      [Row (Other "local branch") Nothing (refChecks ++ require "checked-out" (matches git "checkedOut" False)),
       Row (Other "remote ref") Nothing (refChecks ++ require "remote-tip-or-protection" (maybe False remoteMatches proof)
         ++ require "remote-users" (matches git "remoteUsers" (0::Int) && matches git "remoteProtected" False)),
       Row (Other "managed app state") Nothing ["native-owner-only"]]
    outsideCheckout path = case K.lookup "checkout" (declaration req) of
      Just (String p) -> disjoint [path,p]
      Just Null -> True
      _ -> False
    output (index,c@(Claim path kind _ _)) =
      let (bytes, problems) = resource req c
          label k = Other (k ++ " [" ++ show index ++ "]")
          keep = if kind == "evidence" then "retained-evidence" else "outside-private-outputs"
      in case kind of
        "git" | checkout path -> Row (label "local checkout") bytes (gitSafe ++ problems)
        _ | kind `elem` ["scratch","build"] -> Row (PrivateOutput index) bytes (common ++ problems ++
              require "output-only" (outsideCheckout path &&
                any (\f -> matches f "path" path && matches f "outputsOnly" True) (probes req)))
          | otherwise -> Row (label "retained") bytes [keep]
