-- Local, decoded account-status events for one fictional correspondent and stream.
module Replay where

import Alpaca.Broker.Accounts (AccountStatus (..))
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import Numeric.Natural (Natural)

data Event = Event { eventId :: Text, account :: Text, previous :: AccountStatus, current :: AccountStatus }
  deriving (Eq, Show)

data Step = Frame Event | Wait Natural | Disconnect | Close deriving (Eq, Show)

-- v1 account-status replay parameters. The local source checks each requested pair.
data Window = Window { sinceUlid :: Maybe Text, untilUlid :: Maybe Text } deriving (Eq, Show)

data Failure = UnexpectedConnection | UnexpectedEnd | WindowViolation | Deadline | FrameLimit
             | ReconnectLimit | ConflictingDuplicate | InvalidTransition
  deriving (Eq, Show)

data Replay = Replay
  { states :: Map.Map Text AccountStatus
  , applied :: [Event]
  , received :: Int
  , connections :: [Window]
  } deriving (Eq, Show)

-- All budgets and replay state belong to this invocation, including the dedup table.
replay :: [Text] -> Window -> (Window -> Either Failure [Step]) -> Either Failure Replay
replay applications initial open = connect initial start Map.empty 0
  where
    start = Replay (Map.fromList [(key, Submitted) | key <- applications]) [] 0 []
    connect window result seen elapsed = do
      steps <- open window
      consume window result { connections = connections result ++ [window] } seen elapsed steps

    consume _ _ _ _ [] = Left UnexpectedEnd
    consume window result seen elapsed (step : rest) = case step of
      Wait duration
        | elapsed + duration > 5 -> Left Deadline
        | otherwise -> consume window result seen (elapsed + duration) rest
      Disconnect
        | length (connections result) >= 2 -> Left ReconnectLimit
        | otherwise ->
            -- Request overlap from before the last applied event, even with exclusive cursors.
            let lower = case reverse (applied result) of
                  _ : prior : _ -> Just (eventId prior)
                  _ -> sinceUlid window
            in connect window { sinceUlid = lower } result seen elapsed
      Close -> case untilUlid window of
        Just upper | not (Map.member upper seen) -> Left UnexpectedEnd
        _ -> Right result
      Frame event
        | received result >= 8 -> Left FrameLimit
        | maybe False (> eventId event) (sinceUlid window)
          || maybe False (< eventId event) (untilUlid window) -> Left WindowViolation
        | otherwise -> do
            let counted = result { received = received result + 1 }
            case Map.lookup (eventId event) seen of
              Just original
                | original == event -> consume window counted seen elapsed rest
                | otherwise -> Left ConflictingDuplicate
              Nothing
                | Map.lookup (account event) (states result) == Just (previous event)
                  && permitted (previous event) (current event) ->
                    let next = counted { states = Map.insert (account event) (current event) (states result)
                                       , applied = applied result ++ [event] }
                    in consume window next (Map.insert (eventId event) event seen) elapsed rest
                | otherwise -> Left InvalidTransition

-- Only the transitions used by the two fictional applications in this rehearsal.
permitted :: AccountStatus -> AccountStatus -> Bool
permitted Submitted ApprovalPending = True
permitted ApprovalPending Rejected = True
permitted ApprovalPending Approved = True
permitted Approved Active = True
permitted _ _ = False
