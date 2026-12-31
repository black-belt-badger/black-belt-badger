{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Exception (catch, throwIO)
import Control.Monad (forM, forM_, unless, when)
import Data.Aeson (Value, encode)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import qualified Data.ByteString.Lazy as L
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, stripPrefix)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import JointOrigin
import JointProcess
import JointWire (checkWire)
import System.Directory
import System.Environment (getArgs, setEnv, unsetEnv)
import System.Exit (ExitCode(..), die)
import System.FilePath (takeFileName, takeDirectory, (</>))
import System.IO (hFlush, stdout)
import System.Process
import Verification.Cabal.Plan (parseSHA256, sha256)
import Verification.Cabal.Origin (verifyFile)

type Units = M.Map String Value

announce :: String -> IO ()
announce message = putStrLn message >> hFlush stdout

require :: String -> Bool -> IO ()
require message ok = unless ok (fail message)

command :: FilePath -> FilePath -> [String] -> IO ()
command directory tool args = do
  code <- streamProcess buildDeadline (proc tool args) {cwd = Just directory}
  require (tool ++ " failed: " ++ show code) (code == ExitSuccess)

cabal :: FilePath -> [String] -> Maybe FilePath -> IO ()
cabal project args logName = do
  announce (unwords (takeFileName project : "cabal" : args))
  let spec = (proc "cabal" args) {cwd = Just project}
  result <- case logName of
    Nothing -> streamProcess buildDeadline spec
    Just name -> loggedProcess buildDeadline (project </> name) spec
  unless (result == ExitSuccess) $
    commandFailure ("cabal" : args) result ((project </>) <$> logName)

configure :: Inputs -> FilePath -> [FilePath] -> String -> Bool -> IO ()
configure pins project packages aeson withHekate =
  writeFile (project </> "cabal.project") $ unlines $
    ["packages: " ++ unwords packages, "index-state: " ++ indexState pins,
     "constraints: aeson == " ++ aeson ++ ", QuickCheck == 2.15.0.1, optparse-applicative == 0.18.1.0",
     "package *", "  optimization: False",
     "package aeson", "  optimization: True",
     "package ollama-api", "  optimization: True"] ++
    ["package joint-caller\n  flags: +hekate" | withHekate]

caller :: Inputs -> FilePath -> FilePath -> String -> [String] -> Bool -> String -> IO FilePath
caller pins source root label local withHekate aeson = do
  let project = root </> label
  createDirectory project
  forM_ ["Main.hs","joint-caller.cabal"] $ \name ->
    copyFile (source </> "caller" </> name) (project </> name)
  paths <- mapM (fmap (("../packages/" ++) . takeFileName) . archives pins root True) local
  configure pins project ("." : paths) aeson withHekate
  pure project

suites :: Inputs -> FilePath -> String -> Maybe String -> IO FilePath
suites pins root label replacement = do
  let project = root </> label
  createDirectory project
  forM_ (libraries ++ demos) $ \name -> do
    tarball <- checkArchive pins root (Just name == replacement) name
    command project "tar" ["--no-same-owner","--no-same-permissions","-xzf",tarball]
  configure pins project ["*/*.cabal"] "2.2.5.1" False
  pure project

download :: FilePath -> String -> FilePath -> IO ()
download directory url output =
  command directory "curl" ["-fsSL", "--retry", "3", "--max-time", "180", url, "-o", output]

grammarProbe :: Inputs -> FilePath -> IO ()
grammarProbe pins root = do
  let pin = grammar pins
      tools = root </> "probe"
  forM_ (M.toList (grammarFiles pin)) $ \(name,digest) -> do
    let path = tools </> name
        url = "https://raw.githubusercontent.com/black-belt-badger/ollama-client/"
              ++ grammarCommit pin ++ "/tools/" ++ name
    createDirectoryIfMissing True (takeDirectory path)
    download root url path
    expected <- maybe (fail "invalid grammar input pin") pure (parseSHA256 digest)
    _ <- verifyFile path expected
    pure ()
  command root "env" ["ZEROSHOT_TOOLS=" ++ root </> "grammar", "bash", tools </> "build-grammar-probe"]

prepare :: Inputs -> FilePath -> FilePath -> IO ()
prepare pins source root = do
  createDirectory root
  cabal root ["user-config","init"] Nothing
  let config = root </> "cabal/config"
  bytes <- B.readFile config
  let secure line = case stripPrefix "  url: http://hackage.haskell.org/" line of
        Just suffix -> "  url: https://hackage.haskell.org/" ++ suffix
        Nothing -> line
  writeFile config (unlines (map secure (lines (C.unpack bytes))))
  cabal root ["update"] Nothing
  grammarProbe pins root
  createDirectory (root </> "packages")
  forM_ (M.toList (commits pins)) $ \(name,commit) -> do
    let export = root </> name ++ ".tar.gz"
        url = "https://codeload.github.com/black-belt-badger/" ++ name ++ "/tar.gz/" ++ commit
    download root url export
    command root "tar" ["--no-same-owner","--no-same-permissions","-xzf",export]
    cabal (root </> name ++ "-" ++ commit) ["sdist", "all", "-o", root </> "packages"] Nothing
  fetch <- caller pins source root "fetch" [] False "2.2.5.1"
  cabal fetch ["build","--only-download"] (Just "download.log")
  let releaseId name = maybe (fail ("missing release " ++ name)) (pure . ((name ++ "-") ++) . version)
                       (M.lookup name (releases pins))
  demoIds <- mapM releaseId demos
  cabal root ("get" : demoIds) Nothing
  testFetch <- suites pins root "fetch-tests" Nothing
  cabal testFetch ["build","all","--enable-tests","--only-download"] (Just "download.log")
  hekateFetch <- caller pins source root "fetch-hekate" hekate True "2.2.5.1"
  cabal hekateFetch ["build","--only-download"] (Just "download.log")
  forM_ [(False, releases pins),(True, candidates pins)] $ \(local, group) ->
    forM_ (M.toList group) $ \(name,pin) -> do
      path <- checkArchive pins root local name
      announce $ unwords [if local then "archives" else "releases", takeFileName path, show (archiveHash pin)]

external :: Inputs -> FilePath -> FilePath -> String -> Maybe String -> Bool -> IO Units
external pins source root label replacement withHekate = do
  let local = if withHekate then hekate else maybe [] pure replacement
  project <- caller pins source root label local withHekate "2.2.5.1"
  let store = project </> "store"
  command project "cp" ["-a", "--reflink=auto", root </> "cabal/store", store]
  cabal project ["--store-dir=" ++ store,"build","-j4","exe:joint-caller"] (Just "build.log")
  (binary, receipt) <- verifyProject pins source root project replacement withHekate
  checkWire binary
  announce (label ++ " verified " ++ show (M.size receipt) ++ " installed units")
  pure receipt

conflict :: Inputs -> FilePath -> FilePath -> IO ()
conflict pins source root = do
  project <- caller pins source root "hekate-conflict" hekate True "2.3.3.0"
  let logFile = project </> "solver.log"
  code <- loggedProcess buildDeadline logFile (proc "cabal" ["build","--dry-run"]) {cwd = Just project}
  solverDiagnostic code logFile >>= announce . ("hekate-conflict " ++)

replay :: Inputs -> FilePath -> FilePath -> IO ()
replay pins source root = do
  (code, (output, errors)) <- captureProcess (5 * 1000000) (proc "ip" ["-o","link","show"])
  require ("ip link show failed: " ++ show code ++ " " ++ C.unpack errors) (code == ExitSuccess)
  let links = lines (C.unpack output)
  require "use a network namespace with only loopback (see README)" $
    case links of
      [link] -> case words link of
        _ : "lo:" : _ -> True
        _ -> False
      _ -> False
  let store = root </> "cabal/store"
  storeExists <- doesDirectoryExist store
  when storeExists $ do
    compilerDirs <- listDirectory store
    forM_ compilerDirs $ \compilerDir -> do
      let registrations = store </> compilerDir </> "package.db"
      hasDB <- doesDirectoryExist registrations
      when hasDB $ do
        files <- listDirectory registrations
        require "use a new Cabal store" (not (any (".conf" `isSuffixOf`) files))
  warm <- suites pins root "dependencies" Nothing
  cabal warm ["build","all","--enable-tests","--only-dependencies","-j4"] (Just "build.log")
  compilerStores <- listDirectory store
  forM_ compilerStores $ \compilerStore -> do
    let directory = store </> compilerStore
    isDir <- doesDirectoryExist directory
    when isDir $ do
      names <- listDirectory directory
      require "a fixture package was seeded into the store" $
        all (\n -> not (any (\pkg -> (pkg ++ "-") `isPrefixOf` n) (libraries ++ demos ++ hekate))) names

  release <- external pins source root "release" Nothing False
  substitutions <- forM apis $ \api -> do
    receipts <- external pins source root api (Just api) False
    let changed = M.keysSet (M.filterWithKey (\name receipt -> M.lookup name release /= Just receipt) receipts)
        expected = S.fromList ([api, if api == "ollama-api" then "ollama-client" else "sec-edgar-client"]
                              ++ ["client-internal" | api == "sec-edgar-api"])
    require ("unexpected rebuilt units: " ++ show changed) (changed == expected)
    pure (api, receipts)
  control <- external pins source root "control" Nothing False
  require "control did not use the release units" (control == release)
  restored <- forM substitutions $ \(api, prior) -> do
    let project = root </> "control"
    -- Only the source-kind mismatch for the intended API is the expected
    -- negative. Other I/O errors or verifier failures remain errors.
    refused <- catch
      (verifyProject pins source root project (Just api) False >> pure False)
      (\err@(SourceMismatch name expected actual) -> if name == api
        then announce ("REJECTED passing control " ++ name ++ ": expected local-tar "
                       ++ show expected ++ ", got repo-tar " ++ show actual) >> pure True
        else throwIO err)
    require ("accepted stale " ++ api) refused
    let label = api ++ "-restored"
    receipts <- external pins source root label (Just api) False
    require (api ++ " restoration changed the plan") (receipts == prior)
    pure (label, receipts)
  mixed <- external pins source root "hekate" Nothing True
  conflict pins source root
  L.writeFile (root </> "units.json") (encode (M.fromList ([("release", release),("control",control),("hekate",mixed)] ++ substitutions ++ restored)) <> "\n")
  checkSuites pins source root

checkSuites :: Inputs -> FilePath -> FilePath -> IO ()
checkSuites pins source root = do
  let probe = root </> "grammar/bin/ollama-client-grammar-b12734"
  digest <- sha256 <$> B.readFile probe
  announce ("grammar probe SHA-256 " ++ show digest)
  setEnv "OLLAMA_SCHEMA_TO_GRAMMAR" probe
  setEnv "OLLAMA_GBNF_ACCEPTS" probe
  forM_ (Nothing : map Just apis) $ \api -> do
    project <- suites pins root ("tests-" ++ maybe "release" id api) api
    cabal project ["build","all","--enable-tests","-j4"] (Just "build.log")
    cabal project ["test","all","--enable-tests","--test-show-details=direct","-j1"] (Just "test.log")
    output <- lines <$> readFile (project </> "test.log")
    mapM_ putStrLn (filter (\line -> "examples," `isInfixOf` line ||
                            any (`isPrefixOf` line) ["Building test suite ","Test suite "]) output)
    let passed = length (filter (\line -> "Test suite " `isPrefixOf` line && ": PASS" `isSuffixOf` line) output)
    require (takeFileName project ++ ": expected seven passing suites with no pending tests") $
      passed == 7 && not (any ("# PENDING:" `isInfixOf`) output)
  callerDigest <- sha256 <$> B.readFile (source </> "caller/Main.hs")
  announce ("PASS " ++ indexState pins ++ " caller SHA-256 " ++ show callerDigest)

main :: IO ()
main = do
  installCancellation
  args <- getArgs
  case args of
    [phase, path] | phase `elem` ["prepare","replay"] -> do
      source <- canonicalizePath "checks/joint"
      root <- canonicalizePath path
      pins <- readInputs (source </> "inputs.json")
      setEnv "CABAL_DIR" (root </> "cabal")
      mapM_ unsetEnv ["CABAL_CONFIG","GHC_PACKAGE_PATH","GHC_ENVIRONMENT"]
      if phase == "prepare" then prepare pins source root else replay pins source root
    _ -> die "usage: joint-verifier prepare|replay WORKDIR (from repository root)"
