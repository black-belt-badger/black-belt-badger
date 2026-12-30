module Evidence.JSON (decodeEvidence) where

import Data.Aeson (FromJSON, parseJSON)
import Data.Aeson.Parser (jsonNoDup')
import Data.Aeson.Types (parseEither)
import Data.Attoparsec.ByteString (endOfInput, parseOnly, skipWhile)
import Data.ByteString (ByteString)

decodeEvidence :: FromJSON a => ByteString -> Either String a
decodeEvidence bytes = do
  -- jsonNoDup' validates each object's decoded keys, but accepts a prefix.
  -- Only JSON whitespace may follow the complete top-level value.
  value <- parseOnly (jsonNoDup' <* skipWhile (`elem` [9, 10, 13, 32]) <* endOfInput) bytes
  parseEither parseJSON value
