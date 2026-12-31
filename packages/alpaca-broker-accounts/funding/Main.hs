module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString as BS
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Text (Text)
import qualified Data.UUID.Types as UUID
import Funding
import Network.HTTP.Client (host, method, path, port, queryString, redirectCount, secure)
import Network.HTTP.Types.URI (Query, parseQuery)
import System.Exit (die)

uuid :: Int -> UUID.UUID
uuid n = UUID.fromWords 0 0 0 (fromIntegral n)

owner, firm :: UUID.UUID
owner = uuid 41
firm = uuid 42

transfer :: Int -> Text -> Text -> Text -> Value
transfer key direction status amount = object ["id" .= uuid key, "account_id" .= owner,
  "amount" .= amount, "direction" .= direction, "status" .= status]

journal :: UUID.UUID -> UUID.UUID -> Text -> Text -> Value
journal from to status currency = object ["id" .= uuid 1, "from_account" .= from, "to_account" .= to,
  "entry_type" .= ("JNLC" :: Text), "currency" .= currency, "net_amount" .= ("90071992547409.93" :: Text),
  "status" .= status]

type Exchange = (BS.ByteString, Query, Int, [Value])

transfers :: Int -> [Value] -> Exchange
transfers status rows = ("/v1/accounts/00000000-0000-0000-0000-000000000029/transfers",
                         [("limit",Just "10"),("offset",Just "0")],status,rows)

journals :: BS.ByteString -> [Value] -> Exchange
journals field rows = ("/v1/journals",[("entry_type",Just "JNLC"),
  (field,Just (UUID.toASCIIBytes owner)),("limit",Just "10")],200,rows)

run :: [Exchange] -> IO (Either Fault [(Key, Posting)])
run exchanges = do
  queue <- newIORef exchanges
  let send req = do
        pending <- readIORef queue
        case pending of
          [] -> die "Unexpected extra funding GET"
          ((route, query, status, rows):rest) -> do
            check "Funding request mismatch"
              ("GET", "broker-api.sandbox.alpaca.markets", True, 443, 0, route, query)
              (method req, host req, secure req, port req, redirectCount req, path req, parseQuery (queryString req))
            writeIORef queue rest
            pure (status, LBS.toStrict (encode rows))
  result <- readFunding send owner
  readIORef queue >>= check "Unconsumed funding GET" []
  pure result

check :: Eq a => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected) (die label)

main :: IO ()
main = do
  let deposit state = transfer 1 "INCOMING" state "100.03"
      withdrawal = transfer 2 "OUTGOING" "COMPLETE" "12.5"
      posted = journal firm owner "executed" "USD"
      corrected = journal firm owner "correct" "USD"
      t1 = Transfer (uuid 1)
      t2 = Transfer (uuid 2)
      j1 = Journal (uuid 1)
      readRows rows credits debits =
        run [transfers 200 rows, journals "to_account" credits, journals "from_account" debits]
      snapshot label wire ledger total =
        wire >>= check label (Right total) . (>>= flip reconcile ledger)
      debit = (t2, Posting Settled (-1250))
  snapshot "Empty history" (readRows [] [] []) [] 0
  snapshot "Pending deposit" (readRows [deposit "PENDING", withdrawal] [] [])
    [(t1, Posting Pending 10003), debit] (-1250)
  snapshot "Settled deposit and incoming journal" (readRows [deposit "COMPLETE", withdrawal] [posted] [])
    [(t1, Posting Settled 10003), debit, (j1, Posting Settled 9007199254740993)] 9007199254749746
  snapshot "Returned deposit and corrected journal" (readRows [deposit "RETURNED", withdrawal] [corrected] [])
    [(t1, Posting Returned 10003), debit, (j1, Posting Reversed 9007199254740993)] (-1250)
  snapshot "Outgoing journal" (readRows [] [] [journal owner firm "executed" "USD"])
    [(j1, Posting Settled (-9007199254740993))] (-9007199254740993)
  run [transfers 403 []] >>= check "Denial without further GETs" (Left (ReadStatus 403))
  run [transfers 200 [transfer 1 "INCOMING" "COMPLETE" "1.001"]] >>= check "Fractional cent" (Left InvalidAmount)
  run [transfers 200 [deposit "FUTURE"]] >>= check "Unknown transfer state" (Left UnknownStatus)
  run [transfers 200 (replicate 10 withdrawal)] >>= check "Truncated history" (Left IncompleteHistory)
  run [transfers 200 [], journals "to_account" [journal firm owner "executed" "JPY"]]
    >>= check "Foreign currency" (Left UnsupportedCurrency)
  run [transfers 200 [], journals "to_account" [journal firm owner "activity_created" "USD"]]
    >>= check "JNLC v2 status requires separate settlement evidence" (Left UnknownStatus)
  run [transfers 200 [], journals "to_account" [journal owner firm "executed" "USD"]]
    >>= check "Mismatched journal scope" (Left WrongAccount)
  check "Equal totals with wrong amounts" (Left LedgerMismatch)
    (reconcile [(t1,Posting Settled 3),(t2,Posting Settled (-2))]
               [(t1,Posting Settled 4),(t2,Posting Settled (-3))])
  check "Duplicate source ID" (Left DuplicateRecord) (reconcile [debit,debit] [debit])
  putStrLn "Verified funding history: exact USD cents, pending, settled, returned and reversed"
