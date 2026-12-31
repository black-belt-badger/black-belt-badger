-- Local USD fixture model. Events are normalized observations, not API payloads.
module Availability
  ( Change(..), Error(..), Ledger, Balance(..), empty, apply, balance ) where

import qualified Data.Map.Strict as Map
import Data.Text (Text)

data Change
  = WalletPending Text Integer
  | WalletComplete Text
  | WalletFailed Text
  | WalletAdjustment Text
  | InstantCredit Text Integer
  | InstantSettle Text
  | InstantCancel Text

data Error = NonPositiveCredit | DuplicateReference | InvalidTransition deriving (Eq, Show)
data Wallet = Pending Integer | Complete Integer | Failed | Adjusted
data Instant = Provisional Integer | Settled Integer | Canceled
data Ledger = Ledger (Map.Map Text Wallet) (Map.Map Text Instant)

data Balance = Balance
  { settledCash :: Integer
  , provisionalCredit :: Integer
  , fundingBuyingPower :: Integer
  } deriving (Eq, Show)

empty :: Ledger
empty = Ledger Map.empty Map.empty

apply :: Ledger -> Change -> Either Error Ledger
apply (Ledger wallets instant) change = case change of
  WalletPending key cents ->
    flip Ledger instant <$> insert key cents Pending wallets
  WalletComplete key -> case Map.lookup key wallets of
    Just (Pending cents) -> Right (Ledger (Map.insert key (Complete cents) wallets) instant)
    _ -> Left InvalidTransition
  WalletFailed key -> case Map.lookup key wallets of
    Just (Pending _) -> Right (Ledger (Map.insert key Failed wallets) instant)
    _ -> Left InvalidTransition
  -- A separate fictional ledger correction. The wallet's Complete wire status
  -- remains terminal. Adjusted is a local contribution marker.
  WalletAdjustment key -> case Map.lookup key wallets of
    Just (Complete _) -> Right (Ledger (Map.insert key Adjusted wallets) instant)
    _ -> Left InvalidTransition
  InstantCredit key cents ->
    Ledger wallets <$> insert key cents Provisional instant
  InstantSettle key -> case Map.lookup key instant of
    Just (Provisional cents) -> Right (Ledger wallets (Map.insert key (Settled cents) instant))
    _ -> Left InvalidTransition
  InstantCancel key -> case Map.lookup key instant of
    Just (Provisional _) -> Right (Ledger wallets (Map.insert key Canceled instant))
    _ -> Left InvalidTransition
  where
    insert key cents phase records
      | cents <= 0 = Left NonPositiveCredit
      | Map.member key records = Left DuplicateReference
      | otherwise = Right (Map.insert key (phase cents) records)

balance :: Ledger -> Balance
balance (Ledger wallets instant) =
  let cash = sum [cents | Complete cents <- Map.elems wallets]
           + sum [cents | Settled cents <- Map.elems instant]
      provisional = sum [cents | Provisional cents <- Map.elems instant]
  in Balance cash provisional (cash + provisional)
