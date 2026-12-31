module Main (main) where

import Alpaca.Broker.Request (sandboxGet)
import Availability
import qualified Data.ByteString as BS
import Control.Monad (foldM, unless)
import Data.IORef (newIORef, readIORef, writeIORef)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request, host, method, path, port, queryString, redirectCount, secure)
import System.Exit (die)

step :: Ledger -> (Change, Balance) -> IO Ledger
step ledger (change, expected) = do
  next <- either (die . show) pure (apply ledger change)
  unless (balance next == expected) (die "Unexpected funding balance")
  pure next

reject :: Ledger -> Change -> Error -> IO ()
reject ledger change expected =
  case apply ledger change of
    Left actual | expected == actual -> pure ()
    _ -> die "Unexpected transition result"

data Report = WalletAccount UUID.UUID | InstantPartner

readReportStatus :: (Request -> IO Int) -> Report -> IO Int
readReportStatus send role = send (sandboxGet route)
  where
    route = case role of
      WalletAccount account -> "/v1beta/accounts/" <> UUID.toASCIIBytes account <> "/funding_wallet"
      InstantPartner -> "/v1/instant_funding/reports"

-- The script supplies a denial for each route independently of the cash model.
-- No response payload is projected and a reported denial is never retried.
denied :: BS.ByteString -> Report -> IO ()
denied expected role = do
  called <- newIORef False
  let send req
        | (method req, host req, secure req, port req, redirectCount req, path req, queryString req) ==
            ("GET", "broker-api.sandbox.alpaca.markets", True, 443, 0, expected, "") = do
              seen <- readIORef called
              unless (seen == False) (die "Unexpected extra funding entitlement GET")
              writeIORef called True
              pure 403
        | otherwise = die "Unexpected funding entitlement request"
  code <- readReportStatus send role
  seen <- readIORef called
  unless (seen && code == 403) (die "Expected distinct funding read denial")

main :: IO ()
main = do
  denied "/v1beta/accounts/00000000-0000-0000-0000-000000000030/funding_wallet"
    (WalletAccount (UUID.fromWords 0 0 0 48))
  denied "/v1/instant_funding/reports" InstantPartner
  pending <- step empty (WalletPending "shared" 10003, Balance 0 0 0)
  funded <- step pending (WalletComplete "shared", Balance 10003 0 10003)
  reject funded (WalletFailed "shared") InvalidTransition
  -- Identical references intentionally coexist in the two products.
  provisioned <- step funded (InstantCredit "shared" 9007199254740993,
    Balance 10003 9007199254740993 9007199254750996)
  reject provisioned (WalletComplete "shared") InvalidTransition
  reject provisioned (InstantCredit "shared" 1) DuplicateReference
  reject provisioned (WalletPending "shared" 1) DuplicateReference
  settled <- step provisioned (InstantSettle "shared", Balance 9007199254750996 0 9007199254750996)
  reject settled (InstantSettle "shared") InvalidTransition
  reject settled (InstantCancel "shared") InvalidTransition
  corrected <- step settled (WalletAdjustment "shared", Balance 9007199254740993 0 9007199254740993)
  reject corrected (WalletAdjustment "shared") InvalidTransition
  reject corrected (WalletPending "shared" 1) DuplicateReference

  canceled <- step provisioned (InstantCancel "shared", Balance 10003 0 10003)
  reject canceled (InstantSettle "shared") InvalidTransition
  reject canceled (InstantCancel "shared") InvalidTransition
  reject canceled (InstantCredit "shared" 1) DuplicateReference

  failed <- foldM step empty
    [(WalletPending "failed" 5, Balance 0 0 0),
     (WalletFailed "failed", Balance 0 0 0)]
  reject failed (WalletComplete "failed") InvalidTransition
  reject empty (InstantCredit "zero" 0) NonPositiveCredit
  reject empty (WalletPending "negative" (-1)) NonPositiveCredit
  reject empty (InstantSettle "missing") InvalidTransition
  putStrLn "Verified wallet and instant funding: independent credits, settlement and reversals"
