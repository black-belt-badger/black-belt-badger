{-# LANGUAGE OverloadedStrings #-}
module Storage.Ledger (Action(..), transact, reserveAfter, replay) where

import Control.Monad (foldM)
import Data.Aeson (FromJSON(..), encode, object, withObject, (.:), (.=))
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import qualified Data.Map.Strict as M
import Data.Text (Text)
import Evidence.JSON (decodeEvidence)
import Storage.Capacity
import Storage.Input (check, nonempty)
import System.FilePath ((</>))
import Storage.Journal (Journal(Claims), withJournal)

data Action = Check | Reserve | Remaining deriving Eq
data Entry = Entry Bool Text Budget

instance FromJSON Entry where
  parseJSON = withObject "entry" $ \o -> do
    check (K.size o == 3)
    Entry <$> o .: "new" <*> (o .: "run" >>= nonempty) <*> o .: "pools"

-- A completed ID stays spent. No timeout or process exit releases a claim.
transition :: Claims -> Entry -> Either String Claims
transition history (Entry new run next) = do
  require (all (/= Amount 0 0) next) "empty pool estimate"
  case (new, M.lookup run history) of
    (True, Nothing) -> require (not (M.null next)) "empty claim"
    (False, Just old) -> require (not (M.null old) && M.isSubmapOfBy fits next old)
                                 "invalid remaining growth"
    _ -> Left "invalid claim transition"
  pure (M.insert run next history)

replay :: B.ByteString -> Either String Claims
replay raw = do
  require (B.null raw || B.last raw == '\n') "incomplete ledger"
  foldM step M.empty (B.lines raw)
  where
    step acc line = case decodeEvidence line of
      Left _ -> Left "invalid ledger"
      Right entry -> transition acc entry

transact :: FilePath -> Action -> (Profile -> IO (Either String Spaces)) -> Request
         -> IO (Either String ())
transact dir action = decide dir action (const (pure ()))

-- Write the launch receipt durably after admission, before the grant.
-- A crash between the two leaves an explicit hold, never an unowned grant.
reserveAfter :: FilePath -> (Profile -> IO ()) -> (Profile -> IO (Either String Spaces))
             -> Request -> IO (Either String ())
reserveAfter dir = decide dir Reserve

decide :: FilePath -> Action -> (Profile -> IO ()) -> (Profile -> IO (Either String Spaces))
       -> Request -> IO (Either String ())
decide dir action before measure request =
  withJournal dir Claims (action /= Check) $ \raw record -> do
    let profile = dir </> "profile.json"
    p <- B.readFile profile >>= either (const (fail "invalid profile")) pure . decodeEvidence
    case (,) <$> replay raw <*> resolve p request of
      Left err -> pure (Left err)
      Right (history, pair@(run, cost)) -> do
        let new = action /= Remaining
            entry = Entry new run cost
            line = L.toStrict (encode (object ["new" .= new, "run" .= run, "pools" .= cost])) <> "\n"
        decision <- if new then do
          measured <- measure p
          pure (measured >>= \spaces -> admit (slots p) spaces history pair)
          else pure (() <$ transition history entry)
        case decision of
          Right () | action /= Check -> before p >> record line >> pure (Right ())
          _ -> pure decision
