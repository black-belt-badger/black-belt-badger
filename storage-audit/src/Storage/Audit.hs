{-# LANGUAGE OverloadedStrings #-}
module Storage.Audit (Report(..), Status(..), audit, ownership) where

import Data.Aeson (FromJSON)
import Data.ByteString (ByteString)
import Data.List (intercalate, sortOn)
import qualified Data.Map.Strict as M
import Data.Ord (Down(..))
import qualified Data.Set as S
import Data.Text (Text)
import qualified Data.Text as T
import Evidence.JSON (decodeEvidence)
import Storage.Input

data Report = Report { partial :: Bool, summary :: String, detail :: String } deriving (Eq,Show)
data Status = Declared | Shared | Disputed | Unregistered deriving (Eq,Show)
type Claims = [(Text,Text,Maybe Text,Bool)]

classify :: Claims -> S.Set Text -> Status
classify [] observed
  | S.size observed > 1 = Shared
  | otherwise = Unregistered
classify claims@((_,kind,fs,_):_) observed
  | not (observed `S.isSubsetOf` owners) = Disputed
  | any (\(_,k,f,_) -> (k,f) /= (kind,fs)) claims = Disputed
  | all (\(_,_,_,shared) -> shared) claims = Shared
  | length claims == 1 = Declared
  | otherwise = Disputed
  where owners = S.fromList [i | (i,_,_,_) <- claims]

active :: [Text] -> Bool
active phases = elem "active" phases || elem "running" phases

-- An exact claim cannot own a whole measurement that also includes a
-- different registered boundary, e.g. a retained plan below a build root.
mixed :: M.Map Text Claims -> Text -> Bool
mixed claims path = parent || child
  where
    parent = any (flip M.member claims . fst) (T.breakOnAll "/" path)
    prefix = path <> "/"
    child = maybe False (T.isPrefixOf prefix . fst) (M.lookupGE prefix claims)

-- Both the host audit and the per-run handoff must agree about attribution.
ownership :: [Run] -> Root -> Status
ownership runs = decide
  where
    aliases = M.fromList [(part,i) | Run i prev _ _ _ <- runs, part <- i:prev]
    logical i = M.findWithDefault i i aliases
    claims = declarations runs
    decide (Root path _ owners)
      | not (null cs) && mixed claims path = Disputed
      | otherwise = classify cs (S.fromList (map logical owners))
      where cs = M.findWithDefault [] path claims

declarations :: [Run] -> M.Map Text Claims
declarations runs = M.fromListWith (++)
  [(p,[(i,k,fs,shared)]) | Run i _ _ _ rs <- runs, Claim p k fs shared <- rs]

-- Public output is assembled only from fixed labels and measurements.
audit :: Bool -> ByteString -> ByteString -> Either String Report
audit warnings register inventory = do
  Register runs <- decode "invalid register" register
  Inventory phases roots gaps <- decode "invalid inventory" inventory
  let aliases = M.fromList [(part,i) | Run i prev _ _ _ <- runs, part <- i:prev]
      logical i = M.findWithDefault i i aliases
      claims = declarations runs
      classifyRoot = ownership runs
      missing = M.keysSet claims S.\\ S.fromList [p | Root p _ _ <- roots]
      native = M.fromListWith (++) [(logical i,[phase]) | (i,phase) <- phases]
      states = M.unionWith (++) native
        (M.fromList [(i,[st]) | Run i _ st _ _ <- runs])
      explicit = S.fromList [i | Run i _ _ True _ <- runs]
      forRun i = M.findWithDefault ["unknown"] i states
      attention i = S.member i explicit || any (/= "finished") (forRun i)
      count phase = show (length (filter (elem phase) (M.elems states)))
      activity linked
        | S.null linked = "unknown"
        | null marks = "finished"
        | otherwise = intercalate "," marks
        where
          observed = concatMap forRun (S.toList linked)
          known = ["finished","active","running","suspended","failed"]
          marks = [label | (label, True) <-
            [ ("active", active observed)
            , ("suspended", elem "suspended" observed)
            , ("failed", elem "failed" observed)
            , ("held", not (S.disjoint linked explicit))
            , ("unknown", any (flip notElem known) observed)
            ]]
      disks = M.fromList (zip (S.toAscList (S.fromList
        [f | Run _ _ _ _ rs <- runs, Claim _ _ (Just f) _ <- rs])) [1::Int ..])
      describe index root@(Root path bytes owners) =
        let cs = M.findWithDefault [] path claims
            observed = S.fromList (map logical owners)
            status = classifyRoot root
            linked = S.union observed (S.fromList [i | (i,_,_,_) <- cs])
            (kind,volume) = case cs of
              (_,k,fs,_):_ | status /= Disputed ->
                (T.unpack k, maybe "?" (("fs" ++) . show) (fs >>= (\f -> M.lookup f disks)))
              _ -> ("unknown","?")
            state = if status == Disputed then "check" else activity linked
            row = unwords [show index,show bytes,show status,kind,volume,state]
        in (bytes,status,row)
      rows = zipWith describe [0::Int ..] roots
      bucket key = let sizes = [n | (n,k,_) <- rows, k == key]
                   in unwords [show key,show (length sizes),show (sum sizes)]
      incomplete = warnings || gaps
      public = unlines $
        [if incomplete then "Coverage partial" else "Coverage as supplied",
         "Observed roots " ++ show (length rows) ++ " bytes " ++ show (sum [n | (n,_,_) <- rows])]
        ++ map bucket [Declared,Shared,Disputed,Unregistered]
        ++ ["Missing roots " ++ show (S.size missing),
            "Runs " ++ show (M.size states) ++ " requiring attention " ++
              show (length (filter attention (M.keys states))),
            "Active " ++ show (length (filter active (M.elems states))) ++
              " suspended " ++ count "suspended" ++ " failed " ++ count "failed" ++
              " explicit holds " ++ show (S.size explicit),
            "No cleanup performed"]
      ranked = unlines (["Row Bytes Ownership Class Filesystem Activity"] ++
        [row | (_,_,row) <- sortOn (\(n,_,_) -> Down n) rows])
  pure (Report incomplete public ranked)
  where
    decode :: FromJSON a => String -> ByteString -> Either String a
    decode msg = either (const (Left msg)) Right . decodeEvidence
