module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Ratio ((%))
import Data.Text (Text)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (host, method, path, port, queryString, redirectCount, secure)
import Reports
import System.Exit (die)

uuid :: Int -> UUID.UUID
uuid = UUID.fromWords 0 0 0 . fromIntegral

portfolio, account, runId :: UUID.UUID
portfolio = uuid 44
account = uuid 45
runId = uuid 46

script :: BS.ByteString -> Int -> Value -> (Transport -> IO a) -> IO a
script route code body run = do
  used <- newIORef False
  result <- run $ \req -> do
    readIORef used >>= check "Unexpected extra report GET" False
    writeIORef used True
    check "Report request" ("GET", "broker-api.sandbox.alpaca.markets", True, 443, 0, route, "")
      (method req, host req, secure req, port req, redirectCount req, path req, queryString req)
    pure (code, LBS.toStrict (encode body))
  readIORef used >>= check "Missing report GET" True
  pure result

check :: Eq a => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected) (die label)

asset :: Text -> Text -> Value
asset symbol percent = object ["type" .= ("asset" :: Text), "symbol" .= symbol, "percent" .= percent]

cash :: Text -> Value
cash percent = object ["type" .= ("cash" :: Text), "symbol" .= (Nothing :: Maybe Text), "percent" .= percent]

portfolioReport :: [Value] -> IO (Either Fault Portfolio)
portfolioReport rows = script "/v1/rebalancing/portfolios/00000000-0000-0000-0000-00000000002c" 200
  (object ["id" .= portfolio, "status" .= ("active" :: Text), "weights" .= rows]) (flip readPortfolio portfolio)

runReport :: UUID.UUID -> Text -> Maybe [Value] -> Value
runReport owner state detail = object $
  ["id" .= runId, "account_id" .= owner, "portfolio_id" .= portfolio, "status" .= state]
  ++ maybe [] (\orders -> ["orders" .= orders,
                      "failed_orders" .= ([] :: [Value]),
                      "skipped_orders" .= [object ["symbol" .= ("FIX-B" :: Text), "reason" .= ("fixture" :: Text)]]]) detail

main :: IO ()
main = do
  let a = Asset "FIX-A"
      b = Asset "FIX-B"
      target = Portfolio "active" [(a,1%2),(b,1%3 + 1%1500000),(Cash,83333%500000)]
      weightRows = [asset "FIX-A" "50", asset "FIX-B" "33.3334", cash "16.6666"]
      run status body = script "/v1/rebalancing/runs/00000000-0000-0000-0000-00000000002e" status body
                         (\send -> readRun send runId account portfolio)
  parsed <- portfolioReport weightRows
  check "Exact target weights" (Right target) parsed
  model <- either (die . show) pure parsed
  portfolioReport [asset "FIX-A" "33.3333", asset "FIX-B" "33.3333", cash "33.3333"] >>=
    check "Rounding must not rescue invalid total" (Left InvalidAllocation)
  portfolioReport [asset "FIX-A" "50", asset "FIX-A" "50"] >>=
    check "Duplicate target" (Left InvalidAllocation)
  portfolioReport [asset "FIX-A" "100.000001"] >>= check "Overweight target" (Left InvalidAllocation)

  let drift holdings = allocationDrift model holdings
      after = [(a,44),(b,31),(Cash,25)]
  check "Pre-run drift" (Right [Drift a (1%2) (-1%10), Drift b (166667%500000) (-16667%500000),
                              Drift Cash (83333%500000) (66667%500000)])
    (drift [(a,40),(b,30),(Cash,30)])
  check "Post-run residual drift" (Right [Drift a (1%2) (-3%50), Drift b (166667%500000) (-11667%500000),
                                         Drift Cash (83333%500000) (41667%500000)]) (drift after)
  check "Actual-only holding remains visible" (Right [Drift a (1%2) (-1%2),
    Drift b (166667%500000) (-166667%500000), Drift (Asset "FIX-Z") 0 1,
    Drift Cash (83333%500000) (-83333%500000)]) (drift [(Asset "FIX-Z",100)])
  check "Zero equity" (Left InvalidHoldings) (drift [])
  check "Display rounding including signed ties" [3333, 0, 2, -2]
    (map displayBps [1%3,1%20000,3%20000,-3%20000])

  run 200 (runReport account "QUEUED" Nothing) >>= check "Queued" (Right (Run Queued Nothing Nothing Nothing))
  run 200 (runReport account "IN_PROGRESS" Nothing) >>= check "In progress" (Right (Run InProgress Nothing Nothing Nothing))
  let orders = [object ["id" .= uuid n, "symbol" .= ("FIX-A" :: Text), "status" .= ("partially_filled" :: Text)]
               | n <- [1000..1255]]
      detailed = runReport account "COMPLETED_ADJUSTED" (Just orders)
  check "Detailed report exceeds former size cap" True (LBS.length (encode detailed) > 16384)
  run 200 detailed >>=
    check "Adjusted completion retains details" (Right (Run CompletedAdjusted (Just 256) (Just 0) (Just 1)))
  run 200 (runReport account "COMPLETED_SUCCESS" Nothing) >>=
    check "Success is distinct" (Right (Run CompletedSuccess Nothing Nothing Nothing))
  run 200 (runReport account "FUTURE" Nothing) >>=
    check "Preserve unknown status" (Right (Run (UnknownRunState "FUTURE") Nothing Nothing Nothing))
  run 200 (runReport portfolio "COMPLETED_ADJUSTED" (Just orders)) >>= check "Foreign account report" (Left WrongIdentity)
  run 403 (object []) >>= check "Denied report stops after one GET" (Left (ReadStatus 403))
  putStrLn "Verified rebalancing reports: exact target totals, display rounding and adjusted completion"
