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

## Full offline verification

From this package directory run `bash ../alpaca-broker-authx/scripts/offline.sh bash scripts/verify-installed.sh`. CI uses the same command to install from the Cabal source archive and exercise all seven cases. US Broker sandbox access is pending. A live read requires separate maintainer authorization.
