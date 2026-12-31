module Main (main) where

import Availability
import Control.Monad (foldM, unless)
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

main :: IO ()
main = do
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
