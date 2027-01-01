-- The CLI owns one process per call. POSIX locks are process-wide. Do
-- not open a second descriptor for a locked inode. Nested locks follow
-- one order only, runs first and then capacity.
module Storage.Journal (Journal(..), withJournal) where

import Control.Exception (bracket)
import Control.Monad (unless, when)
import qualified Data.ByteString.Char8 as B
import System.FilePath ((</>))
import System.IO (SeekMode(AbsoluteSeek))
import System.Posix.Files
import System.Posix.IO (openFd)
import System.Posix.IO.ByteString hiding (openFd)
import System.Posix.Unistd (fileSynchronise)
import System.Posix.User (getEffectiveUserID)

data Journal = Runs | Claims

withJournal :: FilePath -> Journal -> Bool
            -> (B.ByteString -> (B.ByteString -> IO ()) -> IO a) -> IO a
withJournal dir which writing use = do
  uid <- getEffectiveUserID
  parent <- getSymbolicLinkStatus dir
  let owned f mode = fileOwner f == uid && fileMode f `intersectFileModes` accessModes == mode
      private f = owned f 0o600 && isRegularFile f && linkCount f == 1
      profile = dir </> "profile.json"
      journal = dir </> case which of
        Claims -> "claims.jsonl"
        Runs -> "runs.jsonl"
      flags = defaultFileFlags { nofollow = True, cloexec = True, nonBlock = True, append = writing }
  unless (isDirectory parent && owned parent 0o700) (fail "private state required")
  case which of
    Runs -> pure ()  -- Offline recovery does not require the machine profile.
    Claims -> do
      config <- getSymbolicLinkStatus profile
      unless (private config) (fail "private profile required")
  before <- getSymbolicLinkStatus journal
  unless (private before) (fail "private regular file required")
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
    let record line = do
          unless writing (fail "read-only state")
          when (size + toInteger (B.length line) > bound) (fail "ledger full")
          written <- fdWrite fd line
          unless (fromIntegral written == B.length line) (fail "incomplete append")
          fileSynchronise fd
    use raw record
