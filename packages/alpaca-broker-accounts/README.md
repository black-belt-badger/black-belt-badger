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

## Funding history and ledger rehearsal

The installed `broker-funding-rehearsal` reads synthetic history for one US Broker account. It uses three scripted GETs per complete snapshot and compares each signed cash principal against a separate fictional ledger keyed by record type and UUID.

| Surface | Read contract and product permission |
| --- | --- |
| ACH relationships | Account-scoped `GET /v1/accounts/{account_id}/ach_relationships`. ACH is US-only. Deposits and withdrawals reference an ACH relationship. The example inventories the route and uses fictional transfer history. [ACH relationships](https://docs.alpaca.markets/us/reference/getaccountachrelationships) |
| Wire relationships | Account-scoped `GET /v1/accounts/{account_id}/recipient_banks`. Outgoing wires use an approved bank relationship. Incoming wires originate at the sending bank. The example inventories this route. [Bank relationships](https://docs.alpaca.markets/us/reference/getrecipientbanks) · [Transfer contract](https://docs.alpaca.markets/us/reference/createtransferforaccount) |
| Deposits and withdrawals | `GET /v1/accounts/{account_id}/transfers`, starting at offset zero. The fixture checks the returned account ID. ACH supports both directions. The transfer creation route supports outgoing wire requests. [Transfer history](https://docs.alpaca.markets/us/reference/gettransfersforaccount) |
| Internal cash journals | `GET /v1/journals` filtered by `entry_type=JNLC` and one of `to_account` or `from_account`. Read both directions. Eligible firm and customer roles and journal approval depend on the correspondent's funding model and agreement. [Journal history](https://docs.alpaca.markets/us/reference/getalljournals) · [Journal permissions](https://docs.alpaca.markets/us/reference/createjournal) |

The US fixture models **USD only**, using exact integer cents. Transfer history does not carry a per-row currency in the documented projection, so the rehearsal assumes an explicitly selected USD account. Cash journal rows carry currency, and the rehearsal rejects anything other than USD. The journal contract defaults to the system currency when allowed. Local Currency Trading requires an explicit system or enabled currency and depends on correspondent enablement. Wallet rails, FX, securities journals, fees and other currencies are outside this reconciliation. [Journal currency contract](https://docs.alpaca.markets/us/reference/createjournal) · [Local Currency Trading](https://docs.alpaca.markets/us/docs/local-currency-trading-lct)

Each ledger snapshot records pending, settled, returned and reversed amounts separately. Only settled principal contributes to the net. The replay shows a pending deposit settle and later return, and an executed cash journal later appear as `correct`. The latter represents cancellation of the original journal in this projection. Any replacement is a separate record. The documented JNLC v2-only `activity_created` state falls outside this settlement mapping. The fixture verifies a typed stop until separate settlement evidence is available. The snapshots are cumulative contributions per record, so a return or reversal removes the prior settled effect without applying a second debit to this net. This is a fixed-fixture comparison of history and ledger, with no balance or settlement claim about live accounts.

A full ten-row page or an oversized body fails the rehearsal instead of certifying partial coverage. A denied read stops without retry. API grants for Funding and the applicable account population, rail eligibility, enabled currencies, and live sandbox behavior remain deferred. The fixture sends no live requests and performs no mutations. [Broker credential permissions](https://docs.alpaca.markets/us/docs/credential-management)

## Funding Wallets and Instant Funding

The installed `broker-availability-rehearsal` uses synthetic observations and exact USD cents. A wallet deposit contributes nothing while pending or after failure. Once complete it increases settled cash. An Instant Funding credit increases provisional buying power while settled cash stays fixed. Settlement moves the same amount to settled cash and leaves total funding buying power unchanged. Canceling an unsettled Instant Funding credit removes its provisional amount without changing settled cash.

The fixtures reuse the same reference across both products, check exact balances after each transition, and reject duplicate or out-of-order changes. The wallet reversal is an explicitly fictional compensating ledger adjustment against a completed deposit. It removes that deposit’s balance contribution while preserving the original wallet transfer’s terminal status. Instant Funding cancellation and wallet adjustment leave the other product’s contribution intact. The model tracks funding only. It excludes spending, margin, fees, FX, and the debit that can arise when a customer spends an instant credit before cancellation.

| Product | Sandbox evidence and enablement |
| --- | --- |
| Funding Wallets | **Project enablement unverified.** Confirm the account is onboarded and can retrieve its funding wallet before a separately authorized demo deposit. Alpaca documents a sandbox demo deposit and excludes end-to-end testing via US local rails. [Wallet guide](https://docs.alpaca.markets/us/docs/funding-wallets) · [Wallet lookup](https://docs.alpaca.markets/us/reference/getfundingwallet) |
| Instant Funding | **Project enablement unverified.** Alpaca documents sandbox enablement through sales or customer success. Confirm this product’s grant independently, including any partner limit or settlement account requirements. [Instant Funding](https://docs.alpaca.markets/us/docs/instant-funding) · [Sandbox enablement](https://docs.alpaca.markets/us/v1.1/docs/instant-funding-1) |

The installed fixture makes no HTTP requests. All credits, failures, settlements and reversals are local simulations.

## Crypto wallet addresses and transfer history

The installed `broker-crypto-wallet-rehearsal` makes scripted account-scoped GETs only. `/v1/accounts/{account_id}/wallets` is sent with an empty query. The documented `asset` filter can provision an address, so the rehearsal always omits it. Returned addresses are opaque metadata alongside `chain`, creation time, and an asset label when supplied. The decoder preserves a missing asset. The `chain` field identifies the network family and does not by itself establish the network environment or token contract. [Wallet listing](https://docs.alpaca.markets/us/reference/listcryptofundingwallets-1)

`/v1/accounts/{account_id}/wallets/transfers` supplies UUID, chain, asset, direction, decimal amount and status. Separate scripted snapshots show the same transfers move from processing to complete or failed. Unknown statuses keep their spelling. The fixture supports the ETH and SOL chain identifiers and a USDC-only transfer projection, using exact integer millionths. It checks one millionth, an amount above floating-point integer precision after scaling, and rejects extra fractional places without rounding. Other chains and assets return typed errors in this narrow model. [Broker transfer history](https://docs.alpaca.markets/us/reference/listcryptofundingtransfers-1)

Alpaca documents Ethereum Sepolia and Solana Devnet for USDC sandbox examples. Actual Crypto Wallets enablement requires Alpaca and remains unverified for this project. The installed rehearsal uses fictional addresses and local responses. Address creation, signing, transaction submission, and any movement of assets are outside this scope. [Crypto Wallets guide](https://docs.alpaca.markets/us/docs/crypto-wallets-api)

## Rebalancing portfolio and run reports

The installed `broker-rebalance-rehearsal` makes scripted GETs to the portfolio and run detail routes. The portfolio decoder requires the requested ID, distinct asset or cash buckets and an exact total of 100%. It parses decimal percentages to exact fractions. The fixture accepts up to six fractional digits as a local input choice. Cash has a null symbol. [Portfolio detail](https://docs.alpaca.markets/us/reference/get-v1-rebalancing-portfolios-portfolio_id)

The fixture takes fictional position values and cash in cents at a single observation time. Drift is actual share of equity minus target, including holdings with a zero target. Arithmetic stays exact. Per-item display rounds to the nearest basis point with ties to even. Rounded rows may not add to the exact total. This is a read-only drift report. It does not evaluate triggers or create orders. [Target and drift rules](https://docs.alpaca.markets/us/docs/portfolios)

Run reports verify run, account and portfolio identity. They distinguish queued, in progress, adjusted and successful completion, cancellation, error and timeout. Unfamiliar states retain their original text. The partial-completion fixture checks executed and skipped counts and separately calculates remaining drift from a later synthetic holdings snapshot. Run status and reported counts alone do not establish that the account reached its targets. [Run detail](https://docs.alpaca.markets/us/reference/get-v1-rebalancing-runs-run_id) · [Run lifecycle](https://docs.alpaca.markets/us/docs/runs)

The fictional account is assumed fully disclosed, USD-denominated, funded with positive equity, tradable, unrestricted from liquidation-only status, and free of crypto positions. The fixture checks equity and uses the other eligibility requirements as scenario assumptions. Live eligibility must be verified separately. [Account requirements](https://docs.alpaca.markets/us/docs/runs)

Project sandbox availability is unverified. Alpaca documents correspondent enablement and support for fully disclosed accounts with fractionable, tradable US equities and cash. Discretionary subscriptions have a separate permission requirement. The fixture uses no credentials, live holdings, subscriptions or execution routes. [Product compatibility](https://docs.alpaca.markets/us/docs/portfolio-rebalancing) · [Subscription permissions](https://docs.alpaca.markets/us/reference/post-v1-rebalancing-subscriptions)

## IPO discovery and account eligibility

The installed `broker-ipo-rehearsal` reads a scripted `GET /v1/ipos` page and follows the opaque continuation with one explicit second read. Two offerings can share a ticker. Details use the opaque offering reference as one encoded path segment and check the returned identity. The projection reads reference, name, optional ticker, offering type, availability, indicated price bounds as decimal text, `no_new_orders`, and the optional withdrawal-window expiration timestamp. The expiration is display metadata. It does not open a window or establish account eligibility. [List offerings](https://docs.alpaca.markets/us/reference/listipoofferings) · [Offering detail](https://docs.alpaca.markets/us/reference/getipooffering)

Account evidence comes from the synthetic scenario. The same open offering can be displayed to a restricted account or one with unknown eligibility. A closed offering stays closed for an otherwise eligible account. An offering can still report `available` during the withdrawal window while `no_new_orders` prevents new entry. The fixture also distinguishes a partner read denial from an account restriction. [Offering windows and errors](https://docs.alpaca.markets/us/docs/us-ipos-initial-public-offerings-1)

Alpaca documents correspondent enablement through Customer Success, sufficient read scope, and separate account eligibility and FINRA 5130/5131 acknowledgments for participation. Project sandbox access and effective grants remain unverified. A Conditional Offer to Buy is a separate account-scoped write. Offering discovery and local labels have no subscription, allocation or order effect. The rehearsal sends only scripted GETs and runs no live requests. [Enablement and prerequisites](https://docs.alpaca.markets/us/docs/us-ipos-initial-public-offerings)

## Fully Paid Securities Lending reporting

The installed `broker-lending-rehearsal` reads scripted account snapshots through `GET /v1/accounts/{account_id}`. It checks account identity and distinguishes an unreported US FPSL status, active enrollment, inactive status, and unfamiliar values. Inactive can reflect ineligibility, missing tier, or unenrollment. An absent status offers no evidence of active participation. The fixture observes status changes without enrolling or modifying the account. [Account schema](https://docs.alpaca.markets/us/reference/getaccount)

| Role | Product prerequisites |
| --- | --- |
| Fully disclosed customer | Alpaca checks country and financial or investing-experience eligibility. The flow requires the applicable customer agreement and opt-in. Settled US equities that are fully paid or excess to margin debit may qualify. Active enrollment does not guarantee loans. [Fully disclosed guide](https://docs.alpaca.markets/us/docs/fpsl-integration-guide-for-fully-disclosed) |
| OmniSub | FPSL and OmniSub correspondent configuration are separate. The customer subaccount is the enrollment role; the main account supports oversight, not customer enrollment. The partner agreement covers the arrangement. [OmniSub guide](https://docs.alpaca.markets/us/docs/fpsl-integration-guide-for-omnisub) |

Daily loan history and account analytics use the same explicit inclusive start and exclusive end. The fixture compares customer and partner amounts independently as exact decimal fractions, including a sub-cent correction. An uncalculated accrual, a continuation token, or a duplicate dated symbol row stops reconciliation. This rehearsal accepts the current reference's decimal-string format and uses a single complete scripted page. It compares reported accruals rather than estimating interest from rates or treating totals as posted cash. [Daily loan history](https://docs.alpaca.markets/us/reference/get-v1-list-fpsl-loans) · [Account analytics](https://docs.alpaca.markets/us/reference/get-v1-fpsl-analytics-account-loans)

Monthly paid interest is documented through `GET /v1/accounts/activities/INT`. The rehearsal defers monthly payout and PDF statement reconciliation, tier reads, pagination beyond one complete page, and account-status events. The guide says FPSL status events are absent in sandbox and recommends polling account status there. Project enablement, reporting grants, and live document coverage remain unverified. Enrollment, tier changes and opt-out are outside the example. [Reporting and sandbox notes](https://docs.alpaca.markets/us/docs/fpsl-integration-guide-for-fully-disclosed)

## Issuer tokenization status trace

The installed `broker-tokenization-rehearsal` reads a fictional issuer catalog in the documented `tokens` format. A mapping contains an underlying equity symbol, a token symbol and supported networks, scoped to the issuer supplying the catalog. Different tokens for the same underlying can have different networks. The fixture checks the issuer and full mapping before accepting a request snapshot. It uses no wallet addresses or custody instructions as routing inputs. [Issuer catalog and custody mapping](https://docs.alpaca.markets/us/docs/tokenization-guide-for-issuer)

| Role | Documented responsibilities and prerequisites |
| --- | --- |
| Issuer | Onboards with Alpaca, integrates Broker API, and designates its Alpaca account for underlying securities. Supplies account linking and asset metadata, and owns on-chain mint or redemption and issuer callbacks. Issuer endpoints require the credential scheme agreed during onboarding. A dynamic custody account lookup can apply when underlyings are held in different accounts. |
| Alpaca / Broker | Coordinates the account link and tracks the tokenization request separately from its movement of underlying shares between the authorized participant and issuer accounts. Broker reads are account-scoped and require the appropriate access. |
| Authorized participant | Registers with the issuer, integrates Broker or Trading and uses an Alpaca account in its own name. The documented handshake links issuer and Alpaca accounts through Alpaca's integration team. Broker request history is a read path. |

The fixture asserts one scripted `GET /v1/accounts/{account_id}/tokenization/requests/{tokenization_request_id}` per observation and checks the returned request UUID. The synthetic trace shows a pending request and pending shares, the same request still pending after the share transfer reports completed, and a separately rejected request with no transfer status. Missing transfer status remains absent. Neither request status alone nor the asset mapping proves ownership, settlement or posting. The Broker list route offers filtered history and is inventoried here. Pagination and alternate identifiers are deferred. [Request detail](https://docs.alpaca.markets/us/reference/gettokenizationrequestbyidbroker) · [Request history](https://docs.alpaca.markets/us/reference/gettokenizationrequestsbroker) · [Authorized participant prerequisites](https://docs.alpaca.markets/us/docs/tokenization-guide-for-authorized-participant)

Project sandbox access, partner enablement and linked account grants remain unverified. The fixture sends no live requests and performs no account linking, issuance, redemption, custody or asset movement.

## EU sandbox account lookup

The installed `broker-eu-account-rehearsal` requires explicit EU sandbox AuthX and Broker origins. It uses one scripted EU account GET and checks identity and status. Missing, mixed-region and mixed-environment origins stop before dispatch. A denial or redirect stops without fallback. See the [EU capability comparison](../../docs/alpaca-eu-broker-capabilities.md) for documented hosts, account requirements, instruments, funding, feeds and deferred access.

## UK sandbox account lookup

The installed `broker-uk-account-rehearsal` requires the documented UK sandbox AuthX and Broker origins. It checks account identity and status through one scripted UK GET. Missing, EU, US and mixed pairs fail before dispatch. A UK read denial or redirect stops after one GET. The [UK capability inventory](../../docs/alpaca-uk-broker-capabilities.md) records UK-specific credentials, onboarding, instruments, funding, identifiers, and feeds.

## India GIFT City blocked symbols

The installed `broker-gift-city-rehearsal` reads a fictional Broker catalog and blocked-symbol list from separate scripted GIFT City sandbox surfaces. It checks blocked, allowed-by-list and unknown symbols, with ordinary asset status reported independently. See the [GIFT City inventory](../../docs/alpaca-gift-city-broker-capabilities.md) for regional hosts and deferred access.

## FIX 4.2 profile fixtures

The installed `broker-fix-profile-rehearsal` checks a small set of synthetic FIX frames. The [FIX profile inventory](../../docs/alpaca-fix42-profile.md) records the message matrix, provisioning boundary, Haskell candidates and offline peer plan. There is no live session in the installed suite.

## Full offline verification

From this package directory run `bash ../alpaca-broker-authx/scripts/offline.sh bash scripts/verify-installed.sh`. This command installs the Accounts source archive and runs its seven account cases and the onboarding, order-history, reporting, funding history, funding availability, crypto wallet, rebalancing, IPO, lending, tokenization, EU account, UK account and GIFT City rehearsals. Broker Accounts CI runs the same installed fixtures while rebuilding the [composed AuthX consumer](../alpaca-broker-boundary/README.md) from three archives. US Broker sandbox access is pending. A live read requires separate maintainer authorization.

## Specialist Broker integration review

The installed archive suite replays each specialist product below and the #41 funding ledger baseline. The shared decimal parser returns an unscaled integer and a fractional digit count. Each consumer still sets its own unit and validation policy. The funding ledger requires positive USD amounts at cent precision before applying direction. USDC history requires positive amounts at six fractional places or fewer. Rebalance weights are exact percentages and lendable interest is signed, including sub-cent corrections. Funding availability already takes integer USD cents. IPO prices remain decimal text, and ITN quantities are outside the status projection.

Lifecycle types stay local to their products. Wallet settlement changes cash, while Instant Funding can change buying power before settlement. Crypto transfer completion represents a different event from rebalance completion, and an adjusted rebalance can leave residual drift. IPO offering availability and account eligibility are independent. FPSL enrollment status carries no accrual or payout guarantee. The ITN request and underlying-share transfer states can differ. These distinctions would be lost in a shared lifecycle enum.

Each case below scripts a forbidden read for the named role or scope and asserts the request path and exact count. The fictional 403 means the read was denied. It supplies no evidence about the broker's real entitlement rules, the product lifecycle, or customer eligibility. The same credential is never assumed to cover another role.

| Product | Denial replay | Ship or defer |
| --- | --- | --- |
| Funding Wallets (#42) | Customer wallet lookup returns 403 through the partner read transport. | Ship the offline deposit and ledger-adjustment rehearsal. Defer live wallet reads and rail behavior until the customer account is onboarded and its enablement is confirmed. |
| Instant Funding (#42) | Partner reconciliation report returns 403 independently of the wallet lookup. | Ship the offline provisional-credit and settlement rehearsal. Defer live reporting and settlement pending product enablement and confirmed partner settlement accounts. |
| Crypto Wallets (#43) | Customer wallet listing and transfer history each return 403. | Ship the offline query-free address and USDC history slice. Defer live reads until the wallet grant and supported chains are verified. |
| Rebalancing (#44) | Report read for the account-scoped run returns 403. | Ship the offline allocation, drift and adjusted completion report. Defer live reads pending correspondent enablement and account eligibility. Order generation is outside this slice. |
| IPO (#45) | Partner offering detail returns 403. A separate local fixture represents a restricted account with a visible offering. | Ship the offline discovery and window report. Defer live discovery pending read scope. Participation requires separate account and partner checks. |
| FPSL (#46) | Fully disclosed and OmniSub customer status reads return 403 for their respective account routes. A distinct OmniSub main oversight history read also returns 403. | Ship the offline status and accrual checks. Defer live status and reporting pending the applicable enrollment model, read grants and statement evidence. |
| Instant Tokenization Network (#47) | Issuer and authorized participant each receive a 403 on their own account-scoped status read. | Ship the offline asset mapping and status trace. Defer live status until partner onboarding, account links and scoped access are verified. |

All decisions refer to the installed examples in this repository. No SDK release or live partner access is implied. The documented routes for the new funding denial fixtures are the [wallet lookup](https://docs.alpaca.markets/us/reference/getfundingwallet) and [Instant Funding report](https://docs.alpaca.markets/us/reference/get-v1-instant-funding-reports).

## Regional origin selection review

The installed archive suite runs the EU, UK and GIFT City rehearsals and the region-by-host negative matrix. The [regional routing review](../../docs/alpaca-regional-selection.md) records independent sandbox deferrals and explains which eligibility and product decisions remain regional.
