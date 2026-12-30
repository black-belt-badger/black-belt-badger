{-# LANGUAGE OverloadedStrings #-}

module Snapshot
  ( Scope(..), Board(..), Request(..), Issue(..), Card(..), Content(..)
  , active, readIssues, readCards
  ) where

import Control.Monad (unless, when)
import Data.Aeson
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString (ByteString)
import Evidence.JSON (decodeEvidence)
import Data.Maybe (fromMaybe)
import qualified Data.Set as Set

data Scope = Scope { owner :: String, repositories :: [String], boards :: [Board] }
data Board = Family Int String | Delivery Int String String Int
data Request = Issues String | Cards Int Bool deriving (Eq, Show)

active :: [String]
active = ["Ready", "In Progress", "In testing"]

instance FromJSON Scope where
  parseJSON = withObject "audit scope" $ \o -> do
    org <- o .: "owner"
    repos <- o .: "repositories"
    families <- o .: "families" >>= mapM (withObject "family" $ \f ->
      Family <$> f .: "project" <*> f .: "prefix")
    delivery <- o .:? "delivery" >>= traverse (withObject "delivery" $ \d ->
      Delivery <$> d .: "project" <*> d .: "label" <*> d .: "parentRepository" <*> d .: "parentIssue")
    let projects = families ++ maybe [] pure delivery
        ids = [n | Family n _ <- families] ++ [n | Delivery n _ _ _ <- projects]
    when (null org || null repos || any null repos || not (unique repos)
          || null ids || any (<= 0) ids || not (unique ids)) $
      fail "expected an owner, distinct repositories and distinct positive project numbers"
    pure (Scope org repos projects)

data Issue = Issue
  { ref :: String, number :: Int, state :: String, reason :: Maybe String
  , parent :: Maybe String
  } deriving (Eq, Show)

data Card = Card
  { cardId :: String, archived :: Bool, status :: String, horizon :: String
  , content :: Content
  } deriving Show

data Content = Draft String | Pull | Unknown
             | Ticket Issue String (Maybe (Int, [(String, String)]))
             deriving Show

key :: Object -> Parser String
key o = do
  repo <- o .: "repository" >>= (.: "nameWithOwner")
  n <- o .: "number" :: Parser Int
  pure (repo ++ "#" ++ show n)

issue :: Object -> Parser Issue
issue o = Issue <$> key o <*> o .: "number" <*> o .: "state"
                <*> o .: "stateReason" <*> (o .: "parent" >>= traverse key)

card :: Bool -> Object -> Parser Card
card delivery o = do
  kind <- o .: "type" :: Parser String
  body <- o .: "content"
  let field k = o .: k >>= maybe (pure "unset") (.: "name")
      blockers b = (,) <$> b .: "totalCount" <*> (b .: "nodes" >>= mapM
        (\node -> (,) <$> key node <*> node .: "state"))
  value <- case (kind, body) of
    ("PULL_REQUEST", _) -> pure Pull
    ("DRAFT_ISSUE", Just c) -> Draft <$> c .: "title"
    ("ISSUE", Just c) -> Ticket <$> issue c <*> c .: "title"
      <*> (if delivery then Just <$> (c .: "blockedBy" >>= blockers) else pure Nothing)
    _ -> pure Unknown
  Card <$> o .: "id" <*> o .: "isArchived" <*> field "status"
    <*> (if delivery then field "horizon" else pure "unset") <*> pure value

unique :: Ord a => [a] -> Bool
unique xs = length xs == Set.size (Set.fromList xs)

-- All responses are arrays of GraphQL pages, in gh --paginate --slurp order.
-- Check errors before inspecting data, even if a partial data object exists.
pages :: String -> ByteString -> Either String [Object]
pages variables bytes = do
  envelopes <- decodeEvidence bytes
  errors <- parseEither (mapM (\o -> o .:? "errors" .!= [])) envelopes :: Either String [[Value]]
  when (null envelopes || any (not . null) errors) $
    Left ("Incomplete GitHub response for " ++ variables)
  parseEither (mapM (.: "data")) envelopes

collect :: (Object -> Parser a) -> [Object] -> Either String [a]
collect decodeRow connections = do
  counts <- parseEither (mapM (.: "totalCount")) connections
  more <- parseEither (mapM (\o -> o .: "pageInfo" >>= (.: "hasNextPage"))) connections
  rows <- concat <$> parseEither (mapM (.: "nodes")) connections
  ids <- parseEither (mapM (.: "id")) rows :: Either String [String]
  unless (more == map (< length connections) [1 .. length connections]
          && all (== length rows) counts && unique ids) $
    Left "Incomplete or changing inventory. Re-read before drawing conclusions."
  parseEither (mapM decodeRow) rows

readIssues :: String -> ByteString -> Either String [(Issue, String)]
readIssues repo bytes = do
  responses <- pages ("{'repo': '" ++ repo ++ "'}") bytes
  connections <- parseEither (mapM (\o -> o .: "repository" >>= (.: "issues"))) responses
  collect (\o -> (,) <$> issue o <*> o .: "url") connections

readCards :: Board -> ByteString -> Either String [Card]
readCards board bytes = do
  let (n, label) = case board of
        Family project _ -> (project, Nothing)
        Delivery project title _ _ -> (project, Just title)
      delivery = label /= Nothing
      flag = if delivery then "true" else "false"
      options :: Key -> Object -> Parser [String]
      options k o = o .: k >>= (.: "options") >>= mapM (.: "name")
  responses <- pages ("{'project': " ++ show n ++ ", 'delivery': '" ++ flag ++ "'}") bytes
  projects <- parseEither (mapM (\o -> o .: "organization" >>= (.: "projectV2"))) responses
  connections <- mapM (\o -> do
    when delivery $ do
      values <- parseEither (options "horizon") o :: Either String [String]
      unless ("Parked" `elem` values) $ Left (fromMaybe "" label ++ " Horizon options changed")
    values <- parseEither (options "status") o
    unless (all (`elem` values) ("Done" : if delivery then active else [])) $
      Left ("Project " ++ show n ++ " Status options changed")
    parseEither (.: "items") o) projects
  collect (card delivery) connections
