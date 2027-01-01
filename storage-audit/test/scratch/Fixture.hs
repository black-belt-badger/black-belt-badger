{-# LANGUAGE OverloadedStrings #-}
module Fixture (withFixture, retained, outputs, registration, permit, asBytes, objectValue) where

import Boundary
import Control.Monad (forM_, void)
import Data.Aeson
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import qualified Data.Text as T
import Evidence.JSON (decodeEvidence)
import System.Directory (createDirectoryIfMissing)
import System.FilePath ((</>), takeDirectory)
import System.IO.Temp (withTempDirectory)
import System.Posix.Files (setFileMode)
import System.Posix.Types (Fd)
import System.Posix.User (getEffectiveUserID, getRealUserID)

asBytes :: ToJSON a => a -> B.ByteString
asBytes = L.toStrict . encode

objectValue :: Value -> Object
objectValue (Object o) = o
objectValue _ = error "fixture object required"

-- A small flat manifest. No traversal or discovery of deletion candidates.
outputs :: [FilePath]
outputs = ["first.o","second.o"]

retained :: [FilePath]
retained =
  [ "review/joint/units.json", "review/joint/caller/cabal.project"
  , "review/joint/caller/dist-newstyle/cache/plan.json", "review/joint/caller/build.log"
  , "review/joint/hekate-conflict/solver.log", "review/counter/isolated/quint-linux-amd64"
  , "review/counter/shared/quint-linux-amd64", "checkout/.git/HEAD", "shared/store"
  , "database/state.db", "database/state.db-wal", "database/state.db-shm" ] ++
  ["review/joint/tests-" ++ show n ++ "/test.log" | n <- [1..3::Int]]

load :: FilePath -> IO Value
load file = B.readFile ("example/" ++ file ++ ".json") >>= either fail pure . decodeEvidence

-- Bind the #157 example to real, newly allocated fixture roots. Only these
-- synthetic observations are used. No path in an input drives an unlink.
permit :: FilePath -> Integer -> String -> String -> IO Value
permit dir size seal hashes = do
  let subst (Object o) = Object (fmap subst o)
      subst (Array a) = Array (fmap subst a)
      subst (String s) | Just p <- T.stripPrefix "/sample/" s = String (T.pack dir <> "/" <> p)
                       | s == "capture-7" = String (T.pack seal)
                       | s == T.replicate 64 "5" = String (T.pack hashes)
      subst (Number 8192) = toJSON size
      subst v = v
  request <- subst <$> load "preview"
  Just (Object reg) <- pure (K.lookup "register" (objectValue request))
  Just (Success [run]) <- pure (fromJSON <$> K.lookup "runs" reg)
  Just (Success (claim:_)) <- pure (fromJSON <$> K.lookup "resources" run)
  ensure (K.lookup "path" claim == Just (toJSON (dir </> "output")) &&
          K.lookup "class" claim == Just "build" && K.lookup "shared" claim == Just (Bool False))
         "fixture resource mismatch"
  pure request

-- #156 preserves a named handoff hold even on success. Only the exact
-- synthetic review decision below can resolve that hold for this fixture.
registration :: Value -> IO B.ByteString
registration request = do
  start <- objectValue <$> load "launch"
  resume <- load "resume"
  handoff <- load "handoff"
  Just (Object reg) <- pure (K.lookup "register" (objectValue request))
  Just (Success [run]) <- pure (fromJSON <$> K.lookup "runs" reg)
  let initial = K.union (K.fromList [("id","job"),("previousParts",toJSON ([]::[String])),
                 ("state","active"),("hold",object ["reason" .= String "start",
                   "nextOwner" .= String "reviewer","recheck" .= String "handoff"])]) run
      line e = asBytes (object ["at" .= String "fixture", "event" .= e])
  pure (B.unlines (map line [Object (K.insert "run" (Object initial) start),resume,handoff]))

withFixture :: (FilePath -> Fd -> Value -> IO a) -> IO a
withFixture action = do
  uid <- getEffectiveUserID
  real <- getRealUserID
  ensure (uid == real && uid /= 0) "requires unprivileged test owner"
  delivery <- load "delivery"
  -- The test runner alone owns teardown of this new disposable sandbox.
  withTempDirectory "/tmp" "bbb-confined-" $ \dir -> withDomain dir $ \root -> do
    let write name bytes = do
          let path = dir </> name
          createDirectoryIfMissing True (takeDirectory path)
          B.writeFile path bytes
          setFileMode path 0o600
        private name = do
          let path = dir </> name
          createDirectoryIfMissing True path
          setFileMode path 0o700
    mapM_ private ["control","output"]
    forM_ outputs $ \p -> write ("output" </> p) (B.replicate 32768 'x')
    forM_ retained $ \p -> do
      let dirs = takeWhile (/= ".") (iterate takeDirectory (takeDirectory p))
      mapM_ private (reverse dirs)
      write p $ case p of
        "review/counter/isolated/quint-linux-amd64" -> "damaged\n"
        "review/counter/shared/quint-linux-amd64" -> "intact\n"
        _ -> B.pack ("retained " ++ p ++ "\n")
    forM_ ["lease","receipt"] $ \p -> write ("control" </> p) ""
    void (available root)
    action dir root delivery
