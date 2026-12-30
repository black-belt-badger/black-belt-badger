module Main (main) where

import Alpaca.Broker.History
import Control.Monad (unless)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request, host, method, path, port, queryString, redirectCount, secure)
import Network.HTTP.Types.URI (Query, parseQuery)
import System.Exit (die)

uuid :: Int -> UUID.UUID
uuid n = UUID.fromWords 0 0 0 (fromIntegral n)

accountA, accountB :: UUID.UUID
accountA = uuid 38
accountB = uuid 39

time :: Int -> Text
time n = "2026-01-01T00:00:0" <> T.pack (show n) <> "Z"

clientLabel :: Int -> Text
clientLabel n | n == 101 || n == 201 = "same-client-label"
              | otherwise = "client-" <> T.pack (show n)

order :: Int -> Text -> Int -> Value
order n status second = object ["id" .= uuid n, "symbol" .= ("FIX" :: Text), "client_order_id" .= clientLabel n,
                                "status" .= status, "submitted_at" .= time second]

fill :: UUID.UUID -> Text -> Int -> Text -> Text -> Value
fill owner key n kind status = object
  ["account_id" .= owner, "id" .= key, "order_id" .= uuid n, "type" .= kind,
   "activity_type" .= ("FILL" :: Text), "order_status" .= status]

type Exchange = (BS.ByteString, Query, [Value])
type Transport = Request -> IO (Int, BS.ByteString)

script :: [Exchange] -> (Transport -> IO a) -> IO a
script exchanges run = do
  remaining <- newIORef exchanges
  let send req = do
        pending <- readIORef remaining
        case pending of
          [] -> die "Unexpected extra history GET"
          ((route, query, rows):rest) -> do
            check "request" ("GET", True, "broker-api.sandbox.alpaca.markets", 443, 0, route, query)
              (method req, secure req, host req, port req, redirectCount req, path req, parseQuery (queryString req))
            writeIORef remaining rest
            pure (200, LBS.toStrict (encode rows))
  result <- run send
  readIORef remaining >>= check "unconsumed exchanges" []
  pure result

check :: (Eq a, Show a) => String -> a -> a -> IO ()
check label expected actual = unless (actual == expected)
  (die (label ++ " expected " ++ show expected ++ ", got " ++ show actual))

ordersPage :: UUID.UUID -> Maybe Text -> [Value] -> Exchange
ordersPage owner before rows =
  ("/v1/trading/accounts/" <> UUID.toASCIIBytes owner <> "/orders",
   [("status", Just "all"), ("direction", Just "desc"), ("limit", Just "3")] ++
   [("until", Just (encodeUtf8 t)) | Just t <- [before]], rows)

fillsPage :: UUID.UUID -> Maybe Text -> [Value] -> Exchange
fillsPage owner token rows =
  ("/v1/accounts/activities",
   [("account_id", Just (UUID.toASCIIBytes owner)), ("activity_types", Just "FILL"),
    ("direction", Just "asc"), ("page_size", Just "3")] ++
   [("page_token", Just (encodeUtf8 k)) | Just k <- [token]], rows)

main :: IO ()
main = do
  let orderRead owner send = readOrders send owner
      fillRead owner send = readFills send owner
      shared = order 103 "filled" 2
      compact (Scoped owner rows) = (owner, [(orderId o, clientOrderId o, orderStatus o) | o <- rows])
      expected n s = (uuid n, Just (clientLabel n), s)
  a <- script [ordersPage accountA Nothing [order 101 "filled" 4, order 102 "filled" 3, shared],
               ordersPage accountA (Just (time 3)) [shared, order 104 "Future_Order" 2]] (orderRead accountA)
  check "A ordered IDs, client references and statuses"
    (Right (accountA,[expected 101 (KnownState "filled"),expected 102 (KnownState "filled"),
                      expected 103 (KnownState "filled"),expected 104 (UnknownState "Future_Order")])) (compact <$> a)
  b <- script [ordersPage accountB Nothing [order 201 "partially_filled" 1]] (orderRead accountB)
  check "B orders" (Right (accountB,[expected 201 (KnownState "partially_filled")])) (compact <$> b)
  putStrLn "Orders: A used two GETs with boundary overlap; B used one; isolated order IDs and unknown status verified"

  let key = "20260101000000000::synthetic+boundary"
      partial = fill accountA "activity-A1" 101 "partial_fill" "partially_filled"
      full = fill accountA "activity-A2" 101 "fill" "filled"
      boundary = fill accountA key 103 "fill" "filled"
      future = fill accountA "activity-A4" 104 "future-execution" "Future_Order"
      first = fillsPage accountA Nothing [partial, full, boundary]
  fa <- script [first, fillsPage accountA (Just key) [future]] (fillRead accountA)
  check "A executions and order references" (Right (Scoped accountA
    [FillRow "activity-A1" (uuid 101) PartialFill (KnownState "partially_filled"),
     FillRow "activity-A2" (uuid 101) FullFill (KnownState "filled"),
     FillRow key (uuid 103) FullFill (KnownState "filled"),
     FillRow "activity-A4" (uuid 104) (UnknownFill "future-execution") (UnknownState "Future_Order")])) fa
  let other = fill accountB "activity-B1" 201 "partial_fill" "partially_filled"
  fb <- script [fillsPage accountB Nothing [other]] (fillRead accountB)
  check "B executions" (Right (Scoped accountB
    [FillRow "activity-B1" (uuid 201) PartialFill (KnownState "partially_filled")])) fb
  putStrLn "Fills: A used two GETs with an opaque cursor; B used one; partial, full and unknown execution types verified"

  script [first, fillsPage accountA (Just key) [other]] (fillRead accountA) >>= check "foreign fill" (Left WrongAccount)
  script [first, fillsPage accountA (Just key) [boundary]] (fillRead accountA) >>= check "repeat fill" (Left RepeatedActivity)
  script [ordersPage accountA Nothing [order n "new" 1 | n <- [1..3]]] (orderRead accountA)
    >>= check "saturated timestamp" (Left AmbiguousOrderBoundary)
  let foreignOrder = object ["account_id" .= accountB, "symbol" .= ("FIX" :: Text), "id" .= uuid 201, "status" .= ("new" :: Text),
                             "submitted_at" .= time 1, "client_order_id" .= ("B-order" :: Text)]
  script [ordersPage accountA Nothing [foreignOrder]] (orderRead accountA) >>= check "foreign order" (Left WrongAccount)
  script [ordersPage accountA Nothing []] (orderRead accountA) >>= check "empty orders" (Right (Scoped accountA []))
  let unlabeled n status = object ["id" .= uuid n, "symbol" .= ("FIX" :: Text),
                                    "status" .= (status :: Text), "submitted_at" .= time 1]
  sparse <- script [ordersPage accountA Nothing [unlabeled 105 "pending_review", unlabeled 106 "held"]] (orderRead accountA)
  check "optional client labels and Trading-only status tokens"
    (Right (accountA, [(uuid 105, Nothing, UnknownState "pending_review"), (uuid 106, Nothing, UnknownState "held")]))
    (compact <$> sparse)
  let orderBatch seconds = [order n "new" n | n <- seconds]
  script [ordersPage accountA Nothing (orderBatch [8,7,6]),
          ordersPage accountA (Just (time 7)) (orderBatch [6,5,4]),
          ordersPage accountA (Just (time 5)) (orderBatch [4,3,2])] (orderRead accountA)
    >>= check "order page budget" (Left PageBudget)
  putStrLn "Verified absent client labels, Trading-only status tokens and the independent order page budget"
  let fillBatch start = [fill accountA (T.pack (show n)) 101 "partial_fill" "partially_filled" | n <- [start..start+2 :: Int]]
  script [fillsPage accountA token (fillBatch n) | (token,n) <- [(Nothing,1),(Just "3",4),(Just "6",7)]]
    (fillRead accountA) >>= check "fill page budget" (Left PageBudget)
  putStrLn "Guards: foreign account rows, repeated activity, saturated timestamp, empty orders and page budget verified"
