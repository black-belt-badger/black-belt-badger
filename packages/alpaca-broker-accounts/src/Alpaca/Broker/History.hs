-- | Bounded, read-only order snapshots and FILL activities for one Broker account.
module Alpaca.Broker.History
  ( OrderRow(..), FillRow(..), StateToken(..), FillKind(..), Scoped(..), HistoryError(..)
  , readOrders, readFills ) where

import Alpaca.Broker.Request (sandboxGet)
import Control.Monad (unless, when)
import Data.Aeson (FromJSON(parseJSON), eitherDecodeStrict', withObject, withText, (.:), (.:?))
import Data.ByteString (ByteString)
import qualified Data.ByteString.Char8 as BS
import Data.List (nub, sortOn)
import Data.Ord (Down(..))
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import Data.Time (UTCTime, defaultTimeLocale, formatTime)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request, setQueryString)

data StateToken = KnownState Text | UnknownState Text deriving (Eq, Show)
instance FromJSON StateToken where
  parseJSON = withText "order status" $ \s -> pure $
    if s `elem` ["new","partially_filled","filled","done_for_day","canceled","expired","replaced",
                 "pending_cancel","pending_replace","accepted","pending_new","accepted_for_bidding",
                 "stopped","rejected","suspended","calculated"] then KnownState s else UnknownState s

data FillKind = FullFill | PartialFill | UnknownFill Text deriving (Eq, Show)
instance FromJSON FillKind where
  parseJSON = withText "execution type" $ \s -> pure $ case s of
    "fill" -> FullFill
    "partial_fill" -> PartialFill
    _ -> UnknownFill s

data OrderRow = OrderRow { orderId :: UUID.UUID, clientOrderId :: Maybe Text, orderStatus :: StateToken
                         , submittedAt :: UTCTime } deriving (Eq, Show)

-- Order snapshots are normally scoped by path. Check an explicit owner when supplied.
data WireOrder = WireOrder (Maybe UUID.UUID) OrderRow
instance FromJSON WireOrder where
  parseJSON = withObject "Broker order" $ \o -> WireOrder <$> o .:? "account_id" <*>
    (OrderRow <$> o .: "id" <*> o .:? "client_order_id" <*> o .: "status" <*> o .: "submitted_at")

data FillRow = FillRow { activityId :: Text, fillOrderId :: UUID.UUID, fillKind :: FillKind
                       , executionOrderStatus :: StateToken } deriving (Eq, Show)
data WireFill = WireFill UUID.UUID FillRow
instance FromJSON WireFill where
  parseJSON = withObject "Broker fill" $ \o -> do
    tag <- o .: "activity_type"
    unless (tag == ("FILL" :: Text)) (fail "Expected FILL")
    key <- o .: "id"
    when (T.null key) (fail "Empty activity ID")
    WireFill <$> o .: "account_id" <*>
      (FillRow key <$> o .: "order_id" <*> o .: "type" <*> o .: "order_status")

data Scoped a = Scoped UUID.UUID [a] deriving (Eq, Show)
data HistoryError = ResponseStatus Int | InvalidPage | WrongAccount | AmbiguousOrderBoundary
                  | RepeatedActivity | PageBudget deriving (Eq, Show)
type Transport = Request -> IO (Int, ByteString)

-- The rehearsal uses three rows per page and at most three GETs per history read.
pageSize, maxPages :: Int
pageSize = 3
maxPages = 3

getPage :: FromJSON a => Transport -> Request -> IO (Either HistoryError [a])
getPage send request = do
  (status, body) <- send request
  pure $ if status /= 200 then Left (ResponseStatus status) else
    case eitherDecodeStrict' body of
      Right rows | length rows <= pageSize -> Right rows
      _ -> Left InvalidPage

readOrders :: Transport -> UUID.UUID -> IO (Either HistoryError (Scoped OrderRow))
readOrders send owner = fetch 1 Nothing []
  where
    route = sandboxGet ("/v1/trading/accounts/" <> UUID.toASCIIBytes owner <> "/orders")
    fetch n upper prior = do
      let query = [("status", Just "all"), ("direction", Just "desc"), ("limit", Just (BS.pack (show pageSize)))]
               ++ [("until", Just (BS.pack (formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%QZ" t))) | Just t <- [upper]]
      page <- getPage send (setQueryString query route)
      case page of
        Left err -> pure (Left err)
        Right wire | any (\(WireOrder key _) -> maybe False (/= owner) key) wire -> pure (Left WrongAccount)
        Right wire -> advance n upper prior [row | WireOrder _ row <- wire]
    advance n upper prior rows
      | times /= sortOn Down times || any (\t -> maybe False (t >=) upper) times = pure (Left InvalidPage)
      | length ids /= length (nub ids) || any changed rows = pure (Left InvalidPage)
      | length rows < pageSize = pure (Right (Scoped owner collected))
      | otherwise = case reverse (nub times) of
          _oldest : boundary : _ | n < maxPages -> fetch (n+1) (Just boundary) collected
                                | otherwise -> pure (Left PageBudget)
          _ -> pure (Left AmbiguousOrderBoundary)
      where
        times = map submittedAt rows
        ids = map orderId rows
        old = [(orderId o, o) | o <- prior]
        changed row = maybe False (/= row) (lookup (orderId row) old)
        collected = prior ++ [row | row <- rows, orderId row `notElem` map fst old]

readFills :: Transport -> UUID.UUID -> IO (Either HistoryError (Scoped FillRow))
readFills send owner = fetch 1 Nothing Set.empty []
  where
    fetch n token seen prior = do
      let query = [("account_id", Just (UUID.toASCIIBytes owner)), ("activity_types", Just "FILL"),
                   ("direction", Just "asc"), ("page_size", Just (BS.pack (show pageSize)))]
               ++ [("page_token", Just (encodeUtf8 key)) | Just key <- [token]]
      page <- getPage send (setQueryString query (sandboxGet "/v1/accounts/activities"))
      case page of
        Left err -> pure (Left err)
        Right wire | any (\(WireFill key _) -> key /= owner) wire -> pure (Left WrongAccount)
        Right wire -> do
          let rows = [row | WireFill _ row <- wire]
              keys = map activityId rows
              seen' = Set.union seen (Set.fromList keys)
              collected = prior ++ rows
          if Set.size seen' /= Set.size seen + length rows then pure (Left RepeatedActivity)
          else if length rows < pageSize then pure (Right (Scoped owner collected))
          else if n == maxPages then pure (Left PageBudget)
          else fetch (n+1) (Just (last keys)) seen' collected
