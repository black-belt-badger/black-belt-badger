module Main (main) where

import Examples (plain, tooling)
import Replay (readReceipt, render, verdict)
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (hFlush, stdout)
import System.IO.Error (catchIOError)

main :: IO ()
main = do
  args <- getArgs
  output <- case args of
    [] -> plain
    ["--tools-56"] -> tooling
    ["--verdict", plan, observation] -> do
      outcome <- verdict <$> readReceipt plan <*> readReceipt observation
      pure (render outcome ++ "\n")
    _ -> die "usage: workflow-replay [--tools-56 | --verdict PLAN.json OBSERVATION.json]"
  (putStr output >> hFlush stdout) `catchIOError` \err ->
    die ("workflow-replay: stdout: " ++ show err)
