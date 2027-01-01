{-# LANGUAGE OverloadedStrings #-}
module Storage.Host (observe, inspect, discover, parseFree) where

import Control.Monad (forM_, unless)
import Data.Aeson (FromJSON(..), Value, encode, object, withObject, (.:), (.=))
import qualified Data.ByteString.Lazy.Char8 as L
import qualified Data.Map.Strict as M
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import Evidence.JSON (decodeEvidence)
import Storage.Capacity
import Storage.Input (disjoint)
import System.Directory (canonicalizePath, doesDirectoryExist, doesFileExist)
import System.Exit (ExitCode(..))
import System.FilePath (isAbsolute, takeDirectory)
import System.Process (readProcessWithExitCode)
import Text.Read (readMaybe)

-- System probes only. Never run a command from a profile or a request.
command :: FilePath -> [String] -> IO Text
command exe args = do
  (status, out, err) <- readProcessWithExitCode exe args ""
  unless (status == ExitSuccess && null err) (fail "probe failed")
  pure (T.stripEnd (T.pack out))

newtype MountInfo = MountInfo Mount

instance FromJSON MountInfo where
  parseJSON = withObject "findmnt" $ \o -> do
    [m] <- o .: "filesystems"
    opts <- m .: "vfs-options"
    MountInfo <$> (Mount <$> m .: "target" <*> m .: "fstype" <*> m .: "uuid"
      <*> m .: "maj:min" <*> m .: "id" <*> m .: "fsroot"
      <*> pure ("rw" `elem` T.splitOn "," opts))

mountAt :: FilePath -> IO Mount
mountAt dir = do
  out <- command "/usr/bin/findmnt"
    ["--json","--output","TARGET,FSTYPE,UUID,MAJ:MIN,ID,FSROOT,VFS-OPTIONS","--target",dir]
  MountInfo m <- either (const (fail "unknown mount")) pure (decodeEvidence (encodeUtf8 out))
  pure m

parseFree :: Text -> Maybe Amount
parseFree out = do
  [unit,blocks,total,free] <- mapM (readMaybe . T.unpack) (T.words out)
  if unit > 0 && blocks >= 0 && total > 0 && free >= 0 && free <= total
    then Just (Amount (unit * blocks) free)
    else Nothing

sample :: FilePath -> IO Sample
sample dir = do
  m <- mountAt dir
  free <- parseFree <$> command "/usr/bin/stat" ["-f","-c","%S %a %c %d","--",dir]
  after <- mountAt dir
  unless (m == after) (fail "mount changed during sample")
  pure (Sample m free)

directory :: Text -> IO FilePath
directory input = do
  let dir = T.unpack input
  exists <- doesDirectoryExist dir
  unless exists (fail "missing destination")
  canonicalizePath dir

type Snapshot = (M.Map Text Sample, M.Map Text Mount)

snapshot :: Profile -> IO Snapshot
snapshot p = do
  dirs <- traverse (directory . path) (roots p)
  unless (disjoint [T.pack d | (name,d) <- M.toList dirs, name `elem` ["repos","evidence","scratch"]])
         (fail "overlapping destinations")
  locations <- traverse mountAt dirs
  disks <- traverse ((>>= sample) . directory . anchor) (volumes p)
  pure (disks, locations)

observe :: Profile -> IO (Either String Spaces)
observe p = uncurry (validate p) <$> snapshot p

mountJSON :: Mount -> Value
mountJSON m = object ["device" .= device m, "mount" .= target m, "type" .= fsType m,
  "id" .= mountId m, "uuid" .= fsUUID m, "root" .= fsRoot m, "writable" .= writable m]

-- This report is private, including aliases and the space visible to this user.
inspect :: Profile -> IO (Either String ())
inspect p = do
  (disks, locations) <- snapshot p
  let describe (Sample m free) = object ["mount" .= mountJSON m, "available" .= free]
  L.putStrLn (encode (object ["profile" .= kind p, "volumes" .= fmap describe disks,
                             "roots" .= fmap mountJSON locations]))
  pure (() <$ validate p disks locations)

newtype Cabal = Cabal [(Text,Text)]

instance FromJSON Cabal where
  parseJSON = withObject "cabal path" $ \o -> do
    compiler <- o .: "compiler"
    executable <- compiler .: "path"
    store <- o .: "store-dir"
    packages <- o .: "remote-repo-cache"
    pure (Cabal [("cabal-compiler",executable),("cabal-store",store),("cabal-packages",packages)])

-- Deliberately separate from admission. Run only with trusted tools and
-- project configuration. Missing build destinations are never created.
discover :: IO ()
discover = do
  let fields = ["stack-root","programs","compiler-exe","snapshot-install-root","local-install-root"]
  out <- command "stack" (["--system-ghc","--no-install-ghc","--lock-file","error-on-write","path"]
                          ++ map (("--" ++) . T.unpack) fields)
  let pairs = [(k,T.drop 2 v) | line <- T.lines out, let (k,v) = T.breakOn ": " line]
  unless (map fst pairs == fields) (fail "unknown Stack paths")
  raw <- command "cabal" ["path","--output-format=json"]
  Cabal cabal <- either (const (fail "unknown Cabal paths")) pure (decodeEvidence (encodeUtf8 raw))
  forM_ (pairs ++ cabal) $ \(name, original) -> do
    unless (isAbsolute (T.unpack original)) (fail "missing absolute tool path")
    pathName <- canonicalizePath (T.unpack original)
    file <- doesFileExist pathName
    let dir = if file then takeDirectory pathName else pathName
    exists <- doesDirectoryExist dir
    m <- if exists then Just . mountJSON <$> mountAt dir else pure Nothing
    L.putStrLn (encode (object ["role" .= name, "configured" .= original,
                                 "resolved" .= pathName, "mount" .= m]))
