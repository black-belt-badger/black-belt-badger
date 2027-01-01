{-# LANGUAGE OverloadedStrings #-}
module Storage.Capacity where

import Control.Monad (unless)
import Data.Aeson (FromJSON(..), ToJSON(..), object, withObject, (.:), (.=))
import qualified Data.Aeson.KeyMap as K
import qualified Data.Map.Strict as M
import Data.Text (Text)
import qualified Data.Text as T
import Storage.Input (absolute, check, disjoint, nonempty, unique)

data Amount = Amount { bytes :: Integer, inodes :: Integer } deriving (Eq, Show)
type Budget = M.Map Text Amount
type Claims = M.Map Text Budget

instance FromJSON Amount where
  parseJSON = withObject "amount" $ \o -> do
    a <- Amount <$> o .: "bytes" <*> o .: "inodes"
    check (K.size o == 2 && all (\n -> n >= 0 && n < 2^(64 :: Int)) [bytes a, inodes a])
    pure a

instance ToJSON Amount where
  toJSON (Amount b i) = object ["bytes" .= b, "inodes" .= i]

plus :: Amount -> Amount -> Amount
plus (Amount b i) (Amount c j) = Amount (b+c) (i+j)

fits :: Amount -> Amount -> Bool
fits (Amount b i) (Amount c j) = b <= c && i <= j

data Volume = Volume { anchor :: Text, uuid :: Maybe Text, margin :: Amount } deriving Show
data Root = Root { path :: Text, volume :: Text } deriving Show
data Profile = Profile
  { kind :: Text, slots :: Int, volumes :: M.Map Text Volume, roots :: M.Map Text Root }
  deriving Show

-- Persistent keys survive device renumbering. tmpfs has no UUID.
pool :: Volume -> Text
pool v = maybe ("tmpfs:" <> anchor v) ("uuid:" <>) (uuid v)

instance FromJSON Volume where
  parseJSON = withObject "volume" $ \o -> do
    check (K.size o == 3)
    p <- o .: "mount"
    unless (p == "/") (absolute p >> pure ())
    Volume p <$> (o .: "uuid" >>= traverse nonempty) <*> o .: "reserve"

instance FromJSON Root where
  parseJSON = withObject "root" $ \o -> do
    check (K.size o == 2)
    Root <$> (o .: "path" >>= absolute) <*> (o .: "volume" >>= nonempty)

instance FromJSON Profile where
  parseJSON = withObject "profile" $ \o -> do
    version <- o .: "version"
    p <- Profile <$> o .: "profile" <*> o .: "slots" <*> o .: "volumes" <*> o .: "roots"
    let vs = volumes p
        rs = roots p
        external = kind p == "external-volume"
        on name dest = fmap volume (M.lookup name rs) == Just dest
        disks = M.keys (M.filter ((/= Nothing) . uuid) vs)
    check (K.size o == 5 && version == (1 :: Int) && slots p > 0)
    check (external || kind p == "internal-only")
    check (disks == if external then ["external","internal"] else ["internal"])
    check (unique (map pool (M.elems vs)) && unique (map anchor (M.elems vs)))
    check (all (not . T.null . T.strip) (M.keys vs ++ M.keys rs))
    check (all ((`M.member` vs) . volume) (M.elems rs))
    check (on "repos" "internal" && on "evidence" "internal" && M.member "worktrees" rs)
    check (on "scratch" (if external then "external" else "internal"))
    check (disjoint [path r | (name,r) <- M.toList rs, name `elem` ["repos","evidence","scratch"]])
    pure p

data Mount = Mount
  { target :: Text, fsType :: Text, fsUUID :: Maybe Text, device :: Text
  , mountId :: Integer, fsRoot :: Text, writable :: Bool } deriving (Eq, Show)

data Sample = Sample Mount (Maybe Amount) deriving (Eq, Show)
data Space = Space { available :: Amount, reserve :: Amount } deriving (Eq, Show)
type Spaces = M.Map Text Space

require :: Bool -> String -> Either String ()
require ok why = unless ok (Left why)

-- Every mounted alias must reach its declared filesystem. Never sum free
-- space from multiple roots. Admission uses a single sample per anchor.
validate :: Profile -> M.Map Text Sample -> M.Map Text Mount -> Either String Spaces
validate p disks locations = do
  let devices = [device m | Sample m _ <- M.elems disks]
  require (unique devices) "duplicate filesystem"
  measured <- M.traverseWithKey verify (volumes p)
  mapM_ checkRoot (M.toList (roots p))
  pure (M.fromList (M.elems measured))
  where
    sample key = maybe (Left "missing volume") Right (M.lookup key disks)
    verify key v = do
      Sample m free <- sample key
      require (target m == anchor v && fsRoot m == "/" && writable m &&
               fsUUID m == uuid v && (fsType m == "tmpfs") == (uuid v == Nothing))
              "wrong or read-only volume"
      a <- maybe (Left "unknown capacity") Right free
      pure (pool v, Space a (margin v))
    checkRoot (name, r) = do
      Sample m _ <- sample (volume r)
      alias <- maybe (Left "missing root") Right (M.lookup name locations)
      require (writable alias && device alias == device m && fsUUID alias == fsUUID m &&
               fsType alias == fsType m) "root on wrong or read-only volume"

data Request = Request Text Budget deriving (Eq, Show)

instance FromJSON Request where
  parseJSON = withObject "request" $ \o -> do
    check (K.size o == 2)
    Request <$> (o .: "run" >>= nonempty) <*> o .: "growth"

-- Multiple logical destinations can consume the same physical capacity.
resolve :: Profile -> Request -> Either String (Text, Budget)
resolve p (Request run growth) = do
  pairs <- mapM locate (M.toList growth)
  pure (run, M.fromListWith plus pairs)
  where
    locate (name, cost) = do
      v <- maybe (Left "unknown destination") Right
             (M.lookup name (roots p) >>= (\r -> M.lookup (volume r) (volumes p)))
      pure (pool v, cost)

admit :: Int -> Spaces -> Claims -> (Text, Budget) -> Either String ()
admit limit spaces history (run, wanted) = do
  let active = M.filter (not . M.null) history
      held = M.unionsWith plus (M.elems active)
  require (M.notMember run history) "run already recorded"
  require (not (M.null wanted) && all (/= Amount 0 0) wanted) "missing estimate"
  require (M.size active < limit) "concurrency limit"
  require (all (`M.member` spaces) (M.keys held)) "unresolved reservation"
  mapM_ (enough held) (M.toList wanted)
  where
    enough held (key, cost) = do
      Space free floorSpace <- maybe (Left "unknown capacity") Right (M.lookup key spaces)
      let total = floorSpace `plus` M.findWithDefault (Amount 0 0) key held `plus` cost
      require (bytes free > 0 && bytes total <= bytes free) "low bytes"
      require (inodes free > 0 && inodes total <= inodes free) "low inodes"
