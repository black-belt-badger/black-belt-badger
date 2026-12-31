module Lending
  ( Transport, LendingStatus(..), Interest(..), Fault(..), readStatus, reconcile ) where

import Alpaca.Broker.Request (sandboxGet)
import Control.Monad (unless)
import Data.Aeson (FromJSON(parseJSON), Value, eitherDecodeStrict', withObject, withText, (.:), (.:?))
import Data.Aeson.Types (parseEither, Parser)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as B8
import Data.Ratio ((%))
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time (Day)
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request, setQueryString)

type Transport = Request -> IO (Int, ByteString)
data LendingStatus = Unreported | Active | Inactive | Unrecognized Text deriving (Eq, Show)
data Interest = Interest Rational Rational deriving (Eq, Show)
data Fault = ReadStatus Int | InvalidResponse | WrongAccount | InvalidRange | OutOfRange
           | RepeatedLoan | IncompletePage | InterestPending | AccrualMismatch deriving (Eq, Show)

instance FromJSON Interest where
  parseJSON = withObject "FPSL interest" $ \row -> Interest
    <$> (row .: "customer" >>= decimal) <*> (row .: "partner" >>= decimal)

-- Read the current API's decimal strings as exact ratios, including corrections.
decimal :: Value -> Parser Rational
decimal = withText "exact decimal" $ \text ->
  let (sign, digits) = case T.stripPrefix "-" text of
        Just magnitude -> (-1, magnitude)
        Nothing -> (1, text)
      ascii c = c >= '0' && c <= '9'
      parse whole fraction
        | not (T.null whole) && T.all ascii whole && T.all ascii fraction =
            let n = T.foldl' (\total c -> total * 10 + toInteger (fromEnum c - fromEnum '0')) 0 (whole <> fraction)
            in pure ((sign * n) % (10 ^ T.length fraction))
        | otherwise = fail "Invalid decimal"
  in case T.splitOn "." digits of
    [whole] -> parse whole ""
    [whole, fraction] | not (T.null fraction) -> parse whole fraction
    _ -> fail "Invalid decimal"

readStatus :: Transport -> UUID.UUID -> IO (Either Fault LendingStatus)
readStatus send owner = get send (sandboxGet ("/v1/accounts/" <> UUID.toASCIIBytes owner)) $
  withObject "account" $ \row -> do
    key <- row .: "id"
    fpsl <- row .:? "fpsl"
    market <- maybe (pure Nothing) (.:? "US") fpsl
    state <- traverse (.: "status") market
    pure $ if key /= owner then Left WrongAccount else Right $ case state of
      Nothing -> Unreported
      Just "ACTIVE" -> Active
      Just "INACTIVE" -> Inactive
      Just other -> Unrecognized other

data Loan = Loan UUID.UUID Day Text (Maybe Interest)
instance FromJSON Loan where
  parseJSON = withObject "daily loan" $ \row -> Loan
    <$> row .: "account_id" <*> row .: "date" <*> row .: "symbol" <*> row .:? "interest"

-- Reconcile a single complete scripted page and independently reported totals.
-- The account number is expected fixture context, separate from the URL UUID.
reconcile :: Transport -> UUID.UUID -> Text -> Day -> Day -> IO (Either Fault Interest)
reconcile send owner number start end
  | start >= end = pure (Left InvalidRange)
  | otherwise = do
      daily <- get send loanRequest loans
      case daily of
        Left err -> pure (Left err)
        Right total -> do
          aggregate <- get send totalsRequest $ withObject "analytics" $ \row -> do
            account <- row .: "account_number"
            interest <- row .: "interest"
            pure $ if account /= number then Left WrongAccount
                   else if interest /= total then Left AccrualMismatch
                   else Right total
          pure aggregate
  where
    dates = [("start", Just (B8.pack (show start))), ("end", Just (B8.pack (show end)))]
    loanRequest = setQueryString (("account_id", Just (UUID.toASCIIBytes owner)) : dates) (sandboxGet "/v1/fpsl/loans")
    totalsRequest = setQueryString dates (sandboxGet ("/v1/fpsl/analytics/" <> UUID.toASCIIBytes owner <> "/loans"))
    loans = withObject "loans" $ \row -> do
      entries <- row .: "loans"
      token <- row .: "next_page_token"
      pure $ do
        unless (token == (Nothing :: Maybe Text)) (Left IncompletePage)
        unless (all (\(Loan account _ _ _) -> account == owner) entries) (Left WrongAccount)
        unless (all (\(Loan _ date _ _) -> start <= date && date < end) entries) (Left OutOfRange)
        let keys = [(date, symbol) | Loan _ date symbol _ <- entries]
        unless (Set.size (Set.fromList keys) == length keys) (Left RepeatedLoan)
        amounts <- traverse (\(Loan _ _ _ amount) -> maybe (Left InterestPending) Right amount) entries
        pure $ Interest (sum [a | Interest a _ <- amounts]) (sum [b | Interest _ b <- amounts])

get :: Transport -> Request -> (Value -> Parser (Either Fault a)) -> IO (Either Fault a)
get send request parse = do
  (code, body) <- send request
  pure $ if code /= 200 then Left (ReadStatus code)
    else if BS.length body > 65536 then Left IncompletePage
    else either (const (Left InvalidResponse)) id (eitherDecodeStrict' body >>= parseEither parse)
