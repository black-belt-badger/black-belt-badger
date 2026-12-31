module Reports
  ( Transport, Fault(..), Allocation(..), Portfolio(..), Run(..), RunState(..), Drift(..)
  , readPortfolio, readRun, allocationDrift, displayBps ) where

import Alpaca.Broker.Request (sandboxGet)
import Control.Monad (unless)
import Data.Aeson (Object, Value, eitherDecodeStrict', withObject, (.:), (.:?))
import Data.Aeson.Types (parseEither, Parser)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.Map.Strict as Map
import Data.Ratio ((%))
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request)

type Transport = Request -> IO (Int, ByteString)
data Fault = ReadStatus Int | Oversized | InvalidReport | WrongIdentity
           | InvalidAllocation | InvalidHoldings deriving (Eq, Show)
data Allocation = Asset Text | Cash deriving (Eq, Ord, Show)
data Portfolio = Portfolio Text [(Allocation, Rational)] deriving (Eq, Show)
data RunState = Queued | InProgress | CompletedSuccess | CompletedAdjusted | Canceled
              | CanceledMidRun | RunError | RunTimeout | UnknownRunState Text deriving (Eq, Show)
data Run = Run RunState (Maybe Int) (Maybe Int) (Maybe Int) deriving (Eq, Show)

readPortfolio :: Transport -> UUID.UUID -> IO (Either Fault Portfolio)
readPortfolio send key = report send "/v1/rebalancing/portfolios/" key $ withObject "portfolio" $ \row -> do
  ident <- row .: "id"
  state <- row .: "status"
  weights <- row .: "weights" >>= traverse parseWeight
  pure $ do
    unless (ident == key) (Left WrongIdentity)
    target <- sequence weights
    unless (sum (map snd target) == 1 && distinct target) (Left InvalidAllocation)
    pure (Portfolio state target)

parseWeight :: Value -> Parser (Either Fault (Allocation, Rational))
parseWeight = withObject "weight" $ \row -> do
  symbol <- row .: "symbol"
  tag <- row .: "type"
  percent <- row .: "percent"
  pure $ do
    key <- case (tag :: Text, symbol) of
      ("cash", Nothing) -> Right Cash
      ("asset", Just name) | not (T.null (T.strip name)) -> Right (Asset name)
      _ -> Left InvalidAllocation
    ratio <- weight percent
    pure (key, ratio)

weight :: Text -> Either Fault Rational
weight input = case T.splitOn "." input of
  [whole] -> scaled whole ""
  [whole, fraction] | not (T.null fraction) && T.length fraction <= 6 -> scaled whole fraction
  _ -> Left InvalidAllocation
  where
    scaled whole fraction
      | not (T.null whole) && T.all digit whole && T.all digit fraction && total <= 1 = Right total
      | otherwise = Left InvalidAllocation
      where total = T.foldl' (\n c -> n * 10 + toInteger (fromEnum c - fromEnum '0')) 0 (whole <> fraction)
                      % (100 * 10 ^ T.length fraction)
    digit c = c >= '0' && c <= '9'

readRun :: Transport -> UUID.UUID -> UUID.UUID -> UUID.UUID -> IO (Either Fault Run)
readRun send key account portfolio = report send "/v1/rebalancing/runs/" key $ withObject "run" $ \row -> do
  ident <- row .: "id"
  owner <- row .: "account_id"
  target <- row .: "portfolio_id"
  state <- row .: "status"
  orders <- count row "orders"
  failed <- count row "failed_orders"
  skipped <- count row "skipped_orders"
  pure $
    if (ident,owner,target) == (key,account,portfolio)
    then Right (Run (status state) orders failed skipped)
    else Left WrongIdentity
  where
    count row field = fmap (fmap (length :: [Object] -> Int)) (row .:? field)
    status "QUEUED" = Queued
    status "IN_PROGRESS" = InProgress
    status "COMPLETED_SUCCESS" = CompletedSuccess
    status "COMPLETED_ADJUSTED" = CompletedAdjusted
    status "CANCELED" = Canceled
    status "CANCELED_MID_RUN" = CanceledMidRun
    status "ERROR" = RunError
    status "TIMEOUT" = RunTimeout
    status other = UnknownRunState other

report :: Transport -> ByteString -> UUID.UUID -> (Value -> Parser (Either Fault a)) -> IO (Either Fault a)
report send prefix key parseRow = do
  (code, body) <- send (sandboxGet (prefix <> UUID.toASCIIBytes key))
  pure $ if code /= 200 then Left (ReadStatus code)
    else if BS.length body > 16384 then Left Oversized
    else case eitherDecodeStrict' body >>= parseEither parseRow of
      Right value -> value
      Left _ -> Left InvalidReport

-- Values are fictional mark-to-market cents at one observation instant.
-- Actual-only allocations remain visible with a zero target.
data Drift = Drift Allocation Rational Rational deriving (Eq, Show)

allocationDrift :: Portfolio -> [(Allocation, Integer)] -> Either Fault [Drift]
allocationDrift (Portfolio _ targets) holdings
  | total <= 0 || any ((< 0) . snd) holdings || not (distinct holdings) = Left InvalidHoldings
  | otherwise = Right
      [ Drift key target (value % total - target)
      | (key, (target,value)) <- Map.toAscList (Map.unionWith add targetMap valueMap) ]
  where
    total = sum (map snd holdings)
    targetMap = Map.fromList [(key,(target,0)) | (key,target) <- targets]
    valueMap = Map.fromList [(key,(0,value)) | (key,value) <- holdings]
    add (target,a) (other,b) = (target + other,a + b)

distinct :: [(Allocation, a)] -> Bool
distinct rows = Set.size (Set.fromList (map fst rows)) == length rows

-- UI rounding only. Ties go to the nearest even basis point.
displayBps :: Rational -> Integer
displayBps ratio = round (ratio * 10000)
