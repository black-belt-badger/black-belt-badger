-- Read-only fixture projections for US USD cash history.
module Funding
  ( Transport, Fault(..), Bucket(..), Key(..), Posting(..), readFunding, reconcile ) where

import Alpaca.Broker.Request (sandboxGet)
import Control.Monad (unless)
import Data.Aeson (Value, eitherDecodeStrict', withObject, (.:))
import Data.Aeson.Types (parseEither, Parser)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.UUID.Types as UUID
import Network.HTTP.Client (Request, setQueryString)
import Network.HTTP.Types.URI (Query)

type Transport = Request -> IO (Int, ByteString)
data Fault = ReadStatus Int | InvalidHistory | IncompleteHistory | WrongAccount
           | UnsupportedCurrency | UnknownStatus | InvalidAmount | DuplicateRecord | LedgerMismatch
  deriving (Eq, Show)
data Bucket = Pending | Settled | Returned | Reversed | Unposted deriving (Eq, Show)
data Key = Transfer UUID.UUID | Journal UUID.UUID deriving (Eq, Ord, Show)
data Posting = Posting Bucket Integer deriving (Eq, Show)
type History = [(Key, Posting)]

-- Compare by source and record ID, so compensating discrepancies cannot hide
-- and a transfer UUID cannot collide with a journal UUID.
reconcile :: History -> History -> Either Fault Integer
reconcile history ledger = do
  actual <- unique history
  expected <- unique ledger
  unless (actual == expected) (Left LedgerMismatch)
  pure (sum [cents | Posting Settled cents <- Map.elems actual])
  where
    unique rows = let indexed = Map.fromList rows
                  in if Map.size indexed == length rows then Right indexed else Left DuplicateRecord

readFunding :: Transport -> UUID.UUID -> IO (Either Fault History)
readFunding send owner = do
  transfers <- readPage send transferPath [("limit",Just "10"),("offset",Just "0")] (transfer owner)
  case transfers of
    Left err -> pure (Left err)
    Right rows -> do
      incoming <- journals "to_account" 1
      case incoming of
        Left err -> pure (Left err)
        Right credits -> do
          outgoing <- journals "from_account" (-1)
          pure ((\debits -> rows ++ credits ++ debits) <$> outgoing)
  where
    transferPath = "/v1/accounts/" <> UUID.toASCIIBytes owner <> "/transfers"
    journals filterName sign =
      readPage send "/v1/journals"
        [("entry_type",Just "JNLC"),(filterName,Just (UUID.toASCIIBytes owner)),("limit",Just "10")]
        (journal owner sign)

-- A full page is not a complete history. This bounded fixture fails closed
-- rather than treating a truncated result as a reconciled ledger.
readPage :: Transport -> ByteString -> Query -> (Value -> Parser (Either Fault b))
         -> IO (Either Fault [b])
readPage send route query parseRow = do
  (status, body) <- send (setQueryString query (sandboxGet route))
  pure $ if status /= 200 then Left (ReadStatus status) else
    if BS.length body > 16384 then Left IncompleteHistory else
      case eitherDecodeStrict' body of
        Right rows | length rows >= 10 -> Left IncompleteHistory
                   | otherwise -> traverse (either (const (Left InvalidHistory)) id . parseEither parseRow) rows
        Left _ -> Left InvalidHistory

transfer :: UUID.UUID -> Value -> Parser (Either Fault (Key, Posting))
transfer owner = withObject "transfer" $ \o -> do
  account <- o .: "account_id"
  key <- o .: "id"
  amount <- o .: "amount"
  direction <- o .: "direction"
  status <- o .: "status"
  pure $ do
    unless (account == owner) (Left WrongAccount)
    sign <- case direction :: Text of
      "INCOMING" -> Right 1
      "OUTGOING" -> Right (-1)
      _ -> Left InvalidHistory
    bucket <- case status :: Text of
      "COMPLETE" -> Right Settled
      "RETURNED" -> Right Returned
      "REJECTED" -> Right Unposted
      "CANCELED" -> Right Unposted
      state | state `elem` ["QUEUED","APPROVAL_PENDING","PENDING","SENT_TO_CLEARING","APPROVED"] -> Right Pending
      _ -> Left UnknownStatus
    cents <- usd amount
    pure (Transfer key, Posting bucket (sign * cents))

journal :: UUID.UUID -> Integer -> Value -> Parser (Either Fault (Key, Posting))
journal owner sign = withObject "cash journal" $ \o -> do
  from <- o .: "from_account"
  to <- o .: "to_account"
  kind <- o .: "entry_type"
  key <- o .: "id"
  currency <- o .: "currency"
  amount <- o .: "net_amount"
  status <- o .: "status"
  pure $ do
    unless (from /= to && (if sign == 1 then to else from) == owner) (Left WrongAccount)
    unless (kind == ("JNLC" :: Text)) (Left InvalidHistory)
    unless (currency == ("USD" :: Text)) (Left UnsupportedCurrency)
    bucket <- case status :: Text of
      "executed" -> Right Settled
      "correct" -> Right Reversed
      state | state `elem` ["pending","queued","sent_to_clearing"] -> Right Pending
            | state `elem` ["canceled","deleted","refused","rejected"] -> Right Unposted
      _ -> Left UnknownStatus
    cents <- usd amount
    pure (Journal key, Posting bucket (sign * cents))

-- Positive decimal text in the USD-only fixture. Parse to arbitrary-precision
-- cents without rounding, binary floating point or exponent notation.
usd :: Text -> Either Fault Integer
usd amount = case T.splitOn "." amount of
  [whole] -> scaled whole "00"
  [whole, fraction] | T.length fraction `elem` [1,2] -> scaled whole (T.justifyLeft 2 '0' fraction)
  _ -> Left InvalidAmount
  where
    scaled whole fraction
      | not (T.null whole) && T.all digit whole && T.all digit fraction && total > 0 = Right total
      | otherwise = Left InvalidAmount
      where total = T.foldl' (\n c -> n * 10 + toInteger (fromEnum c - fromEnum '0')) 0 (whole <> fraction)
    digit c = c >= '0' && c <= '9'
