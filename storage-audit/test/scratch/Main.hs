{-# LANGUAGE OverloadedStrings, TypeApplications #-}
module Main (main) where

import Batch
import Boundary
import Control.Concurrent (forkFinally, newEmptyMVar, putMVar, takeMVar)
import Control.Exception
import Control.Exception.Context (displayExceptionContext)
import Control.Monad (forM_, void, when)
import qualified Data.ByteString.Char8 as B
import Data.List (sort)
import Fixture (outputs, retained)
import Foreign.C.Error (Errno(..), eXDEV, eFBIG)
import GHC.IO.Exception (ioe_errno)
import System.Directory
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.Posix.Files
import System.Posix.IO (OpenMode(ReadOnly), closeFd, createPipe, defaultFileFlags, openFd)
import qualified System.Posix.IO.ByteString as IO
import System.Posix.Process (ProcessStatus(Exited), exitImmediately, forkProcess, getProcessStatus)
import System.Posix.Resource
import System.Posix.Signals (Handler(Ignore), installHandler, sigXFSZ)
import System.Timeout (timeout)
import Test.Hspec hiding (before, after)

run :: Batch -> IO Result
run b = apply b "job" (generation b)

receipt :: FilePath -> IO B.ByteString
receipt dir = B.readFile (dir </> "control/receipt")

remaining :: FilePath -> IO [FilePath]
remaining dir = sort <$> listDirectory (dir </> "output")

hashes :: FilePath -> IO [String]
hashes dir = mapM (fmap digest . B.readFile . (dir </>)) retained

-- Force preflight before any fault. Failure during fixture preparation
-- cannot satisfy a refusal assertion.
refusal :: (FilePath -> IO ()) -> Expectation
refusal inject = withBatch $ \dir b -> do
  inject dir
  expected <- remaining dir
  start <- receipt dir
  run b `shouldThrow` anyIOException
  remaining dir `shouldReturn` expected
  receipt dir `shouldReturn` start

interrupt :: Point -> Batch -> IO ()
interrupt stop b = do
  pid <- forkProcess $ do
    let crash point = when (point == stop) (exitImmediately (ExitFailure 86))
    void (applyWith (pure Quiescent) crash b "job" (generation b))
    exitImmediately ExitSuccess
  getProcessStatus True False pid `shouldReturn` Just (Exited (ExitFailure 86))

-- An isolated worker holds a real shared lease and a file open until its
-- launcher releases the pipe. The test owns the worker and reaps it.
withReader :: FilePath -> Batch -> IO () -> IO ()
withReader dir b check = do
  (ready, signal) <- createPipe
  (gate, release) <- createPipe
  let launch = forkProcess $ do
        closeFd ready
        closeFd release
        leaseReader b $ withBinaryFile (dir </> "output/first.o") ReadMode $ \_ -> do
          void (IO.fdWrite signal "1")
          void (timeout 3000000 (IO.fdRead gate 1))
        void (IO.fdWrite signal "2")
        exitImmediately ExitSuccess
  supervise b launch $ do
    closeFd signal
    closeFd gate
    flip finally (closeFd release >> closeFd ready) $ do
      IO.fdRead ready 1 `shouldReturn` "1"
      check
      void (IO.fdWrite release "1")
      IO.fdRead ready 1 `shouldReturn` "2"
      -- No lease now, but still owned and not yet reaped.
      run b `shouldThrow` anyIOException

-- Fail a real append in the child, without changing the supervisor's limits.
writeFailure :: Point -> Batch -> IO ()
writeFailure stop b = do
  pid <- forkProcess $ do
    void (installHandler sigXFSZ Ignore Nothing)
    let cut point = when (point == stop) $
          setResourceLimit ResourceFileSize (ResourceLimits (ResourceLimit 0) (ResourceLimit 0))
    result <- try @IOException (applyWith (pure Quiescent) cut b "job" (generation b))
    exitImmediately $ case result of
      Left e | (Errno <$> ioe_errno e) == Just eFBIG -> ExitFailure 42
      _ -> ExitFailure 1
  getProcessStatus True False pid `shouldReturn` Just (Exited (ExitFailure 42))

main :: IO ()
main = hspec $ around_ bounded $ do
  describe "one disposable run with a reviewed private output" $ do
    it "accounts for allocation and free space, preserves evidence and repeats with zero changes" $
      withBatch $ \dir b -> do
        before <- hashes dir
        let readAsset name = B.readFile (dir </> "review/counter" </> name </> "quint-linux-amd64")
        readAsset "isolated" `shouldReturn` "damaged\n"
        readAsset "shared" `shouldReturn` "intact\n"
        let accepts source = (== digest "intact\n") . digest <$> readAsset source
        accepts "isolated" `shouldReturn` False
        accepts "shared" `shouldReturn` True
        result <- run b
        removed result `shouldBe` 3
        allocationBefore result `shouldSatisfy` (>0)
        allocationAfter result `shouldBe` 0
        doesPathExist (dir </> "output") `shouldReturn` False
        hashes dir `shouldReturn` before
        saved <- receipt dir
        length (B.lines saved) `shouldBe` 6
        again <- run b
        (removed again,allocationBefore again,allocationAfter again) `shouldBe` (0,0,0)
        receipt dir `shouldReturn` saved
        hashes dir `shouldReturn` before
        putStrLn ("Fixture allocated bytes " ++ show (allocationBefore result) ++
          ", residual 0, available-byte change " ++ show (freeAfter result - freeBefore result) ++
          ", retained hashes " ++ show (length before) ++ ", repeat 0")
    it "rejects a path in place of a controller ID, wrong generation and replay across roots" $
      withBatch $ \dir b -> withBatch $ \_ other -> do
        forM_ ["../output","/tmp","job/..","successor"] $ \bad ->
          apply b bad (generation b) `shouldThrow` anyIOException
        forM_ ["",generation other] $ \stamp -> apply b "job" stamp `shouldThrow` anyIOException
        remaining dir `shouldReturn` outputs
        receipt dir `shouldReturn` ""
    it "rejects an earlier preview after another reader appears" $ withBatch $ \dir b -> do
      withBinaryFile (dir </> "output/second.o") ReadMode $ \_ -> run b `shouldThrow` anyIOException
      remaining dir `shouldReturn` outputs
      receipt dir `shouldReturn` ""
    it "blocks while a worker has the lease and until its exit is accounted for (#97)" $
      withBatch $ \dir b -> do
        withReader dir b $ do
          run b `shouldThrow` anyIOException
          remaining dir `shouldReturn` outputs
        receipt dir `shouldReturn` ""
        removed <$> run b `shouldReturn` 3
    it "halts if visibility disappears between intent and unlink" $ withBatch $ \dir b -> do
      let probe = do
            raw <- receipt dir
            pure (if B.null raw then Quiescent else Unavailable)
      applyWith probe (const (pure ())) b "job" (generation b) `shouldThrow` anyIOException
      length . B.lines <$> receipt dir `shouldReturn` 1
      remaining dir `shouldReturn` outputs

  describe "confinement" $ do
    it "rejects path syntax at the descriptor boundary" $ withBatch $ \dir _ ->
      withDomain dir $ \fd -> forM_ ["",".","..","/","output/first.o","output\0suffix"] $ \name ->
        withEntry fd name Folder (const (pure ())) `shouldThrow` anyIOException
    it "refuses a real mount crossing during read-only lookup" $
      bracket (openFd "/" ReadOnly defaultFileFlags) closeFd $ \fd ->
        withEntry fd "proc" Folder (const (pure ())) `shouldThrow`
          (\e -> (Errno <$> ioe_errno e) == Just eXDEV)
    it "rejects a changed run-directory identity" $ refusal $ \dir -> do
      renameDirectory (dir </> "output") (dir </> "original")
      createDirectory (dir </> "output")
      setFileMode (dir </> "output") 0o700
    it "refuses a symlinked root even if it resolves to the same directory" $ refusal $ \dir -> do
      renameDirectory (dir </> "output") (dir </> "original")
      createSymbolicLink "original" (dir </> "output")
    it "rejects linked inodes" $ refusal $ \dir ->
      createLink (dir </> "output/second.o") (dir </> "shared/link")
    it "refuses a nested repository" $ refusal $ \dir ->
      createDirectoryIfMissing True (dir </> "output/other/.git")
    it "refuses mixed evidence" $ refusal $ \dir -> B.writeFile (dir </> "output/build.log") "retain"
    it "rechecks the retained manifest" $ refusal $ \dir ->
      B.appendFile (dir </> "review/joint/hekate-conflict/solver.log") "changed"
    forM_ [("symlink",createSymbolicLink "../shared/store"),
           ("FIFO",\p -> createNamedPipe p 0o600),
           ("same bytes on another inode",\p -> B.writeFile p (B.replicate 32768 'x') >> setFileMode p 0o600)] $
      \(label,replace) -> it ("holds a replaced second file before deleting the first, " ++ label) $
        refusal $ \dir -> do
          let path = dir </> "output/second.o"
          renameFile path (dir </> "original")
          replace path
    it "rechecks in-place writes even at the same size" $ refusal $ \dir ->
      B.writeFile (dir </> "output/second.o") (B.replicate 32768 'y')
    it "rejects a world-readable decision" $ refusal $ \dir ->
      setFileMode (dir </> "control/decision.json") 0o644
    it "refuses a replaced run journal with identical bytes" $ refusal $ \dir -> do
      let file = dir </> "control/runs.jsonl"
      renameFile file (dir </> "saved")
      copyFile (dir </> "saved") file
      setFileMode file 0o600
    it "holds a sandbox whose owner-only mode changed" $ refusal $ \dir -> setFileMode dir 0o750
    it "rejects a forged decision" $ refusal $ \dir ->
      B.writeFile (dir </> "control/decision.json") "{}"
    it "rejects an interrupted handoff" $ refusal $ \dir -> do
      let path = dir </> "control/runs.jsonl"
      events <- B.lines <$> B.readFile path
      B.writeFile path (B.unlines (take 2 events))
    it "refuses a torn receipt" $ refusal $ \dir ->
      B.writeFile (dir </> "control/receipt") "partial"
    it "refuses an unexplained disappearance before a durable intent" $ refusal $ \dir ->
      renameFile (dir </> "output/first.o") (dir </> "moved")
    it "rechecks the second output between intent and the first unlink" $ withBatch $ \dir b -> do
      let intervene p = when (p == AfterIntent 0) $ B.appendFile (dir </> "output/second.o") "late"
      applyWith (pure Quiescent) intervene b "job" (generation b) `shouldThrow` anyIOException
      remaining dir `shouldReturn` outputs
      run b `shouldThrow` anyIOException
      remaining dir `shouldReturn` outputs

  describe "progress, failure and cancellation" $ do
    forM_ [(AfterIntent 0,3),(AfterUnlink 0,2),(AfterCommit 0,2),(AfterUnlink 2,0)] $
      \(point,expected) -> it ("reconciles worker exit at " ++ show point) $
        withBatch $ \dir b -> do
          before <- hashes dir
          interrupt point b
          removed <$> run b `shouldReturn` expected
          removed <$> run b `shouldReturn` 0
          hashes dir `shouldReturn` before
    it "rejects a new resumed lineage after a partial apply" $ withBatch $ \dir b -> do
      interrupt (AfterCommit 0) b
      let path = dir </> "control/runs.jsonl"
      events <- B.lines <$> B.readFile path
      B.writeFile path (B.unlines (take 2 events ++
        ["{\"at\":\"later\",\"event\":{\"type\":\"resume\",\"run\":\"job\",\"part\":\"next\",\"resumedFrom\":\"successor\",\"resources\":[]}}"]))
      run b `shouldThrow` anyIOException
      remaining dir `shouldReturn` ["second.o"]
    it "rejects changed evidence before resuming" $ withBatch $ \dir b -> do
      interrupt (AfterUnlink 0) b
      B.appendFile (dir </> "review/joint/caller/dist-newstyle/cache/plan.json") "changed"
      run b `shouldThrow` anyIOException
      remaining dir `shouldReturn` ["second.o"]
    forM_ [(BeforeIntent 0,0,outputs),(AfterUnlink 0,1,["second.o"])] $
      \(point,count,files) -> it ("stops on receipt failure at record " ++ show count) $
        withBatch $ \dir b -> do
          writeFailure point b
          remaining dir `shouldReturn` files
          length . B.lines <$> receipt dir `shouldReturn` count
          removed <$> run b `shouldReturn` (length files + 1)
    it "releases the lease after cancellation and rechecks before retry" $ withBatch $ \dir b -> do
      ready <- newEmptyMVar
      gate <- newEmptyMVar
      done <- newEmptyMVar
      let stop point = when (point == AfterIntent 0) (putMVar ready () >> takeMVar gate)
      owner <- forkFinally (applyWith (pure Quiescent) stop b "job" (generation b)) (putMVar done)
      takeMVar ready
      throwTo owner ThreadKilled
      outcome <- takeMVar done
      either fromException (const Nothing) outcome `shouldBe` Just ThreadKilled
      remaining dir `shouldReturn` outputs
      writeFile (dir </> "output/new") "new work"
      run b `shouldThrow` anyIOException
      remaining dir `shouldReturn` ["first.o","new","second.o"]
    it "keeps cancellation primary when releasing a descriptor also fails" $ do
      result <- try @SomeException $ withRelease (pure ()) (const (fail "close diagnostic"))
        (const (throwIO ThreadKilled :: IO ()))
      case result of
        Right () -> expectationFailure "cancellation lost"
        Left e -> do
          fromException e `shouldBe` Just ThreadKilled
          displayExceptionContext (someExceptionContext e) `shouldContain` "close diagnostic"
    forM_ [(False,False),(True,False),(False,True),(True,True)] $ \(primary,secondary) ->
      it ("keeps Counter #98 precedence and diagnostics " ++ show (primary,secondary)) $ do
        let work () = when primary (throwIO (ExitFailure 23))
            release () = when secondary (throwIO (ExitFailure 42))
        result <- try @SomeException $ withRelease (pure ()) pure $ \() ->
          withRelease (pure ()) release work
        case result of
          Right () -> (primary,secondary) `shouldBe` (False,False)
          Left e -> do
            fromException e `shouldBe` Just (ExitFailure (if primary then 23 else 42))
            displayException e `shouldContain` (if primary then "23" else "42")
            when (primary && secondary) $
              displayExceptionContext (someExceptionContext e) `shouldContain` "release failed: ExitFailure 42"
  where
    bounded test = timeout 10000000 test >>= maybe (expectationFailure "fixture watchdog") pure
