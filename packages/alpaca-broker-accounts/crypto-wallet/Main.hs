module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Text (Text)
import Data.Time (UTCTime(..), fromGregorian)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (host, method, path, port, queryString, redirectCount, secure)
import System.Exit (die)
import WalletHistory

account :: UUID.UUID
account = UUID.fromWords 0 0 0 43

walletPath :: BS.ByteString
walletPath = "/v1/accounts/00000000-0000-0000-0000-00000000002b/wallets"

check :: Eq a => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected) (die label)

script :: BS.ByteString -> Int -> [Value] -> (Transport -> IO a) -> IO a
script route status rows run = do
  called <- newIORef False
  result <- run $ \req -> do
    readIORef called >>= check "Unexpected extra wallet GET" False
    writeIORef called True
    check "Unexpected wallet request (including query)"
      ("GET", "broker-api.sandbox.alpaca.markets", True, 443, 0, route, "")
      (method req, host req, secure req, port req, redirectCount req, path req, queryString req)
    pure (status, LBS.toStrict (encode rows))
  readIORef called >>= check "Missing wallet GET" True
  pure result

wallet :: Text -> Text -> Value
wallet network address = object ["chain" .= network, "address" .= address,
  "created_at" .= ("2026-01-02T00:00:00Z" :: Text)]

transfer :: Int -> Text -> Text -> Text -> Text -> Text -> Value
transfer n network asset side status amount = object ["id" .= key n, "chain" .= network,
  "asset" .= asset, "direction" .= side, "status" .= status, "amount" .= amount]

key :: Int -> UUID.UUID
key n = UUID.fromWords 0 0 0 (fromIntegral n)

main :: IO ()
main = do
  let wallets status rows = script walletPath status rows (flip readWallets account)
      history status rows = script (walletPath <> "/transfers") status rows (flip readTransfers account)
      date = UTCTime (fromGregorian 2026 1 2) 0
      incoming state = transfer 1 "ETH" "USDC" "INCOMING" state "0.000001"
      outgoing state = transfer 2 "SOL" "USDC" "OUTGOING" state "9007199254.740993"
  wallets 200 [] >>= check "Empty wallet listing" (Right [])
  wallets 200 [wallet "ETH" "synthetic:ethereum", wallet "SOL" "synthetic:solana"] >>=
    check "Existing addresses and absent asset metadata"
      (Right [Wallet Ethereum "synthetic:ethereum" Nothing date, Wallet Solana "synthetic:solana" Nothing date])
  wallets 200 [wallet "FUTURE" "synthetic:unsupported"] >>=
    check "Unsupported wallet chain" (Left (UnsupportedChain "FUTURE"))
  history 200 [] >>= check "Empty history" (Right [])
  history 200 [incoming "PROCESSING", outgoing "PROCESSING"] >>=
    check "Initial processing" (Right [Transfer (key 1) Ethereum Incoming Processing 1,
                                       Transfer (key 2) Solana Outgoing Processing 9007199254740993])
  history 200 [incoming "COMPLETE", outgoing "FAILED"] >>=
    check "Completion and failure remain distinct"
      (Right [Transfer (key 1) Ethereum Incoming Complete 1,
              Transfer (key 2) Solana Outgoing Failed 9007199254740993])
  history 200 [incoming "FUTURE_STATUS"] >>=
    check "Unknown status preserved" (Right [Transfer (key 1) Ethereum Incoming (UnrecognizedStatus "FUTURE_STATUS") 1])
  history 200 [transfer 1 "FUTURE" "USDC" "INCOMING" "PROCESSING" "1"] >>=
    check "Unsupported transfer chain" (Left (UnsupportedChain "FUTURE"))
  history 200 [transfer 1 "ETH" "OTHER" "INCOMING" "PROCESSING" "1"] >>=
    check "Unsupported asset" (Left (UnsupportedAsset "OTHER"))
  mapM_ (\amount -> history 200 [transfer 1 "ETH" "USDC" "INCOMING" "COMPLETE" amount] >>=
          check "Invalid precision or decimal syntax" (Left InvalidAmount)) ["0.0000001", "1e-6", "-1", "0", "1."]
  wallets 403 [] >>= check "Denied wallet listing" (Left (ReadStatus 403))
  history 403 [] >>= check "Denied history" (Left (ReadStatus 403))
  putStrLn "Verified crypto wallet history: query-free reads, chain checks, exact USDC units and failed transfers"
