{-# LANGUAGE FlexibleContexts #-}

module Audit (audit) where

import Control.Monad (foldM, forM, forM_, unless, when)
import Control.Monad.Except (MonadError, throwError)
import Data.ByteString (ByteString)
import Data.List (intercalate, isPrefixOf, nub, sortOn)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isNothing)
import qualified Data.Set as Set
import Snapshot

-- Preserve the first appearance of each disposition in the input.
counts :: [String] -> String
counts xs = "{" ++ intercalate ", "
  ["'" ++ k ++ "': " ++ show (length (filter (== k) xs)) | k <- nub xs] ++ "}"

-- Emit each completed section immediately. On failure the output prefix
-- is useful for diagnosis but must never be treated as a finished audit.
audit :: MonadError String m
      => Scope -> (Request -> m ByteString) -> (String -> m ()) -> m ()
audit scope fetch emit = do
  rows <- fmap concat $ forM (repositories scope) $ \repo -> do
    bytes <- fetch (Issues repo)
    issues <- either throwError pure (readIssues repo bytes)
    unless (all (isPrefixOf (qualified repo ++ "#") . ref . fst) issues) $
      throwError ("Unexpected repository in issue response for " ++ repo)
    pure issues
  let index = Map.fromList [(ref i, (i, url)) | (i, url) <- rows]
  when (Map.size index /= length rows) $ throwError "Repeated issue in repository inventory"
  emit (show (length rows) ++ " issues | " ++ counts (map (state . fst) rows))
  forM_ (boards scope) $ \board -> do
    let (project, delivery, included) = case board of
          Family n prefix -> (n, False, isPrefixOf (prefix ++ "-"))
          Delivery n _ _ _ -> (n, True, const True)
    bytes <- fetch (Cards project delivery)
    cards <- either throwError pure (readCards board bytes)
    let old = length (filter archived cards)
    emit ("\nProject " ++ show project ++ " | " ++ show (length cards - old)
          ++ " unarchived, " ++ show old ++ " archived")
    (seen, previews) <- foldM (inspect index project delivery) (Map.empty, 0 :: Int) cards
    let outcomes = [fromMaybe (state i) (reason i) | c <- cards, Ticket i _ _ <- [content c]]
    emit (show (Map.size seen) ++ " issue cards, " ++ show previews
          ++ " Status proposals | " ++ counts outcomes)
    forM_ (filter included (repositories scope)) $ \repo -> do
      let issues = [i | (i, _) <- rows, (qualified repo ++ "#") `isPrefixOf` ref i]
          found = [c | i <- issues, Just c <- [Map.lookup (ref i) seen]]
          absent = filter (\i -> Map.notMember (ref i) seen) issues
          hidden = length (filter archived found)
      emit (repo ++ " | " ++ show (length issues) ++ " issues, " ++ show (length found - hidden)
            ++ " unarchived, " ++ show hidden ++ " archived, " ++ show (length absent) ++ " absent")
      when delivery $ forM_ (sortOn number absent) $ \i ->
        emit ("  " ++ ref i ++ " " ++ state i ++ maybe "" (' ' :) (reason i))
    case board of
      Family _ _ -> pure ()
      Delivery _ label repo n -> queue (Map.map (state . fst) index) emit (owner scope) label (qualified repo) n (Map.elems seen)
  where
    qualified repo = owner scope ++ "/" ++ repo
    inventoriedRepos = Set.fromList (map qualified (repositories scope))
    inspect index project delivery acc@(seen, previews) c = case content c of
      Draft title -> emit ("Draft | " ++ status c ++ " | " ++ title) >> pure acc
      Pull -> emit ("Skipped PR card " ++ cardId c) >> pure acc
      Unknown -> throwError ("Cannot identify card " ++ cardId c)
      Ticket i _ _ -> do
        let key = ref i
            live = Map.lookup key index
            review label = emit ("Review | " ++ key ++ " " ++ label ++ " | "
                                 ++ status c ++ ", archived=" ++ show (archived c))
        when (Map.member key seen) $
          throwError ("Multiple cards for " ++ key ++ " in project " ++ show project)
        when (isNothing live && Set.member (takeWhile (/= '#') key) inventoriedRepos) $
          throwError ("Card " ++ key ++ " in project " ++ show project
                      ++ " is missing from its repository inventory. Re-read.")
        forM_ live $ \(original, _) -> unless (original == i) $
          throwError ("Concurrent issue change for " ++ key ++ ". Re-read.")
        added <- case state i of
          "CLOSED" | status c /= "Done" ->
            case (live, reason i) of
              (Just (_, url), Just why) | not delivery && not (archived c) && not (null why) ->
                emit ("Preview | " ++ url ++ " CLOSED/" ++ why ++ " | " ++ status c ++ " -> Done")
                  >> pure 1
              _ -> review ("CLOSED/" ++ fromMaybe "None" (reason i)) >> pure 0
          "OPEN" | status c `elem` ["Done", "unset"] || archived c -> review "OPEN" >> pure 0
          _ -> pure 0
        pure (Map.insert key c seen, previews + added)

queue :: MonadError String m
      => Map.Map String String -> (String -> m ()) -> String -> String -> String -> Int -> [Card] -> m ()
queue knownStates emit org label repo n cards = do
  let tickets = [(c, i, title, links) | c <- cards, Ticket i title links <- [content c]]
      blocked i links = case links of
        Just (total, nodes) | total <= 100 && total == length nodes -> do
          _ <- foldM (validateBlocker i) Set.empty nodes
          pure $ intercalate ", " [key | (key, "OPEN") <- nodes]
        _ -> throwError ("Incomplete blockers for " ++ ref i)
  forM_ active $ \stage -> do
    let group = [(c,i,title,links) | (c,i,title,links) <- tickets, status c == stage,
                 (org ++ "/") `isPrefixOf` ref i, state i == "OPEN",
                 not (archived c), horizon c /= "Parked"]
    emit ("\n" ++ stage ++ " (" ++ show (length group) ++ ") | Horizon | Parent | Open blockers | Title")
    forM_ group $ \(c,i,title,links) -> do
      dependencies <- blocked i links
      emit (intercalate " | " [ref i, horizon c, fromMaybe "-" (parent i),
            if null dependencies then "-" else dependencies, title])
  emit ("\nOpen dependencies of " ++ label ++ " #" ++ show n ++ " children | Blocked by")
  forM_ tickets $ \(_,i,_,links) ->
    when (state i == "OPEN" && parent i == Just (repo ++ "#" ++ show n)) $ do
      dependencies <- blocked i links
      unless (null dependencies) $ emit (ref i ++ " | " ++ dependencies)
  where
    validateBlocker ticket seen (key, blockerState) = do
      let context = key ++ " on " ++ ref ticket
      when (Set.member key seen) $
        throwError ("Duplicate blocker " ++ key ++ " for " ++ ref ticket)
      unless (blockerState `elem` ["OPEN", "CLOSED"]) $
        throwError ("Unknown blocker state " ++ blockerState ++ " for " ++ context)
      forM_ (Map.lookup key knownStates) $ \known ->
        unless (blockerState == known) $
          throwError ("Conflicting blocker state for " ++ context)
      pure (Set.insert key seen)
