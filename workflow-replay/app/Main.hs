module Main (main) where

import Examples (plain, tooling)
import Replay (readReceipt, render, verdict)
import System.Environment (getArgs)
import System.Exit (die)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [] -> plain >>= putStr
    ["--tools-56"] -> tooling >>= putStr
    ["--verdict", plan, observation] -> do
      outcome <- verdict <$> readReceipt plan <*> readReceipt observation
      putStrLn (render outcome)
    _ -> die "usage: workflow-replay [--tools-56 | --verdict PLAN.json OBSERVATION.json]"
