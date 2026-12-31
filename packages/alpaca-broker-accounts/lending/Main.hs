module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Ratio ((%))
import Data.Text (Text)
import Data.Time (Day, fromGregorian)
import qualified Data.UUID.Types as UUID
import Lending
import Network.HTTP.Client (host, method, path, port, queryString, redirectCount, secure)
import System.Exit (die)

account :: UUID.UUID
account = UUID.fromWords 0 0 0 46

type Exchange = (BS.ByteString, BS.ByteString, Int, Value)

script :: [Exchange] -> (Transport -> IO a) -> IO a
script exchanges run = do
  queue <- newIORef exchanges
  result <- run $ \req -> do
    pending <- readIORef queue
    case pending of
      [] -> die "Unexpected extra FPSL GET"
      (route,query,code,body):rest -> do
        check "FPSL report request" ("GET", "broker-api.sandbox.alpaca.markets", True, 443, 0, route, query)
          (method req, host req, secure req, port req, redirectCount req, path req, queryString req)
        writeIORef queue rest
        pure (code, LBS.toStrict (encode body))
  readIORef queue >>= check "Unconsumed FPSL GET" []
  pure result

check :: Eq a => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected) (die label)

day :: Int -> Day
day = fromGregorian 2026 1

split :: Text -> Text -> Value
split customer partner = object ["customer" .= customer, "partner" .= partner]

loan :: UUID.UUID -> Int -> Maybe Value -> Value
loan owner n interest = object $
  ["account_id" .= owner, "date" .= day n, "symbol" .= ("FIX" :: Text)] ++
  ["interest" .= amount | Just amount <- [interest]]

loans :: [Value] -> Maybe Text -> Exchange
loans rows token = ("/v1/fpsl/loans", "?account_id=00000000-0000-0000-0000-00000000002e&start=2026-01-02&end=2026-01-05",
                    200, object ["loans" .= rows, "next_page_token" .= token])

totals :: Text -> Text -> Text -> Exchange
totals owner customer partner =
  ("/v1/fpsl/analytics/00000000-0000-0000-0000-00000000002e/loans", "?start=2026-01-02&end=2026-01-05", 200,
   object ["account_number" .= owner, "interest" .= split customer partner,
           "total_lending_activities" .= (2 :: Int), "in_progress_lending_activities" .= (0 :: Int)])

main :: IO ()
main = do
  let snapshot state = object $ ["id" .= account] ++
        ["fpsl" .= object ["US" .= object ["status" .= value]] | Just value <- [state :: Maybe Text]]
      status body = script [("/v1/accounts/00000000-0000-0000-0000-00000000002e", "", 200, body)]
                           (flip readStatus account)
  status (snapshot Nothing) >>= check "Absent lending evidence" (Right Unreported)
  status (snapshot (Just "ACTIVE")) >>= check "Reported active" (Right Active)
  status (snapshot (Just "INACTIVE")) >>= check "Reported inactive" (Right Inactive)
  status (snapshot (Just "NEW")) >>= check "Unknown lending status" (Right (Unrecognized "NEW"))
  status (object ["id" .= UUID.nil]) >>= check "Wrong account status" (Left WrongAccount)

  script [("/v1/accounts/00000000-0000-0000-0000-00000000002e", "", 403, object [])]
    (flip readStatus account) >>= check "Fully disclosed status read denial" (Left (ReadStatus 403))
  let subaccount = UUID.fromWords 0 0 0 48
  script [("/v1/accounts/00000000-0000-0000-0000-000000000030", "", 403, object [])]
    (flip readStatus subaccount) >>= check "OmniSub customer status read denial" (Left (ReadStatus 403))

  let mainAccount = UUID.fromWords 0 0 0 49
      mainLoanQuery = "?account_id=00000000-0000-0000-0000-000000000031&start=2026-01-02&end=2026-01-05"
  script [("/v1/fpsl/loans", mainLoanQuery, 403, object [])]
    (\send -> reconcile send mainAccount "fixture-main" (day 2) (day 5)) >>=
      check "OmniSub main oversight read denial" (Left (ReadStatus 403))

  let first = loan account 2 (Just (split "0.001" "1.101"))
      lastDay = loan account 4 (Just (split "0.009" "0.019"))
      adjusted = loan account 4 (Just (split "-0.0005" "0.019"))
      page = loans [first,lastDay] Nothing
      readRange exchanges = script exchanges (\send -> reconcile send account "fixture-account" (day 2) (day 5))
  readRange [page, totals "fixture-account" "0.0100" "1.12"] >>=
    check "Exact independent accrual totals" (Right (Interest (1%100) (28%25)))
  readRange [loans [first,adjusted] Nothing, totals "fixture-account" "0.0005" "1.120"] >>=
    check "Corrected accrual replaces prior snapshot" (Right (Interest (1%2000) (28%25)))
  readRange [page, totals "fixture-account" "0.010" "1.13"] >>= check "Partner discrepancy" (Left AccrualMismatch)
  readRange [page, totals "wrong-account" "0.01" "1.12"] >>= check "Wrong analytics account" (Left WrongAccount)
  readRange [loans [first,first] Nothing] >>= check "Duplicate dated loan" (Left RepeatedLoan)
  readRange [loans [first] (Just "fixture-next")] >>= check "Unconsumed next page" (Left IncompletePage)
  readRange [loans [loan account 3 Nothing] Nothing] >>= check "Uncalculated interest" (Left InterestPending)
  readRange [loans [loan account 5 (Just (split "0.01" "1"))] Nothing] >>= check "Exclusive end" (Left OutOfRange)
  readRange [loans [loan UUID.nil 3 (Just (split "0.01" "1"))] Nothing] >>= check "Wrong loan account" (Left WrongAccount)
  putStrLn "Verified FPSL reports: observed eligibility changes and exact synthetic accrual reconciliation"
