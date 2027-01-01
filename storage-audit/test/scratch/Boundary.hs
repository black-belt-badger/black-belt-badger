{-# LANGUAGE ForeignFunctionInterface, TypeApplications #-}
module Boundary
  ( Kind(..), Identity, identity, withEntry, withDomain, names, contents
  , allocated, available, lock, unlink, appendRecord, digest, ensure, checkLocalReaders
  , withRelease, checkDomain ) where

import Control.Exception (SomeException(..), ExceptionWithContext(..), addExceptionContext,
                          displayException, mask, someExceptionContext, throwIO, try)
import Control.Exception.Annotation (ExceptionAnnotation(..))
import Control.Monad (unless)
import qualified Crypto.Hash.SHA256 as SHA
import qualified Data.ByteString.Base16 as Hex
import qualified Data.ByteString.Char8 as B
import Data.Int (Int64)
import Foreign.C
import System.Directory (listDirectory)
import System.Posix.Directory (openDirStream, closeDirStream, readDirStream)
import System.Posix.Files
import System.Posix.IO (OpenMode(ReadOnly), closeFd, defaultFileFlags, openFd, directory, nofollow, cloexec)
import qualified System.Posix.IO.ByteString as IO
import System.Posix.Types (Fd(..))
import System.Posix.Unistd (fileSynchronise)
import System.Posix.User (getEffectiveUserID, getRealUserID)
import Text.Read (readMaybe)

foreign import ccall unsafe "fixture_open" openEntry :: Fd -> CString -> CInt -> CInt -> IO Fd
foreign import ccall unsafe "fixture_lock" takeLock :: Fd -> CInt -> IO CInt
foreign import ccall safe "fixture_unlink" removeEntry :: Fd -> CString -> Fd -> CInt -> IO CInt
foreign import ccall unsafe "fixture_allocated" used :: Fd -> IO Int64
foreign import ccall unsafe "fixture_available" freeBytes :: Fd -> IO Int64

ensure :: Bool -> String -> IO ()
ensure ok reason = unless ok (ioError (userError reason))

digest :: B.ByteString -> String
digest = B.unpack . Hex.encode . SHA.hash

data Kind = Folder | Regular | Receipt deriving Eq

newtype ReleaseFailure = ReleaseFailure String
instance ExceptionAnnotation ReleaseFailure where
  displayExceptionAnnotation (ReleaseFailure detail) = "release failed: " ++ detail

-- Counter #98. A close error matters, but cannot replace cancellation or
-- another primary failure. Never schedule an unlink as a finalizer.
withRelease :: IO a -> (a -> IO ()) -> (a -> IO b) -> IO b
withRelease acquire release use = mask $ \restore -> do
  resource <- acquire
  primary <- try @SomeException (restore (use resource))
  secondary <- try @SomeException (release resource)
  let propagate e@(SomeException cause) =
        throwIO (ExceptionWithContext (someExceptionContext e) cause)
  case (primary,secondary) of
    (Right result,Right ()) -> pure result
    (Right _,Left e) -> propagate e
    (Left e,Right ()) -> propagate e
    (Left e,Left problem) ->
      propagate (addExceptionContext (ReleaseFailure (displayException problem)) e)

withDomain :: FilePath -> (Fd -> IO a) -> IO a
withDomain path use = withRelease (openFd path ReadOnly flags) closeFd $ \fd -> checkDomain fd >> use fd
  where flags = defaultFileFlags {directory = True, nofollow = True, cloexec = True}

checkDomain :: Fd -> IO ()
checkDomain fd = do
  uid <- getEffectiveUserID
  real <- getRealUserID
  s <- getFdStatus fd
  ensure (uid == real && uid /= 0 && fileOwner s == uid &&
          fileMode s `intersectFileModes` 0o7777 == 0o700) "untrusted fixture root"

withEntry :: Fd -> FilePath -> Kind -> (Fd -> IO a) -> IO a
withEntry parent name kind use = do
  ensure ('\0' `notElem` name) "invalid component"
  withCString name $ \c -> withRelease
    (throwErrnoIfMinus1 "confined open" (openEntry parent c (flag (kind == Folder)) (flag (kind == Receipt))))
    closeFd use

flag :: Bool -> CInt
flag True = 1
flag False = 0

lock :: Fd -> Bool -> IO ()
lock fd shared = throwErrnoIfMinus1_ "worker or cleaner still holds lease" (takeLock fd (flag shared))

unlink :: Fd -> FilePath -> Fd -> Kind -> IO ()
unlink parent name pinned kind = do
  ensure (kind /= Receipt && '\0' `notElem` name) "invalid removal"
  withCString name $ \c -> throwErrnoIfMinus1_ "confined unlink"
    (removeEntry parent c pinned (flag (kind == Folder)))

type Identity = (Integer, Integer)

identity :: Fd -> IO Identity
identity fd = do
  s <- getFdStatus fd
  pure (fromIntegral (deviceID s), fromIntegral (fileID s))

names :: Fd -> IO [FilePath]
names fd = listDirectory ("/proc/self/fd/" ++ show fd)

-- Check the isolated supervisor itself as well as excluding participating
-- workers with flock. Keep the stream open while validating every descriptor.
checkLocalReaders :: [Identity] -> IO ()
checkLocalReaders targets = withRelease (openDirStream "/proc/self/fd") closeDirStream $ \stream ->
  let next = do
        name <- readDirStream stream
        case name of
          "" -> pure ()
          "." -> next
          ".." -> next
          _ -> do
            fd <- maybe (fail "incomplete reader inventory") pure (readMaybe name)
            actual <- identity fd
            ensure (actual `notElem` targets) "active local reader"
            next
  in next

allocated, available :: Fd -> IO Integer
allocated fd = fromIntegral <$> throwErrnoIfMinus1 "allocation" (used fd)
available fd = fromIntegral <$> throwErrnoIfMinus1 "available" (freeBytes fd)

contents :: Fd -> IO B.ByteString
contents fd = do
  bytes <- fileSize <$> getFdStatus fd
  ensure (bytes >= 0 && bytes <= 1048576) "invalid fixture size"
  raw <- if bytes == 0 then pure B.empty else IO.fdRead fd (fromIntegral bytes)
  ensure (B.length raw == fromIntegral bytes) "short fixture read"
  pure raw

appendRecord :: Fd -> B.ByteString -> IO ()
appendRecord fd bytes = do
  written <- IO.fdWrite fd bytes
  ensure (fromIntegral written == B.length bytes) "incomplete receipt"
  fileSynchronise fd
