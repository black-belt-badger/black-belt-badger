module Main (main) where

import Control.Monad (unless)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as B8
import Data.List (sort)
import System.Exit (die)

-- Pipe-delimited literals are for display. Validation uses the SOH bytes.
logon, testRequest, heartbeat, fill :: BS.ByteString
logon = "8=FIX.4.2|9=81|35=A|34=1|49=FIXTURE-CLIENT|52=20260102-12:00:00.000|56=FIXTURE-PEER|98=0|108=30|10=112|"
testRequest = "8=FIX.4.2|9=87|35=1|34=2|49=FIXTURE-CLIENT|56=FIXTURE-PEER|52=20260102-12:00:30.000|112=fixture-probe|10=111|"
heartbeat = "8=FIX.4.2|9=87|35=0|34=2|49=FIXTURE-PEER|56=FIXTURE-CLIENT|52=20260102-12:00:30.000|112=fixture-probe|10=110|"
fill = "8=FIX.4.2|9=214|35=8|34=3|49=FIXTURE-PEER|56=FIXTURE-CLIENT|52=20260102-12:00:31.000|1=fixture-account|6=12.50|11=fixture-order|14=2|17=fixture-exec|20=0|31=12.50|32=2|37=fixture-broker-order|38=5|39=1|54=1|55=FIXTURE|150=1|151=3|10=020|"

type Fields = [(BS.ByteString, BS.ByteString)]

-- A fixture-only inspector for flat tag-value frames. The offline peer plan
-- owns streaming, dictionary, group and session behavior.
inspect :: BS.ByteString -> Maybe Fields
inspect display = do
  let wire = BS.map (\c -> if c == 124 then 1 else c) display
  begin : size : remaining <- pure (BS.split 1 wire)
  unless (begin == "8=FIX.4.2") Nothing
  "" : trailer : bodyReversed <- pure (reverse remaining)
  (lengthTag, sizeText) <- splitField size
  (checksumTag, checksumText) <- splitField trailer
  let body = reverse bodyReversed
      counted = sum (map ((+1) . BS.length) body)
      checksum = BS.foldl' (\n c -> (n + fromIntegral c) `mod` 256)
                          (0 :: Int) (BS.take (BS.length wire - 7) wire)
  unless (lengthTag == "9" && readNat sizeText == Just counted
          && checksumTag == "10" && BS.length checksumText == 3 && readNat checksumText == Just checksum) Nothing
  fields <- traverse splitField body
  (("35", _) : headerAndBody) <- pure fields
  unless (sort (map fst (take 4 headerAndBody)) == ["34","49","52","56"]) Nothing
  pure fields
  where
    splitField entry = case B8.break (== '=') entry of
      (tag, rest) | not (BS.null tag) && BS.length rest > 1 -> Just (tag, BS.drop 1 rest)
      _ -> Nothing
    readNat raw
      | BS.null raw || not (BS.all (\c -> c >= 48 && c <= 57) raw) = Nothing
      | otherwise = case B8.readInt raw of
          Just (n, "") -> Just n
          _ -> Nothing

main :: IO ()
main = do
  starting <- require "logon frame" logon
  probe <- require "test request frame" testRequest
  echo <- require "heartbeat frame" heartbeat
  execution <- require "execution report frame" fill
  check "Logon tags" [Just "A",Just "1",Just "0",Just "30"]
    (map (flip lookup starting) ["35","34","98","108"])
  check "Sender and target are reversed in peer response"
    (map (flip lookup probe) ["49","56"]) (map (flip lookup echo) ["56","49"])
  check "Heartbeat echoes TestReqID"
    [Just "1",Just "0",Just "fixture-probe",Just "fixture-probe"]
    [lookup "35" probe,lookup "35" echo,lookup "112" probe,lookup "112" echo]
  check "Partial fill preserves order and execution identifiers, status and quantities"
    (map Just ["8","fixture-order","fixture-broker-order","fixture-exec","1","1","2","3"])
    (map (flip lookup execution) ["35","11","37","17","150","39","14","151"])
  check "Corrupted checksum" Nothing (inspect (BS.take (BS.length logon - 4) logon <> "999|"))
  check "Missing SOH" Nothing (inspect (BS.init heartbeat))
  check "Incorrect body length with valid checksum" Nothing
    (inspect "8=FIX.4.2|9=1|35=A|34=1|49=FIXTURE-CLIENT|52=20260102-12:00:00.000|56=FIXTURE-PEER|98=0|108=30|10=056|")
  putStrLn "Verified FIX 4.2 profile fixtures: logon, test-request echo, execution report and framing guards"
  where
    require label = maybe (die label) pure . inspect
    check label wanted actual = unless (actual == wanted) (die label)
