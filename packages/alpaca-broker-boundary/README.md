# Broker and AuthX boundary review

This private installed consumer links the public libraries from the AuthX and Broker Accounts source archives. Its only Broker operation is an account-by-ID lookup through a scripted US sandbox transport.

| Responsibility | Owner and behavior |
| --- | --- |
| Partner identity and token lifetime | One AuthX client owns the correspondent, paired origins, credentials, private cache and single in-flight refresh. Accounts under that correspondent reuse the client. A separate client owns a different correspondent or credential configuration. |
| Account selection | The caller passes a UUID for each read. Accounts builds the path and checks the response identity. The adapter copies the operation path and query to a freshly authorized GET. It keeps the origin, headers and redirect policy from AuthX. |
| Denial, expiry and retries | Each explicit lookup requests authorization at point of use. Exact expiry elects a new exchange. A failed exchange stops before the GET. A failed Broker GET returns its typed lookup result. Neither transport retries, follows redirects or replays a denied operation. |
| Pagination | Fetching another requested page is a separate GET. Order and fill histories have their own cursors and three-page budgets. The account list checks for progress at inclusive boundaries; an advancing cursor has no library-wide page cap. A caller that needs a total GET budget must enforce it at its transport. This consumer performs a single lookup per read. |
| Events and reports | Each onboarding replay owns its account projection, event IDs and reconnect budget for one correspondent and stream. A reconnect replays an overlap inside that scope. Reporting's fixture bearer checks the handoff to a credential-free storage GET. Neither example owns a second token cache. |
| Trading and Connect | Trading paper keys and Connect end-user grants have separate ownership and lifetimes. Neither is an input to the partner AuthX consumer. |

## Offline evidence

The build extracts the AuthX, Accounts and consumer archives into fresh sibling directories. Stack installs from that extracted project. From an empty run directory the verifier executes the earlier account, event, history and reporting examples and then the composed consumer. Its exchanges are ordered and counted. Account A is active at fake second 0. Account B is rejected at second 9 using the same bearer. At second 10, exactly one refresh supplies the replacement bearer. Mismatched correspondents and origins leave the issuer count unchanged with a cold, warm or expired cache. An A lookup receiving B fails identity validation. Both HTTP 403 and 429 stop after one GET. At second 20 a failed refresh reaches no Broker transport. The fixture accepts only a fixed output line.

From this directory with the locked dependencies prepared, run:

```sh
bash ../alpaca-broker-authx/scripts/offline.sh bash scripts/verify-archives.sh
```

## Sandbox evidence

No live sandbox surface was verified for this review. Token issuance, grants, real account reads, events, document storage and provider retry behavior remain deferred. The endpoints and limits above were exercised with injected transports, a fake clock and fictional accounts. The [US Broker inventory](../../docs/alpaca-us-broker-sandbox.md) records the documented operations and prerequisites for any separately authorized sandbox check.
