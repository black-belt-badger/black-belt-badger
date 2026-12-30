# Broker Accounts offline listing example

The installed example drives the Broker account-list client through a scripted transport. With no arguments it expects one unfiltered GET and prints `[]`. With `--two-page` it serves 1,000 accounts and then three rows, including the shared boundary ID. It checks the second GET's inclusive `created_before` timestamp, rejects any extra call, and checks all 1,002 unique IDs in first-seen order before printing them as JSON. With `--no-progress` both GETs receive the same full 1,000-row page. The example requires the typed result `Left PaginationStalled` after the second GET and prints `PaginationStalled` on success. With `--unknown-status` a single page pairs a synthetic unfamiliar status with an `ACTIVE` control. The example compares the decoded accounts to the expected typed values, then prints their statuses. `UnknownStatus` carries the original text verbatim. Accounts with an omitted status decode to `Nothing`. With `--list-denial` a single unfiltered GET receives a scripted HTTP 403. The example verifies `Left ListDenied` and fails on a retry or pagination request. With `--lookup` the transport expects one GET by synthetic UUID and supplies one account object. The example checks the returned ID and active status and prints the decoded account. With `--lookup-denial` that same GET receives a scripted HTTP 403. The example verifies `Left LookupDenied` and fails on a second request. All fixtures check the sandbox HTTPS destination, path, query and request count.

From this package directory on Linux, using the prepared Stack root for LTS 24.67 and GHC 9.10.3, install and run the example under loopback-only isolation:

```bash
set -eu
bin=$(mktemp -d)
offline=$(realpath ../alpaca-broker-authx/scripts/offline.sh)
bash "$offline" stack --system-ghc --no-install-ghc --lock-file=error-on-write --local-bin-path "$bin" install
(cd "$bin" && bash "$offline" ./broker-accounts-empty-list)
(cd "$bin" && bash "$offline" ./broker-accounts-empty-list --two-page)
(cd "$bin" && bash "$offline" ./broker-accounts-empty-list --no-progress)
(cd "$bin" && bash "$offline" ./broker-accounts-empty-list --unknown-status)
(cd "$bin" && bash "$offline" ./broker-accounts-empty-list --list-denial)
(cd "$bin" && bash "$offline" ./broker-accounts-empty-list --lookup)
(cd "$bin" && bash "$offline" ./broker-accounts-empty-list --lookup-denial)
```

The isolation helper prints its interface and route checks before launching the program. The list client follows the default descending creation-time order in the [Broker list reference](https://docs.alpaca.markets/us/reference/getallaccounts). A short page ends the list. A full page whose boundary cannot advance yields a pagination error.

## Synthetic onboarding and account events

Run the installed `broker-onboarding-rehearsal` for issue #37. Two fictional account IDs start in `SUBMITTED`. Both enter `APPROVAL_PENDING`. One goes through `APPROVED` to `ACTIVE`, and the other reaches `REJECTED`. The rehearsal uses the [Broker account status vocabulary](https://docs.alpaca.markets/us/docs/accounts-statuses).

The local source supplies decoded account-status events for a single fictional correspondent. Each invocation has its own event-ID history. On disconnect the consumer requests an overlapping v1 `since_ulid` window. It counts every frame and applies each distinct transition once, including distinct IDs in the same millisecond. A second run selects both `since_ulid` and `until_ulid` and checks the same transitions and final states on server close. The fixture budgets are five fake seconds, eight data frames and one reconnect.

Scripted account-by-ID reads through `lookupAccount` confirm both final states and detect a stale snapshot. Every read uses one synthetic response. The rehearsal starts after fictional submission and models decoded deliveries in memory. HTTP onboarding, identity documents, wire-format SSE, credentials and live access are outside its scope.

## Order and fill history

Run the installed `broker-history-rehearsal` for issue #38. It reads two synthetic accounts with the same client order label, checks the account and attributes of every returned row, and rejects a foreign fill injected into the second page. Only scripted GETs run. Sandbox access, live response compatibility, and entitlements are deferred.

| Concept | Trading | Broker history projection |
| --- | --- | --- |
| Account routing | Orders use `/v2/orders`. Activities use `/v2/account/activities`. The credential selects the account. | Orders use `/v1/trading/accounts/{account_id}/orders`. Activities use `/v1/accounts/activities` with both `account_id` and `activity_types=FILL` on every page. The result retains the requested account UUID. |
| Identity | Trading’s sparse `Order` has optional order and client IDs. | A joinable order row requires the order UUID. The client label is optional and can recur in another account. Fills join on account and order UUID; each execution has a separate opaque activity ID. Multiple executions can belong to one order. |
| Status | Trading’s read model uses `Token` for known and unfamiliar wire strings. Its lifecycle `Status` covers a closed set of states. | The pinned Trading reader recognizes `pending_review` and `held`. Both are absent from the Broker schemas and decode as unknown with their spelling intact. The known/unknown read representation applies to snapshot `status` and activity `order_status`. Execution `type` has its own vocabulary, including `partial_fill`. Unknown values retain their original spelling. |
| Reusable types | Trading represents its optional order UUID as validated text. Its parsed submission time uses `UTCTime`. Trading’s `Decimal` can represent exact prices and quantities in a larger projection. | Broker parses the order identifier into a UUID and reuses `UTCTime` for submission time. Broker-specific types carry account scope, order-to-fill links, statuses and opaque activity IDs. It adds no Trading package dependency. Prices, quantities and wire-level parity for the complete Trading order record are outside this projection. |
| Pagination | The Haskell Trading order builder requests one page and supports time or order-ID bounds. Trading activity history uses a last-activity-ID token. | Broker orders use exclusive submission-time bounds. Broker fills use the last activity ID as `page_token`. Credentials, request builders and continuation parameters are specific to the endpoint. |

The order fixture requests all statuses in descending order. An exclusive cut at the oldest timestamp could skip tied orders. On a full page the reader chooses the next distinct **newer** timestamp as its exclusive upper bound, rereads the boundary group, and merges matching order UUIDs. A page entirely at one timestamp yields `AmbiguousOrderBoundary`. This bounded rehearsal assumes stable scripted pages and makes no live snapshot-consistency guarantee. A Broker order without an owner field inherits its route scope. An explicit conflicting owner fails the read. The activity projection requires an explicit matching owner on every fill. Both readers stop after at most three GETs of three rows and report a typed error if coverage cannot be established.

See the pinned [Trading order model](https://github.com/black-belt-badger/alpaca-trading-api/blob/51fd34051614611c58e32f5ca06d9c21ae640259/src/Alpaca/Trading/Orders.hs), [Trading lifecycle model](https://github.com/black-belt-badger/alpaca-trading-api/blob/51fd34051614611c58e32f5ca06d9c21ae640259/src/Alpaca/Trading/OrderLifecycle.hs), [Broker orders](https://docs.alpaca.markets/us/reference/getallordersforaccount), [Broker activities](https://docs.alpaca.markets/us/reference/getaccountactivities) and [Trading activities](https://docs.alpaca.markets/us/reference/getaccountactivities-2).

## Reporting and generated documents

The installed `broker-reporting-rehearsal` reads only scripted responses for a fictional account. It inventories three read operations.

| Inventory | Broker GET | What the example keeps in memory |
| --- | --- | --- |
| Activities | `/v1/accounts/activities` with `account_id`, creation `date` and `page_size=10` | Trade and other activity categories. The rehearsal requires a matching owner and rejects a full page as potentially incomplete. |
| Statements and confirmations | `/v1/accounts/{account_id}/documents` with inclusive `start` and `end` dates | The selected account, document UUID, type and date. Free-form names and subtypes are discarded. |
| PDF download | `/v1/accounts/{account_id}/documents/{document_id}/download` | A byte count. One scripted 301 goes to the fictional HTTPS storage host with a fresh, credential-free GET. |

The fixtures cover empty lists, a month boundary, a single-day window, reversed dates, and rows immediately outside either bound. Metadata is capped at 4,096 bytes and fictional PDF content at 1,024 bytes. These are rehearsal budgets. The consumer stops pulling on overflow or a failed read. A missing document, unusable redirect, storage denial, empty body and interrupted download have fixed diagnostics. CI compares the installed program’s combined output byte for byte with the allowed messages. It retains neither metadata records nor download bodies.

Sandbox entitlements and real PDF retrieval are deferred. The example uses a synthetic byte stream and exercises download handling. It does not validate PDF syntax. See the [activity inventory](https://docs.alpaca.markets/us/reference/getaccountactivities), [document list](https://docs.alpaca.markets/us/reference/getdocsforaccount), and [download contract](https://docs.alpaca.markets/us/reference/downloaddocfromaccount).

## Full offline verification

From this package directory run `bash ../alpaca-broker-authx/scripts/offline.sh bash scripts/verify-installed.sh`. This command installs the Accounts source archive and runs its seven account cases and the onboarding, order-history and reporting rehearsals. Broker Accounts CI runs the same installed fixtures while rebuilding the [composed AuthX consumer](../alpaca-broker-boundary/README.md) from three archives. US Broker sandbox access is pending. A live read requires separate maintainer authorization.
