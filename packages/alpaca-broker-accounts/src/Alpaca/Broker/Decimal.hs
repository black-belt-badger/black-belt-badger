-- | Exact unsigned decimal syntax. Callers own sign rules, scale and units.
module Alpaca.Broker.Decimal (unsignedDecimal) where

import Data.Text (Text)
import qualified Data.Text as T

-- | Return the unscaled integer and the number of fractional digits.
unsignedDecimal :: Text -> Maybe (Integer, Int)
unsignedDecimal text = case T.splitOn "." text of
  [whole] -> parse whole ""
  [whole, fraction] | not (T.null fraction) -> parse whole fraction
  _ -> Nothing
  where
    parse whole fraction
      | not (T.null whole) && T.all asciiDigit whole && T.all asciiDigit fraction =
          Just (T.foldl' accumulate 0 (whole <> fraction), T.length fraction)
      | otherwise = Nothing
    asciiDigit c = c >= '0' && c <= '9'
    accumulate n c = n * 10 + toInteger (fromEnum c - fromEnum '0')
