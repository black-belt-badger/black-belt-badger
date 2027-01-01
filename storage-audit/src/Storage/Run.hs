{-# LANGUAGE OverloadedStrings #-}
module Storage.Run
  ( Book, Series(..), Snapshot(..), register, recover, launch, record, sample
  , readBook, replay, signal, registry, current, handed
  ) where

import Control.Monad (foldM, void, when)
import Data.Aeson (FromJSON(..), Object, Value(..), encode, object, toJSON, (.:), (.=))
import qualified Data.Aeson.KeyMap as K
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import qualified Data.Map.Strict as M
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8')
import Data.Time (getCurrentTime)
import Evidence.JSON (decodeEvidence)
import qualified Storage.Capacity as C
import Storage.Input
import Storage.Journal (Journal(Runs), withJournal)
import Storage.Ledger (reserveAfter)

-- A logical controller ID remains the journal key. The v1 audit sees the
-- current part as id and all its predecessors in oldest-first order.
type Book = M.Map Text Series
data Series = Series
  { agent :: Text, host :: Text, declaration :: Object, native :: Run
  , issue :: Maybe Text, closeout :: Maybe Object, remote :: Text, samples :: [Snapshot] }
data Snapshot = Snapshot Text [Root] Bool (Maybe Text) (M.Map Text Integer)

current :: Series -> Text
current s = case native s of Run ident _ _ _ _ -> ident

handed :: Series -> Bool
handed s = closeout s /= Nothing

localId :: Text -> Parser Text
localId t = do
  check (T.length t <= 128 && T.all (\c -> c `elem` allowed) t)
  nonempty t
  where allowed = ['a'..'z'] ++ ['A'..'Z'] ++ ['0'..'9'] ++ "-_."

register :: Book -> Value
register book = object ["version" .= (1 :: Int), "runs" .= map declaration (M.elems book)]

-- A controller phase, a stop signal or even a delivery ref cannot stand in
-- for an explicit handoff. This view is private and safe to regenerate.
recover :: Book -> Value
recover book = toJSON
  [object ["run" .= ident, "part" .= current s, "hold" .= K.lookup "hold" (declaration s)]
  | (ident,s) <- M.toList book, not (handed s)]

registry :: Book -> [Run]
registry = map native . M.elems

checked :: FromJSON a => B.ByteString -> Either String a
checked = either (const (Left "invalid input")) Right . decodeEvidence

parse :: (a -> Parser b) -> a -> Either String b
parse f = either (const (Left "invalid event or lineage")) Right . parseEither f

signal :: B.ByteString -> Either String Value
signal raw = do
  C.require (B.length raw <= 4096) "event too large"
  o <- checked raw
  parse (\v -> do
    check (K.size v == 3)
    run <- v .: "run" >>= localId
    part <- v .: "part" >>= localId
    notice <- v .: "signal" :: Parser Text
    check (notice `elem` ["started","suspended","stopped","failed"])
    pure (object ["run" .= run, "part" .= part, "signal" .= notice])) o

step :: Book -> Object -> Parser Book
step book e = do
  op <- e .: "type" :: Parser Text
  (ident,s) <- case op of
    "start" -> do
      check (K.size e == 6)
      source <- e .: "agent"
      check (source `elem` ["codex","zeroshot","manual","copilot","antigravity","intellij"])
      machine <- e .: "host" >>= nonempty
      check (all ((== machine) . host) book)
      void (e .: "repo" >>= nonempty)
      run <- e .: "run"
      r@(Run i prev state held claims) <- parseJSON (Object run)
      void (localId i)
      check (null prev && state == "active" && held && not (null claims) && M.notMember i book)
      work <- run .: "work"
      target <- if K.member "issue" work then Just <$> work .: "issue" else pure Nothing
      costs <- e .: "growth" :: Parser C.Budget
      check (not (M.null costs))
      pure (i, Series source machine run r target Nothing "unknown" [])
    _ -> do
      i <- e .: "run" >>= localId
      part <- e .: "part" >>= localId
      old <- maybe (fail "unknown run") pure (M.lookup i book)
      let run = declaration old
          Run prev ancestors phase _ _ = native old
          update changes = do
            let obj = K.union (K.fromList changes) run
            r@(Run _ _ _ held _) <- parseJSON (Object obj)
            check held
            pure old { declaration = obj, native = r }
      next <- case op of
        "resume" -> do
          check (K.size e == 5 && agent old == "zeroshot" && phase /= "finished")
          parent <- e .: "resumedFrom"
          check (parent == prev)
          before <- run .: "resources" :: Parser [Value]
          more <- e .: "resources"
          changed <- update [("id",String part),("previousParts",toJSON (ancestors ++ [prev])),
                             ("state",String "active"),("resources",toJSON (before ++ more))]
          pure changed { closeout = Nothing, remote = "unknown" }
        "handoff" -> do
          check (K.size e == 7 && part == prev && not (handed old))
          state <- e .: "state"
          check (state /= "active")
          branch <- e .: "remote" :: Parser Text
          check (branch `elem` ["unknown","present","absent"])
          delivery <- e .: "delivery" :: Parser (Maybe Object)
          mapM_ (\d -> do
            check (K.size d == 2 && issue old /= Nothing)
            void (d .: "pr" >>= nonempty)
            revision <- d .: "revision" :: Parser Text
            void (parseJSON (Object (K.insert "revision" (String revision) run)) :: Parser Run)) delivery
          hold <- e .: "hold"
          changed <- update [("state",String state),("hold",hold)]
          pure changed { closeout = Just e, remote = branch }
        "sample" -> do
          check (K.size e == 6 && part == prev && not (handed old))
          Inventory _ rows gaps <- e .: "inventory"
          git <- e .: "git"
          free <- e .: "free"
          check (all (>= 0) free)
          pure old { samples = Snapshot part rows gaps git free : samples old }
        _ -> fail "unknown event"
      pure (i,next)
  let result = M.insert ident s book
  -- Enforces uniqueness across logical jobs, successors and predecessors.
  when (op == "start" || op == "resume") $
    void (parseJSON (register result) :: Parser Register)
  pure result

replay :: B.ByteString -> Either String Book
replay raw = do
  C.require (B.null raw || B.last raw == '\n') "incomplete run journal"
  foldM apply M.empty (B.lines raw)
  where
    apply book line = do
      row <- checked line
      e <- parse (\o -> check (K.size o == 2) >> (o .: "at" >>= nonempty) >> o .: "event") row
      parse (step book) e

readBook :: FilePath -> IO (Either String Book)
readBook dir = withJournal dir Runs False (\raw _ -> pure (replay raw))

type Commit = Book -> Object -> IO () -> IO (Either String ())

writeEvent :: FilePath -> (Book -> Either String Object) -> Commit -> IO (Either String ())
writeEvent dir prepare commit = withJournal dir Runs True $ \raw append ->
  case change raw of
    Left err -> pure (Left err)
    Right Nothing -> pure (Right ())
    Right (Just (next,e)) -> do
      now <- getCurrentTime
      let row = object ["at" .= now, "event" .= e]
      commit next e (append (L.toStrict (encode row) <> "\n"))
  where
    change raw = do
      book <- replay raw
      e <- prepare book
      -- A lost acknowledgement can be retried. Never repeat a launch or
      -- let a changed handoff silently overwrite the recorded decision.
      case K.lookup "run" e of
        Just (String i) | (M.lookup i book >>= closeout) == Just e -> pure Nothing
        _ -> do
          next <- parse (step book) e
          pure (Just (next,e))

save :: Commit
save _ _ append = append >> pure (Right ())

launch :: FilePath -> (C.Profile -> IO (Either String C.Spaces)) -> B.ByteString -> IO (Either String ())
launch dir probe input = writeEvent dir (const (event ["start"] input)) $ \book e append ->
  case parse (plan book) e of
    Left err -> pure (Left err)
    Right (i,costs,claims) -> do
      let measure profile
            | all (covered profile claims) (M.keys costs) = probe profile
            | otherwise = pure (Left "growth outside declarations")
      reserveAfter dir (const append) measure (C.Request i costs)
  where
    plan book e = do
      run <- e .: "run"
      ident <- run .: "id"
      entry <- maybe (fail "missing run") pure (M.lookup ident book)
      let Run _ _ _ _ claims = native entry
      costs <- e .: "growth"
      pure (ident,costs,claims)
    covered p claims name = case M.lookup name (C.roots p) of
      Nothing -> False
      Just root -> any (\(Claim path _ fs _) ->
        (C.path root == path || (C.path root <> "/") `T.isPrefixOf` path) &&
        fs == fmap C.pool (M.lookup (C.volume root) (C.volumes p))) claims

event :: [Text] -> B.ByteString -> Either String Object
event allowed input = do
  o <- checked input
  C.require (K.lookup "type" o `elem` map (Just . String) allowed) "unexpected event"
  pure o

record :: FilePath -> B.ByteString -> IO (Either String ())
record dir input = writeEvent dir (const (event ["resume","handoff"] input)) save

-- Consume a trusted git worktree list --porcelain -z capture. Never run
-- Git from a declared checkout. Retain only the exact matching record.
registration :: Maybe Text -> B.ByteString -> Either String (Maybe Text)
registration checkout raw = do
  listing <- either (const (Left "invalid worktree encoding")) Right (decodeUtf8' raw)
  C.require (T.null listing || "\0\0" `T.isSuffixOf` listing) "incomplete worktree list"
  case [block | block <- T.splitOn "\0\0" listing, Just dir <- [checkout],
                T.takeWhile (/= '\0') block == "worktree " <> dir] of
    [] -> Right Nothing
    [block] -> Right (Just block)
    _ -> Left "duplicate worktree"

-- Retain observations related to this lineage only. Paths and controller
-- associations are observations, never a way to create a claim.
sample :: FilePath -> Text -> Text -> Bool -> B.ByteString -> B.ByteString -> IO (Either String ())
sample dir ident part warnings input git = writeEvent dir prepare save
  where
    prepare book = do
      s <- maybe (Left "unknown run") Right (M.lookup ident book)
      checkout <- parse (.: "checkout") (declaration s)
      tree <- registration checkout git
      source <- checked input
      Inventory phases rows gaps <- parse parseJSON (Object source)
      free <- parse (\o -> if K.member "free_after" o then o .: "free_after" else pure M.empty) source
              :: Either String (M.Map Text Integer)
      let Run i prev _ _ cs = native s
          ids = i:prev
          declared = [p | Claim p _ _ _ <- cs]
          scoped = [object ["path" .= p, "bytes" .= n, "owners" .= os, "kind" .= String "observed"]
                   | Root p n os <- rows, p `elem` declared || any (`elem` ids) os]
          observed = [object ["id" .= j,"phase" .= state] | (j,state) <- phases, j `elem` ids]
          inv = object ["mode" .= String "audit", "runs" .= observed, "roots" .= scoped,
                        "planned_bytes" .= (0::Int), "removed_bytes" .= (0::Int),
                        "errors" .= [True | warnings || gaps],"unreadable_parts" .= ([] :: [Value])]
      pure (K.fromList [("type",String "sample"),("run",String ident),("part",String part),
                        ("inventory",inv),("git",toJSON tree),("free",toJSON free)])
