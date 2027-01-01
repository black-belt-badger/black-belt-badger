{-# LANGUAGE OverloadedStrings #-}
module Batch
  ( Batch, Result(..), Point(..), Visibility(..), withBatch, generation
  , apply, applyWith, leaseReader, supervise ) where

import Boundary
import Control.Monad (forM)
import Data.Aeson hiding (Result)
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import Data.IORef
import Data.List (sort)
import qualified Data.Map.Strict as M
import Evidence.JSON (decodeEvidence)
import Fixture
import qualified Storage.Preview as P
import qualified Storage.Run as Run
import System.Directory (doesPathExist)
import System.Exit (ExitCode(ExitSuccess))
import System.FilePath ((</>), splitDirectories)
import System.Posix.Files (getFdStatus, setFileMode, statusChangeTimeHiRes)
import System.Posix.Process (ProcessStatus(Exited), getProcessStatus)
import System.Posix.Types (Fd, ProcessID)
import System.Posix.Unistd (fileSynchronise)

-- The supervisor retains the sealed plan across worker exits. No constructor,
-- pre-existing root, command line or path from a report is accepted.
data Batch = Batch
  { domain :: Fd, rootId :: Identity, controlId :: Identity, leaseId :: Identity
  , receiptId :: Identity, scratchId :: Identity, entries :: [(FilePath, Pin)]
  , runId :: Identity, decisionId :: Identity, workers :: IORef Int
  , retainedDigest :: String, original :: B.ByteString, journal :: B.ByteString
  , delivery :: Value, generation :: String, initialBytes :: Integer }

data Pin = Pin Identity Integer String String deriving (Eq,Show)
data Result = Result
  { removed :: Int, allocationBefore :: Integer, allocationAfter :: Integer
  , freeBefore :: Integer, freeAfter :: Integer } deriving (Eq,Show)

data Visibility = Quiescent | Unavailable deriving Eq
data Point = BeforeIntent Int | AfterIntent Int | AfterUnlink Int | AfterCommit Int deriving (Eq,Show)

pin :: Fd -> IO Pin
pin fd = Pin <$> identity fd <*> allocated fd <*>
  (show . statusChangeTimeHiRes <$> getFdStatus fd) <*> (digest <$> contents fd)

retainedHash :: Fd -> IO String
retainedHash root = do
  let visit fd [name] = withEntry fd name Regular (fmap digest . contents)
      visit fd (name:rest) = withEntry fd name Folder (\d -> visit d rest)
      visit _ [] = fail "empty evidence path"
  hashes <- mapM (visit root . splitDirectories) retained
  pure (digest (asBytes (zip retained hashes)))

same :: Fd -> Identity -> IO ()
same fd expected = do
  observed <- identity fd
  ensure (observed == expected) "changed identity or device"

-- Prove that the protected #156 history, including its specific hold and
-- successful closeout, agrees with the separately approved #157 fixture.
checkRegister :: B.ByteString -> Value -> IO ()
checkRegister bytes request = do
  book <- either fail pure (Run.replay bytes)
  s <- maybe (fail "missing controller") pure (M.lookup "job" book)
  let d = Run.declaration s
      hold = object ["reason" .= String "Delivery awaiting verification",
                     "nextOwner" .= String "sample-reviewer","recheck" .= String "After landed CI"]
      approved = object ["version" .= (1::Int), "runs" .= [Object (K.insert "hold" Null d)]]
      native = K.lookup "native" (objectValue request)
  ensure (M.size book == 1 && Run.current s == "successor" && Run.handed s &&
          K.lookup "hold" d == Just hold && Just approved == K.lookup "register" (objectValue request) &&
          (Run.closeout s >>= K.lookup "delivery") == (native >>= K.lookup "delivery" . objectValue))
         "unresolved handoff or changed lineage"

review :: B.ByteString -> Value -> IO String
review raw proof = do
  p <- either fail pure (P.preview "offline" Nothing raw (read "2026-01-02 00:10:00 UTC") proof)
  ensure (P.reviewableOutputs p == [0]) "preview held"
  pure (P.generation p)

withBatch :: (FilePath -> Batch -> IO a) -> IO a
withBatch use = withFixture $ \dir root proof -> withEntry root "control" Folder $ \control -> do
  parent <- identity root
  ctl <- identity control
  lease <- withEntry control "lease" Regular identity
  receipt <- withEntry control "receipt" Receipt identity
  (out, manifest, size) <- withEntry root "output" Folder $ \fd -> do
    ident <- identity fd
    blocks <- allocated fd
    files <- forM outputs $ \p -> (,) p <$> withEntry fd p Regular pin
    pure (ident,files,blocks + sum [n | (_, Pin _ n _ _) <- files])
  hashes <- retainedHash root
  let seal = digest (B.pack (show (parent,ctl,lease,receipt,out,manifest)))
      save name bytes = do
        let path = dir </> "control" </> name
        exists <- doesPathExist path
        ensure (not exists) "unexpected control file"
        B.writeFile path bytes
        setFileMode path 0o600
        withEntry control name Regular $ \fd -> fileSynchronise fd >> identity fd
  request <- permit dir size seal hashes
  logBytes <- registration request
  checkRegister logBytes request
  let raw = asBytes request
  stamp <- review raw proof
  runKey <- save "runs.jsonl" logBytes
  decisionKey <- save "decision.json" raw
  withEntry control "lease" Regular fileSynchronise
  withEntry control "receipt" Regular fileSynchronise
  fileSynchronise control
  fileSynchronise root
  pending <- newIORef 0
  use dir (Batch root parent ctl lease receipt out manifest runKey decisionKey pending
           hashes raw logBytes proof stamp size)

-- Register before launch and clear only after a successful wait. A failed
-- launch, failed worker or interrupted wait leaves the run held.
supervise :: Batch -> IO ProcessID -> IO a -> IO a
supervise batch launch use = withRelease start reap (const use)
  where
    change n = atomicModifyIORef' (workers batch) (\x -> (x+n,()))
    start = change 1 >> launch
    reap pid = do
      status <- getProcessStatus True False pid
      ensure (status == Just (Exited ExitSuccess)) "worker did not exit successfully"
      change (-1)

leaseReader :: Batch -> IO a -> IO a
leaseReader batch use = withEntry (domain batch) "control" Folder $ \control ->
  withEntry control "lease" Regular $ \fd -> lock fd True >> use

apply :: Batch -> String -> String -> IO Result
apply = applyWith (pure Quiescent) (const (pure ()))

-- Only the isolated supervisor may assert complete visibility. Every user
-- participates in the same lease. Loss of either fact holds the whole batch.
applyWith :: IO Visibility -> (Point -> IO ()) -> Batch -> String -> String -> IO Result
applyWith observe hook batch run expected = do
  ensure (run == "job" && expected == generation batch) "wrong run or generation"
  withEntry root "control" Folder $ \ctl ->
    withEntry ctl "lease" Regular $ \lease -> do
      same ctl (controlId batch)
      same lease (leaseId batch)
      lock lease False
      withEntry ctl "receipt" Receipt $ \fd -> do
        same fd (receiptId batch)
        raw <- contents fd
        let count = length (B.lines raw)
        ensure (count <= length records && raw == B.concat (take count records)) "invalid receipt"
        (start,bytes) <- validate count
        before <- available root
        loop fd count
        (_,residual) <- validate (length records)
        after <- available root
        pure (Result (total - start) bytes residual before after)
  where
    root = domain batch
    files = entries batch
    total = length files + 1
    -- Indexed, deterministic, newline-terminated append records. Only the
    -- prefix ending in an intent can explain one missing uncommitted entry.
    records = [B.pack (unwords [expected,show i,phase,show (initialBytes batch)] ++ "\n")
              | i <- [0..total-1], phase <- ["intent","done"]]
    validate count = do
      checkDomain root
      same root (rootId batch)
      visible <- observe
      pending <- readIORef (workers batch)
      ensure (visible == Quiescent && pending == 0) "incomplete visibility or unreaped worker"
      checkLocalReaders (scratchId batch : [k | (_,Pin k _ _ _) <- files])
      withEntry root "control" Folder $ \ctl -> do
        same ctl (controlId batch)
        withEntry ctl "lease" Regular (`same` leaseId batch)
        withEntry ctl "receipt" Regular $ \fd -> do
          same fd (receiptId batch)
          bytes <- contents fd
          ensure (bytes == B.concat (take count records)) "receipt changed"
        logBytes <- withEntry ctl "runs.jsonl" Regular $ \fd -> same fd (runId batch) >> contents fd
        raw <- withEntry ctl "decision.json" Regular $ \fd -> same fd (decisionId batch) >> contents fd
        request <- either fail pure (decodeEvidence raw)
        checkRegister logBytes request
        ensure (raw == original batch && logBytes == journal batch) "forged or changed registration"
        stamp <- review raw (delivery batch)
        ensure (stamp == expected) "changed preview"
      retainedHash root >>= \h -> ensure (h == retainedDigest batch) "retained evidence changed"
      present <- elem "output" <$> names root
      (n, remaining) <- if not present then pure (total,0) else
        withEntry root "output" Folder $ \dir -> do
          same dir (scratchId batch)
          children <- sort <$> names dir
          let i = length files - length children
              suffix = drop i files
          ensure (i >= 0 && children == sort (map fst suffix)) "unexpected or nested entry"
          blocks <- allocated dir
          sizes <- forM suffix $ \(name, wanted@(Pin _ bytes _ _)) ->
            withEntry dir name Regular $ \fd -> do
              actual <- pin fd
              ensure (actual == wanted) "replaced or modified output"
              pure bytes
          pure (i,blocks + sum sizes)
      ensure (n == count `div` 2 || (odd count && n == count `div` 2 + 1)) "unexplained change"
      pure (n,remaining)
    loop fd count = case drop count records of
      [] -> pure ()
      line:_ -> do
        let i = count `div` 2
        if even count then do
          hook (BeforeIntent i)
          voidCheck count
          appendRecord fd line
          hook (AfterIntent i)
        else do
          (n,_) <- validate count
          if n == i then removeOne i >> hook (AfterUnlink i)
          else syncParent i
          voidCheck count
          appendRecord fd line
          hook (AfterCommit i)
        loop fd (count+1)
    voidCheck count = validate count >> pure ()
    -- A crash or sync error can occur between unlink and directory fsync.
    -- Re-establish durability before completing an outstanding intent.
    syncParent i
      | i == length files = fileSynchronise root
      | otherwise = withEntry root "output" Folder $ \dir ->
          same dir (scratchId batch) >> fileSynchronise dir
    removeOne i = withEntry root "output" Folder $ \dir -> do
      same dir (scratchId batch)
      case drop i files of
        (name,wanted):_ -> withEntry dir name Regular $ \fd -> do
          actual <- pin fd
          ensure (actual == wanted) "identity changed before unlink"
          unlink dir name fd Regular
        [] -> unlink root "output" dir Folder
