{-# LANGUAGE OverloadedStrings #-}
module Storage.Ledger (Action(..), transact, replay) where

import Control.Exception (bracket)
import Control.Monad (foldM, unless, when)
import Data.Aeson (FromJSON(..), encode, object, withObject, (.:), (.=))
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import qualified Data.Map.Strict as M
import Data.Text (Text)
import Evidence.JSON (decodeEvidence)
import Storage.Capacity
import Storage.Input (check, nonempty)
import System.FilePath ((</>))
import System.IO (SeekMode(AbsoluteSeek))
import System.Posix.Files
import System.Posix.IO (openFd)
import System.Posix.IO.ByteString hiding (openFd)
import System.Posix.Unistd (fileSynchronise)
import System.Posix.User (getEffectiveUserID)

data Action = Check | Reserve | Remaining deriving Eq
data Entry = Entry Bool Text Budget

instance FromJSON Entry where
  parseJSON = withObject "entry" $ \o -> do
    check (K.size o == 3)
    Entry <$> o .: "new" <*> (o .: "run" >>= nonempty) <*> o .: "pools"

-- A completed ID stays spent. No timeout or process exit releases a claim.
transition :: Claims -> Entry -> Either String Claims
transition history (Entry new run next) = do
  require (all (/= Amount 0 0) next) "empty pool estimate"
  case (new, M.lookup run history) of
    (True, Nothing) -> require (not (M.null next)) "empty claim"
    (False, Just old) -> require (not (M.null old) && M.isSubmapOfBy fits next old)
                                 "invalid remaining growth"
    _ -> Left "invalid claim transition"
  pure (M.insert run next history)

replay :: B.ByteString -> Either String Claims
replay raw = do
  require (B.null raw || B.last raw == '\n') "incomplete ledger"
  foldM step M.empty (B.lines raw)
  where
    step acc line = case decodeEvidence line of
      Left _ -> Left "invalid ledger"
      Right entry -> transition acc entry

-- One pre-existing, local journal for this workstation account. One command
-- per process. POSIX record locks are process-wide, so never open a second
-- descriptor for this inode during the transaction.
transact :: FilePath -> Action -> (Profile -> IO (Either String Spaces)) -> Request
         -> IO (Either String ())
transact dir action measure request = do
  uid <- getEffectiveUserID
  parent <- getSymbolicLinkStatus dir
  let owned f mode = fileOwner f == uid && fileMode f `intersectFileModes` accessModes == mode
      private f = owned f 0o600 && isRegularFile f && linkCount f == 1
      profile = dir </> "profile.json"
      journal = dir </> "claims.jsonl"
      writing = action /= Check
      flags = defaultFileFlags { nofollow = True, cloexec = True, nonBlock = True, append = writing }
  unless (isDirectory parent && owned parent 0o700) (fail "private state required")
  config <- getSymbolicLinkStatus profile
  before <- getSymbolicLinkStatus journal
  unless (private config && private before) (fail "private regular files required")
  bracket (openFd journal (if writing then ReadWrite else ReadOnly) flags) closeFd $ \fd -> do
    waitToSetLock fd (if writing then WriteLock else ReadLock, AbsoluteSeek, 0, 0)
    current <- getFdStatus fd
    unless (private current && fileID before == fileID current && deviceID before == deviceID current)
           (fail "changed ledger")
    let size = fromIntegral (fileSize current) :: Integer
        bound = 16 * 1024 * 1024
    when (size > bound) (fail "ledger limit")
    raw <- if size == 0 then pure B.empty else fdRead fd (fromIntegral size)
    unless (toInteger (B.length raw) == size) (fail "incomplete read")
    p <- B.readFile profile >>= either (const (fail "invalid profile")) pure . decodeEvidence
    case (,) <$> replay raw <*> resolve p request of
      Left err -> pure (Left err)
      Right (history, pair@(run, cost)) -> do
        let new = action /= Remaining
            entry = Entry new run cost
            line = L.toStrict (encode (object ["new" .= new, "run" .= run, "pools" .= cost])) <> "\n"
        decision <- if new then do
          measured <- measure p
          pure (measured >>= \spaces -> admit (slots p) spaces history pair)
          else pure (() <$ transition history entry)
        case decision of
          Right () | writing -> do
            when (size + toInteger (B.length line) > bound) (fail "ledger full")
            written <- fdWrite fd line
            unless (fromIntegral written == B.length line) (fail "incomplete append")
            fileSynchronise fd
            pure (Right ())
          _ -> pure decision
