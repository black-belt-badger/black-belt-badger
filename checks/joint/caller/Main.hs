{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Monad (unless)
import qualified Data.Text as Text
import Network.HTTP.Types.Status (statusCode, statusMessage)
import qualified Ollama.Native.Client as Ollama
import Ollama.Native.Contracts
  (chatContent, chatInput, defaultChatOptions, finalMessage, mkModel, userMessage)
import Ollama.Native.Operations (Destination (ConfiguredServer), prepareChat)
import SEC.Edgar (parseCik, renderCik)
import qualified SEC.Edgar.Client as Edgar
import SEC.Edgar.Operations
  (OperationError (UnsuccessfulStatus), TickerMatch (UniqueMatch), issuerCik, lookupTicker, prepareTickerTable)
import System.Environment (getArgs, getEnv)
import Text.Read (readMaybe)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [] -> do
      Just cik <- pure (parseCik "829224")
      unless (renderCik cik == "0000829224" && parseCik "0000829224" == Just cik)
        (fail "CIK padding or equality changed")
      unless (all ((== Nothing) . parseCik) ["", "000", "82X224", "12345678901", "１２"])
        (fail "accepted a malformed CIK")
      putStrLn "829224 -> 0000829224, padded equality and five rejections passed"
    [family, port] | Just n <- readMaybe port, n > 0 && n <= (65535 :: Int) -> do
      let origin = "http://127.0.0.1:" ++ show n
      case family of
        "ollama" -> chat origin
        "edgar" -> do
          proxy <- getEnv "https_proxy"
          unless (proxy == origin) (fail "expected the loopback TLS fixture")
          tickers
        _ -> fail "unknown fixture"
    _ -> fail "expected no arguments or a fixture name and port"

chat :: String -> IO ()
chat origin = do
  Right server <- pure (Ollama.mkServerOrigin (Text.pack origin))
  Right config <- pure (Ollama.setServer server Nothing Ollama.DenyServerAccount Ollama.localConfig)
  Just model <- pure (mkModel "fixture")
  let input = chatInput model [userMessage "Say hello"] defaultChatOptions
  result <- Ollama.withClient config $ \client ->
    Ollama.runSingle client (prepareChat ConfiguredServer input)
  case result of
    Right answer | chatContent (finalMessage answer) == "Hello!" -> putStrLn "Hello!"
    Left err | err == Ollama.ClientError (Ollama.UnexpectedStatus 429)
                    Ollama.OpenThroughHeaders (Ollama.ReceivedStatus 429) Nothing ->
      putStrLn "UnexpectedStatus 429, OpenThroughHeaders, ReceivedStatus 429"
    Left err -> fail (show err)
    _ -> fail "unexpected Chat reply"

tickers :: IO ()
tickers = do
  Right client <- Edgar.newClient "Fixture reader@example.invalid"
  result <- Edgar.execute client prepareTickerTable
  case result of
    Right table | UniqueMatch issuer <- lookupTicker "TEST" table
                , renderCik (issuerCik issuer) == "0000829224" -> putStrLn "TEST 0000829224"
    Left (Edgar.ResponseError (UnsuccessfulStatus status))
      | statusCode status == 429 && statusMessage status == "Fixture limit" ->
        putStrLn "ResponseError (UnsuccessfulStatus 429 Fixture limit)"
    Left err -> fail (show err)
    _ -> fail "unexpected issuer"
