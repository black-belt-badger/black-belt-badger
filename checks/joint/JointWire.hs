{-# LANGUAGE OverloadedStrings #-}
module JointWire (checkWire) where

import Control.Concurrent.Async (concurrently)
import Control.Exception (bracket)
import Control.Monad (forM_, unless, when)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import qualified Data.ByteString.Lazy as L
import Data.Char (isSpace, toLower)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import JointProcess (captureProcess, streamProcess)
import Network.Socket
import qualified Network.Socket.ByteString as Socket
import Network.TLS
import Network.TLS.Extra.Cipher (ciphersuite_default)
import System.Environment (getEnv)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO (hFlush, stdout)
import System.IO.Temp (withSystemTempDirectory)
import System.Process (CreateProcess(cwd, env), proc)
import Verification.Process.Interactive (communicate, withChild)
import System.Timeout (timeout)
import Text.Read (readMaybe)

bounded :: Int -> String -> IO a -> IO a
bounded seconds label action = do
  result <- timeout (seconds * 1000000) action
  maybe (fail (label ++ " timed out")) pure result

certificates :: FilePath -> IO ServerParams
certificates directory = do
  let openssl args = do
        (code, (_, details)) <- captureProcess (10 * 1000000) (proc "openssl" args) {cwd = Just directory}
        unless (code == ExitSuccess) $ fail ("openssl: " ++ show code ++ " " ++ C.unpack details)
  bounded 10 "certificate generation" $ do
    openssl ["req","-new","-newkey","rsa:2048","-nodes","-x509","-days","1",
             "-subj","/CN=EDGAR loopback fixture CA","-keyout","ca.key","-out","ca.pem",
             "-addext","basicConstraints=critical,CA:TRUE"]
    openssl ["req","-new","-newkey","rsa:2048","-nodes","-subj","/CN=www.sec.gov",
             "-keyout","leaf.key","-out","leaf.csr"]
    writeFile (directory </> "leaf.ext") "subjectAltName=DNS:www.sec.gov\nextendedKeyUsage=serverAuth\n"
    openssl ["x509","-req","-in","leaf.csr","-CA","ca.pem","-CAkey","ca.key","-CAcreateserial",
             "-out","leaf.pem","-days","1","-extfile","leaf.ext"]
  credential <- either fail pure =<< credentialLoadX509 (directory </> "leaf.pem") (directory </> "leaf.key")
  let defaults = defaultParamsServer
  pure defaults
    { serverShared = (serverShared defaults) {sharedCredentials = Credentials [credential]}
    , serverSupported = (serverSupported defaults) {supportedCiphers = ciphersuite_default}
    }

-- Read headers without consuming bytes beyond CONNECT, where the stream
-- changes to TLS. The TLS transport retains its own buffered records.
request :: (Int -> IO B.ByteString) -> IO B.ByteString
request receive = do
  first <- line
  when (B.null first) $ fail "missing request"
  headers (64 :: Int) Nothing
  pure first
  where
    line = do
      raw <- collect 4096 []
      unless ("\r" `B.isSuffixOf` raw) $ fail "request line lacks CRLF"
      pure (B.init raw)
    collect :: Int -> [B.ByteString] -> IO B.ByteString
    collect 0 _ = fail "request line exceeds 4096 bytes"
    collect n chunks = do
      byte <- receive 1
      if byte == "\n" then pure (B.concat (reverse chunks))
      else if B.null byte then fail "unexpected EOF in headers"
      else collect (n - 1) (byte : chunks)
    headers 0 _ = fail "incomplete request headers"
    headers remaining lengthSoFar = do
      field <- line
      let (name, value) = C.break (== ':') field
      if B.null field then drain (maybe 0 id lengthSoFar)
      else if C.map toLower name == "content-length"
        then case (lengthSoFar, readMaybe (C.unpack (B.drop 1 value))) of
          (Nothing, Just size) | size >= 0 && size <= 1048576 -> headers (remaining - 1) (Just size)
          _ -> fail "invalid or repeated Content-Length"
        else headers (remaining - 1) lengthSoFar
    drain 0 = pure ()
    drain n = do
      bytes <- receive (min n 4096)
      when (B.null bytes) $ fail "truncated request"
      drain (n - B.length bytes)

data Family = Ollama | Edgar deriving Eq

checkWire :: FilePath -> IO ()
checkWire binary = do
  code <- streamProcess (10 * 1000000) (proc binary [])
  unless (code == ExitSuccess) $ fail ("standalone CIK check: " ++ show code)
  withSystemTempDirectory "joint-tls" $ \directory -> do
    params <- certificates directory
    forM_ [Ollama, Edgar] $ \family ->
      forM_ [200, 429 :: Int] $ \status -> runCase directory params family status
  where
    runCase directory params family status = bracket (socket AF_INET Stream defaultProtocol) close $ \listener -> do
      bind listener (SockAddrInet 0 (tupleToHostAddress (127,0,0,1)))
      listen listener 2
      port <- show <$> socketPort listener
      searchPath <- getEnv "PATH"
      let label = if family == Ollama then "ollama" else "edgar"
          requestLine = if family == Ollama then "POST /api/chat HTTP/1.1" else "GET /files/company_tickers.json HTTP/1.1"
          caseBody = if family == Ollama
            then "{\"message\":{\"role\":\"assistant\",\"content\":\"Hello!\"},\"done\":true}"
            else "{\"0\":{\"ticker\":\"TEST\",\"cik_str\":829224,\"title\":\"Fixture\"}}"
          body = if status == 200 then caseBody else "not JSON"
          final = if status == 200 then "200 OK" else "429 Fixture limit"
          expected = case (family, status) of
            (Ollama, 200) -> "Hello!"
            (Ollama, _) -> "UnexpectedStatus 429, OpenThroughHeaders, ReceivedStatus 429"
            (Edgar, 200) -> "TEST 0000829224"
            (Edgar, _) -> "ResponseError (UnsuccessfulStatus 429 Fixture limit)"
          response :: (Int -> IO B.ByteString) -> (B.ByteString -> IO ()) -> IO ()
          response receive send = do
            actual <- request receive
            unless (actual == requestLine) $ fail ("unexpected request " ++ show actual)
            send "HTTP/1.1 102 Processing\r\nX-Progress: first\r\n\r\n"
            send ("HTTP/1.1 " <> final <> "\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: "
                  <> C.pack (show (B.length body)) <> "\r\n\r\n" <> body)
            extra <- receive 1
            unless (B.null extra) $ fail "extra request bytes on original connection"
          serve = bracket (fst <$> accept listener) close $ \peer ->
            if family == Ollama then response (Socket.recv peer) (Socket.sendAll peer)
            else do
              target <- request (Socket.recv peer)
              unless (target `elem` ["CONNECT www.sec.gov:443 HTTP/1.0", "CONNECT www.sec.gov:443 HTTP/1.1"]) $
                fail "unexpected tunnel target"
              Socket.sendAll peer "HTTP/1.1 200 Connection Established\r\n\r\n"
              context <- contextNew peer params
              handshake context
              pending <- newBuffer
              response (readTLS context pending) (sendData context . L.fromStrict)
          command = (proc binary [label,port])
            { env = Just [("PATH", searchPath),("LANG","C.UTF-8"),("SSL_CERT_FILE", directory </> "ca.pem"),
                          ("https_proxy", "http://127.0.0.1:" ++ port)]
            }
      (exit, ((output, errors), ())) <- withChild (10 * 1000000) command $ \pipes ->
        concurrently (communicate pipes B.empty) serve
      second <- timeout 50000 $ bracket (fst <$> accept listener) close (const (pure ()))
      when (second == Just ()) $ fail "second connection"
      unless (exit == ExitSuccess && C.unpack (C.dropWhileEnd isSpace (C.dropWhile isSpace output)) == expected) $
        fail (label ++ " " ++ show status ++ ": " ++ show exit ++ ", " ++ show output ++ ", stderr: " ++ show errors)
      putStrLn (label ++ " 102 -> " ++ show status ++ ", connections=1 requests=1, " ++ expected)
      hFlush stdout

newBuffer :: IO (IORef B.ByteString)
newBuffer = newIORef B.empty

readTLS :: Context -> IORef B.ByteString -> Int -> IO B.ByteString
readTLS context buffer size = do
  pending <- readIORef buffer
  bytes <- if B.null pending then recvData context else pure pending
  let (result, rest) = B.splitAt size bytes
  writeIORef buffer rest
  pure result
