{-# LANGUAGE OverloadedStrings #-}
-- A local provider for the CLI tests. No compiler, TLC, or network is used.
module Verification.Quint where

import Control.Exception (bracket)
import Data.Aeson (encode, object, (.=))
import qualified Data.ByteString.Char8 as BS
import qualified Data.ByteString.Lazy as BL
import System.Directory (removeFile)
import System.Environment (getEnv)
import System.Exit (ExitCode(..))
import System.IO (hClose, openTempFile)

data Model = Model { modelWorkspace, compilerEndpoint :: String }
data Result = Result { exitCode :: ExitCode, diagnostics :: BS.ByteString
                     , coverage :: Maybe Coverage, traceJSON :: Maybe BS.ByteString }
data Check = Check String String [String] [String]
data Coverage = Coverage Int Int Int deriving Eq

withCompiledModel :: FilePath -> (Model -> IO a) -> IO a
withCompiledModel _ use =
  bracket (openTempFile "." "counter") (\(path, handle) -> hClose handle >> removeFile path)
    (\(path, _) -> use (Model path path))

runCheck :: Model -> Check -> IO Result
runCheck _ (Check _ _ invariants _) = do
  mode <- getEnv "COUNTER_TEST"
  let states = [(n + 1, object ["count" .= n]) | n <- [0..2 :: Int]]
      action = object ["name" .= (":=" :: String), "location" .= object ["module" .= ("Counter" :: String)]]
      edges = zipWith (\from to -> (from, action, to)) states (drop 1 states)
      trace = BL.toStrict $ encode $ object
        ["vars" .= ["count" :: String], "counterexample" .= object ["state" .= states, "action" .= edges]]
      unknown = "Error: The invariant noSuchInvariant specified in the configuration file\nis not defined in the specification."
      extra = "Error: unrelated TLC failure"
  case invariants of
    ["bounded"] -> pure (Result ExitSuccess "Model checking completed. No error has been found." (Just (Coverage 4 3 0)) Nothing)
    ["belowTwo"] -> pure (Result (ExitFailure 12)
      "Error: Invariant belowTwo is violated.\nError: The behavior up to this point is:" Nothing (Just trace))
    ["noSuchInvariant"] -> pure (Result
      (ExitFailure (if mode == "status" then 17 else 151))
      (case mode of
        "before" -> extra <> "\n" <> unknown
        "after" -> unknown <> "\n" <> extra
        "name" -> "Error: The invariant otherInvariant specified in the configuration file\nis not defined in the specification."
        _ -> unknown)
      Nothing (if mode == "trace" then Just trace else Nothing))
    _ -> fail "unexpected synthetic check"
