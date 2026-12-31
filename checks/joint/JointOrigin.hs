{-# LANGUAGE OverloadedStrings #-}
module JointOrigin
  ( Inputs(..), Grammar(..), Pin(..), readInputs, archives, apis, libraries, demos, hekate
  , checkArchive, verifyProject, SourceMismatch(..)
  ) where

import Control.Exception (Exception, throwIO)
import Control.Monad (forM, forM_, unless, (>=>))
import Data.Aeson
import Data.Aeson.Types (parseEither, Parser)
import qualified Data.ByteString as B
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import System.Directory (canonicalizePath)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import JointProcess (captureProcess)
import System.Process (CreateProcess(cmdspec), proc)
import Verification.Cabal.Origin
import Verification.Cabal.Plan

data Pin = Pin { version :: String, archiveHash :: SHA256, cabalHash :: SHA256 }
data Grammar = Grammar { grammarCommit :: String, grammarFiles :: M.Map FilePath String }
data Inputs = Inputs
  { indexState :: String, grammar :: Grammar, commits :: M.Map String String
  , releases :: M.Map String Pin, candidates :: M.Map String Pin }

instance FromJSON Pin where
  parseJSON = withObject "pin" $ \o ->
    Pin <$> o .: "version" <*> digest o "sha256" <*> digest o "cabal"
    where
      digest o key = o .: key >>= maybe (fail "invalid SHA-256 pin") pure . parseSHA256

instance FromJSON Grammar where
  parseJSON = withObject "grammar pins" $ \o -> Grammar <$> o .: "ollama_client" <*> o .: "files"

instance FromJSON Inputs where
  parseJSON = withObject "joint pins" $ \o -> Inputs
    <$> o .: "index_state" <*> o .: "grammar_probe" <*> o .: "commits"
    <*> o .: "releases" <*> o .: "archives"

readInputs :: FilePath -> IO Inputs
readInputs path = either fail pure =<< eitherDecodeFileStrict' path

apis, libraries, demos, hekate :: [String]
apis = ["ollama-api", "sec-edgar-api"]
libraries = apis ++ ["ollama-client", "sec-edgar-client"]
demos = ["ollama-demo", "sec-edgar-demo"]
hekate = ["hekate-shared", "hekate-client", "hekate-server"]

pinFor :: Inputs -> Bool -> String -> IO Pin
pinFor pins local name = maybe (fail ("missing pin for " ++ name)) pure $
  M.lookup name (if local then candidates pins else releases pins)

archives :: Inputs -> FilePath -> Bool -> String -> IO FilePath
archives pins root local name = do
  pin <- pinFor pins local name
  let ver = version pin
      directory = if local then root </> "packages"
                  else root </> "cabal/packages/hackage.haskell.org" </> name </> ver
  pure (directory </> name ++ "-" ++ ver ++ ".tar.gz")

runBytes :: CreateProcess -> IO B.ByteString
runBytes command = do
  (code, (bytes, errors)) <- captureProcess (30 * 1000000) command
  unless (code == ExitSuccess) $
    fail (show (cmdspec command) ++ " failed: " ++ show code ++ " " ++ show errors)
  pure bytes

checkArchive :: Inputs -> FilePath -> Bool -> String -> IO FilePath
checkArchive pins root local name = do
  pin <- pinFor pins local name
  path <- archives pins root local name
  verified <- verifyFile path (archiveHash pin)
  let member = name ++ "-" ++ version pin </> name ++ ".cabal"
  bytes <- runBytes (proc "tar" ["-xOzf", verified, member])
  require ("unexpected bundled descriptor: " ++ name) (sha256 bytes == cabalHash pin)
  pure verified

require :: String -> Bool -> IO ()
require message ok = unless ok (fail message)

-- The shared decoder checks ambiguity and graph structure first. Only the
-- caller flag, which the shared plan intentionally omits, needs a projection.
callerFlag :: Value -> Parser Bool
callerFlag = withObject "plan" $ \o -> do
  rows <- o .: "install-plan" :: Parser [Object]
  names <- mapM (.: "pkg-name") rows :: Parser [String]
  case [r | (n,r) <- zip names rows, n == "joint-caller"] of
    [r] -> do
      flags <- r .: "flags"
      flags .: "hekate"
    _ -> fail "expected exactly one joint caller"

data SourceMismatch = SourceMismatch String SHA256 SHA256 deriving Show
instance Exception SourceMismatch

verifyProject :: Inputs -> FilePath -> FilePath -> FilePath -> Maybe String -> Bool
              -> IO (FilePath, M.Map String Value)
verifyProject pins source root project replacement withHekate = do
  let planFile = project </> "dist-newstyle/cache/plan.json"
  raw <- B.readFile planFile
  plan <- either fail pure (decodePlanAt project raw)
  require "unexpected compiler" (compilerId plan == "ghc-9.10.3")
  flag <- either fail pure (eitherDecodeStrict' raw >>= parseEither callerFlag)
  require "wrong caller flag" (flag == withHekate)
  let component name kind = either fail pure (select plan name kind)
      lib name = component name "lib"
      needs (u,c) (dependency,_) = require (unitId u ++ ": missing dependency " ++ unitId dependency)
        (S.member (unitId dependency) (depends c))
      extra = if withHekate then hekate else []
      selected = libraries ++ ["aeson"] ++ extra
      store = project </> "store" </> compilerId plan ++ "-" ++ compilerAbi plan
      receipt (u,_) = do
        observed <- verifyReceipt store plan (unitId u)
        kind <- case origin u of
          Hackage{} -> pure ("repo-tar" :: String)
          LocalTar{} -> pure "local-tar"
          _ -> fail "unsupported receipt origin"
        pure $ object ["unit" .= unitId u, "source" .= kind, "sha256" .= show (receiptSource observed)]
  caller@(exe, exeComponent) <- component "joint-caller" "exe:joint-caller"
  _ <- verifyOrigin exe "0.1.0.0" (FromCheckout project)
  forM_ ["Main.hs","joint-caller.cabal"] $ \name -> do
    expected <- sha256 <$> B.readFile (source </> "caller" </> name)
    _ <- verifyFile (project </> name) expected
    pure ()
  mapM_ (lib >=> needs caller) (libraries ++ if withHekate then extra ++ ["aeson"] else [])
  lib "ollama-client" >>= \client -> lib "ollama-api" >>= needs client
  internal <- component "sec-edgar-client" "lib:client-internal"
  lib "sec-edgar-client" >>= flip needs internal
  lib "sec-edgar-api" >>= needs internal
  aeson <- lib "aeson"
  mapM_ (lib >=> flip needs aeson) (["ollama-api","ollama-client","sec-edgar-api"] ++ extra)
  entries <- forM selected $ \name -> do
    let local = Just name == replacement || name `elem` hekate
    pin <- pinFor pins local name
    path <- checkArchive pins root local name
    forM_ (filter ((== name) . packageName) (M.elems (units plan))) $ \unit -> do
      expected <- if local then
        case origin unit of
          Hackage _ actual _ -> throwIO (SourceMismatch name (archiveHash pin) actual)
          _ -> pure (FromArchive path (archiveHash pin))
        else
        case origin unit of
          Hackage uri _ _ | uri `elem` ["http://hackage.haskell.org/", "https://hackage.haskell.org/"] ->
            pure (FromHackage uri (archiveHash pin) (cabalHash pin))
          _ -> fail (name ++ ": expected secure Hackage origin")
      _ <- verifyOrigin unit (version pin) expected
      pure ()
    found <- lib name >>= receipt
    pure (name, found)
  internalReceipt <- receipt internal
  binary <- verifyBinary (project </> "dist-newstyle") exeComponent
  canonical <- canonicalizePath binary
  pure (canonical, M.fromList (("client-internal", internalReceipt) : entries))
