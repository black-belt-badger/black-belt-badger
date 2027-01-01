{-# LANGUAGE OverloadedStrings #-}
module Storage.Handoff (report) where

import Data.List (intercalate)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.Text (Text)
import qualified Data.Text as T
import Storage.Audit (Status(..), ownership)
import Storage.Input (Claim(..), Root(..), Run(..))
import Storage.Run

-- Only fixed labels, validated enums and counters cross the public boundary.
-- Never echo a run key, a path, a free-space map, a ref or a person's name.
report :: Bool -> Text -> Book -> Either String String
report public ident book = do
  s <- maybe (Left "unknown run") Right (M.lookup ident book)
  if public && issue s == Nothing then Left "experiment stays local" else do
    let Run _ prev state _ cs = native s
        header = if public then "<!-- bbb-storage-v1 -->" else "Local storage receipt"
        action | not (handed s) = "Handoff missing. Reconcile with the recorded owner."
               | otherwise = "Handoff recorded. Retain all resources for the next owner."
        count = "Parts " ++ show (1 + length prev) ++ ". Recorded state " ++ T.unpack state ++
                ". Held roots " ++ show (length cs) ++ "."
    pure $ unlines $ [header, count ++ " " ++ action] ++ measurements book s cs ++
      ["Remote branch " ++ T.unpack (remote s) ++ ". Remote bytes unknown. Removed 0 bytes."]

measurements :: Book -> Series -> [Claim] -> [String]
measurements book s cs = case samples s of
  [] -> ["No sample. Residual bytes, peak and changes unknown."]
  snapshots@(latest@(Snapshot part _ _ git free):older) ->
    let Snapshot _ _ _ initialGit initialFree = last snapshots
        now = sizes latest
        before = sizes (last snapshots)
        currentCoverage = covered latest && part == current s
        complete = currentCoverage && all covered older
        comparable = complete && not (null older)
        total = sum now
        peak = maximum (map (sum . sizes) snapshots)
        gitStatus
          | part /= current s || git == Nothing = "unknown"
          | initialGit /= git = "changed"
          | otherwise = "observed"
        observed = observations latest
        counts = "Coverage " ++ show (M.size now) ++ "/" ++ show (length cs) ++
          " declared roots. Unattributed observations " ++ show (M.size observed - M.size now) ++
          ". " ++ (if complete then "As supplied." else "Partial or disputed.")
        delta = if comparable then show (total - sum before) else "unknown"
        freeChange = [label (Just f) ++ " " ++ show (b-a) | (f,b) <- M.toList free,
                      M.member f aliases, Just a <- [M.lookup f initialFree], comparable]
        groups = M.fromListWith (+)
          [((label fs,T.unpack kind,show (classify row)),n) |
            Claim path kind fs _ <- cs, Just n <- [M.lookup path now],
            Just row <- [M.lookup path observed]]
        grouped = [unwords [fs,k,status,show n] | ((fs,k,status),n) <- M.toList groups]
        known [] = "unknown"
        known xs = intercalate ", " xs
    in [counts ++ " Worktree registration " ++ gitStatus ++ ".",
        "Observed bytes by filesystem and class (" ++ known grouped ++ ").",
        "Residual bytes " ++ (if currentCoverage then show total else "unknown") ++
        ". Sampled peak " ++ (if complete then show peak else "unknown") ++
        ". Allocation change " ++ delta ++ ". Available space change " ++ known freeChange ++ "."]
  where
    classify = ownership (registry book)
    aliases = M.fromList (zip (S.toAscList (S.fromList [f | Claim _ _ (Just f) _ <- cs])) [1::Int ..])
    label fs = maybe "unresolved" (("fs" ++) . show) (fs >>= (`M.lookup` aliases))
    observations (Snapshot _ rows _ _ _) = M.fromList [(path,r) | r@(Root path _ _) <- rows]
    sizes snapshot = let rows = observations snapshot in
      M.fromList [(path,n) | Claim path _ _ _ <- cs,
        Just r@(Root _ n _) <- [M.lookup path rows], classify r `elem` [Declared,Shared]]
    covered snapshot@(Snapshot _ rows gaps _ _) =
      not gaps && length rows == length cs && M.size (sizes snapshot) == length cs
