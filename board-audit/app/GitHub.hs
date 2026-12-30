module GitHub (readGitHub) where

import Data.ByteString (ByteString)
import qualified Data.Text as Text
import Data.Text.Encoding (encodeUtf8)
import Snapshot (Request(..))
import System.Exit (ExitCode(..))
import System.Process (readProcessWithExitCode)

-- Queries are compiled into the binary. Only variables come from the scope.
readGitHub :: String -> Request -> IO (Either String ByteString)
readGitHub org request = do
  let (query, variables) = case request of
        Issues repo -> (issues, ["-f", "repo=" ++ repo])
        Cards n delivery -> (cards, ["-F", "project=" ++ show n, "-F",
                                     if delivery then "delivery=true" else "delivery=false"])
      args = ["api", "graphql", "--paginate", "--slurp", "-f", "query=" ++ query,
              "-f", "owner=" ++ org] ++ variables
  (code, out, err) <- readProcessWithExitCode "gh" args ""
  pure $ case code of
    ExitSuccess -> Right (encodeUtf8 (Text.pack out))
    ExitFailure n -> Left ("GitHub read failed (" ++ show n ++ "): " ++ err)

issues :: String
issues = unlines
  [ "query($owner: String!, $repo: String!, $endCursor: String) {"
  , "  repository(owner: $owner, name: $repo) {"
  , "    issues(first: 100, after: $endCursor) {"
  , "      totalCount pageInfo { hasNextPage endCursor }"
  , "      nodes { id number repository { nameWithOwner } state stateReason url"
  , "              parent { number repository { nameWithOwner } } }"
  , "    }"
  , "  }"
  , "}"
  ]

cards :: String
cards = unlines
  [ "query($owner: String!, $project: Int!, $delivery: Boolean!, $endCursor: String) {"
  , "  organization(login: $owner) {"
  , "    projectV2(number: $project) {"
  , "      status: field(name: \"Status\") { ... on ProjectV2SingleSelectField { options { name } } }"
  , "      horizon: field(name: \"Horizon\") @include(if: $delivery) {"
  , "        ... on ProjectV2SingleSelectField { options { name } }"
  , "      }"
  , "      items(first: 100, after: $endCursor, archivedStates: [ARCHIVED, NOT_ARCHIVED]) {"
  , "        totalCount pageInfo { hasNextPage endCursor }"
  , "        nodes {"
  , "          id type isArchived"
  , "          status: fieldValueByName(name: \"Status\") { ... on ProjectV2ItemFieldSingleSelectValue { name } }"
  , "          horizon: fieldValueByName(name: \"Horizon\") @include(if: $delivery) {"
  , "            ... on ProjectV2ItemFieldSingleSelectValue { name }"
  , "          }"
  , "          content {"
  , "            ... on DraftIssue { title }"
  , "            ... on Issue {"
  , "              number repository { nameWithOwner } state stateReason title"
  , "              parent { number repository { nameWithOwner } }"
  , "              blockedBy(first: 100) @include(if: $delivery) {"
  , "                totalCount nodes { number repository { nameWithOwner } state }"
  , "              }"
  , "            }"
  , "          }"
  , "        }"
  , "      }"
  , "    }"
  , "  }"
  , "}"
  ]
