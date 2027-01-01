{-# LANGUAGE OverloadedStrings #-}
module Storage.Input where

import Control.Monad (unless, void)
import Data.Aeson (FromJSON(..), Object, Value, withObject, (.:))
import qualified Data.Aeson.KeyMap as K
import Data.Aeson.Types (Parser)
import qualified Data.Set as S
import Data.Text (Text)
import qualified Data.Text as T

-- Keep only the fields needed for reconciliation.
data Claim = Claim Text Text (Maybe Text) Bool
data Run = Run Text [Text] Text Bool [Claim]
newtype Register = Register [Run]
data Root = Root Text Integer [Text]
data Inventory = Inventory [(Text,Text)] [Root] Bool

check :: Bool -> Parser ()
check ok = unless ok (fail "invalid record")

unique :: Ord a => [a] -> Bool
unique xs = length xs == S.size (S.fromList xs)

nonempty :: Text -> Parser Text
nonempty t = do
  check (not (T.null (T.strip t) || T.any (== '\0') t))
  pure t

absolute :: Text -> Parser Text
absolute t = do
  check (T.isPrefixOf "/" t && all valid (drop 1 (T.splitOn "/" t)))
  nonempty t
  where valid x = x /= "" && x /= "." && x /= ".."

instance FromJSON Claim where
  parseJSON = withObject "claim" $ \o -> do
    check (K.size o == 4)
    path <- o .: "path" >>= absolute
    kind <- o .: "class"
    check (kind `elem` ["git","compiler","packages","build","scratch","database","volume","evidence"])
    fs <- o .: "filesystem" >>= traverse nonempty
    Claim path kind fs <$> o .: "shared"

instance FromJSON Run where
  parseJSON = withObject "run" $ \o -> do
    check (K.size o == 10)
    ident <- o .: "id" >>= nonempty
    void (o .: "owner" >>= nonempty)
    work <- o .: "work" :: Parser Object
    check (K.size work == 1)
    void (work .: (if K.member "issue" work then "issue" else "experiment") >>= nonempty)
    revision <- o .: "revision" :: Parser (Maybe Text)
    let hex c = c `elem` ("0123456789abcdefABCDEF" :: String)
    check (all (\v -> T.length v `elem` [40,64] && T.all hex v) revision)
    void (o .: "branch" >>= traverse nonempty :: Parser (Maybe Text))
    void (o .: "checkout" >>= traverse absolute :: Parser (Maybe Text))
    previous <- o .: "previousParts" >>= mapM nonempty
    state <- o .: "state"
    check (state `elem` ["active","suspended","failed","finished","unknown"])
    hold <- o .: "hold" :: Parser (Maybe Object)
    mapM_ (\h -> do
      check (K.size h == 3)
      mapM_ (\k -> void (h .: k >>= nonempty)) ["reason","nextOwner","recheck"]) hold
    resources <- o .: "resources"
    check (unique [path | Claim path _ _ _ <- resources])
    pure (Run ident previous state (hold /= Nothing) resources)

instance FromJSON Register where
  parseJSON = withObject "register" $ \o -> do
    version <- o .: "version" :: Parser Integer
    check (K.size o == 2 && version == 1)
    runs <- o .: "runs"
    check (unique (concat [ident:previous | Run ident previous _ _ _ <- runs]))
    pure (Register runs)

instance FromJSON Root where
  parseJSON = withObject "root" $ \o -> do
    path <- o .: "path" >>= absolute
    bytes <- o .: "bytes"
    owners <- o .: "owners" >>= mapM nonempty
    void (o .: "kind" >>= nonempty)
    check (bytes >= 0 && bytes <= 18446744073709551615 && unique owners)
    pure (Root path bytes owners)

-- Check every ancestor. Lexically adjacent paths alone miss /a, /a-b, /a/b.
disjoint :: [Text] -> Bool
disjoint paths = unique paths && all onlyRoot paths
  where
    known = S.fromList paths
    onlyRoot path = all (\(p,_) -> S.notMember p known) (T.breakOnAll "/" path)

instance FromJSON Inventory where
  parseJSON = withObject "inventory" $ \o -> do
    mode <- o .: "mode" :: Parser Text
    planned <- o .: "planned_bytes" :: Parser Integer
    removed <- o .: "removed_bytes" :: Parser Integer
    check (mode == "audit" && planned == 0 && removed == 0)
    runs <- o .: "runs" >>= mapM (withObject "observation" $ \r ->
      (,) <$> (r .: "id" >>= nonempty) <*> (r .: "phase" >>= nonempty))
    roots <- o .: "roots"
    check (unique (map fst runs) && disjoint [path | Root path _ _ <- roots])
    errors <- o .: "errors" :: Parser [Value]
    missing <- o .: "unreadable_parts" :: Parser [Value]
    pure (Inventory runs roots (not (null errors && null missing)))
