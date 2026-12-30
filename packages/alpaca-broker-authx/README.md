# Alpaca US Broker AuthX

This standalone package implements the offline AuthX handoff from [roadmap issue #35](https://github.com/black-belt-badger/black-belt-badger/issues/35) and the [merged US Broker inventory](https://github.com/black-belt-badger/black-belt-badger/blob/7b145b80d0b6f4cc15e713c7c4bcf71f161ed171/docs/alpaca-us-broker-sandbox.md#offline-authx-handoff). It lives under `packages/alpaca-broker-authx`. The library exports `Alpaca.Broker.AuthX`, and the `contracts` test suite exercises that exposed module as a consumer.

Configure a client with a correspondent, credentials, and the exact paired HTTPS origins for `Sandbox` or `Production`. `origins` supplies the canonical pair. Each client owns a private cache and tokens, including when two clients are configured with identical values. Use a fresh client when rotating credentials or changing correspondent or environment. Fixtures default to sandbox and exercise production configuration solely through the synthetic transport.

`acquireToken` submits a single form POST with `grant_type=client_credentials`, `client_id` and `client_secret`. An injected transport receives an `http-client` request and returns the first final status and response body. There is no network transport in the package. Treat this callback as trusted and handle its input as sensitive. A future adapter must reject redirects, enforce the request deadline and body limit while receiving data, and perform one attempt. [US authentication guide](https://docs.alpaca.markets/us/docs/authentication) · [Issue tokens reference](https://docs.alpaca.markets/us/reference/issuetokens)

The injected clock reads monotonic nanoseconds through STM. Lifetimes are measured conservatively from refresh election and expire at the exact deadline. The local response limits are 16 KiB, 8 KiB for the bearer, and 1–3,600 whole seconds of lifetime. A delayed response at or after its expiry fails. Overlapping callers share the owner's result, and cancellation of the owner wakes attached callers with `RefreshInterrupted`. Cancelling a waiter leaves the owner in place. A later explicit acquisition may try again after failure. The request asks the transport for a one-second response timeout. The scripted transport controls completion, and there is no internal timer or retry. Provider quotas and literal audience values remain unspecified.

For a new Broker operation, `acquireBrokerRequest` checks the requested correspondent and Broker origin before consulting the cache or exchanging credentials. It returns a fresh authorized request template. When the caller already holds a token, `authorizeBrokerRequest` validates the exact Broker origin, correspondent, owning client and current expiry before producing a request template with the bearer header and redirects disabled. Supply the intended operation path, method and query on that template and preserve its destination and headers. Obtain it at the point of use so an application does not retain a prepared request past expiry. Raw requests returned from this function are sensitive and must stay out of logs. Package errors contain only typed categories.

## Offline replay

Use Linux with `unshare`, `ip`, Stack 3.11.1, GHC 9.10.3, Cabal 3.16.1.0 for the local source archive, a prepared Stack root for LTS 24.67 and writable external scratch. Run from this package directory. The helper verifies the interfaces and both route tables before executing its arguments.

```sh
set -eu
export STACK_ROOT=/media/marek/Expansion/work/haskell/.stack
scratch=$(mktemp -d /media/marek/Expansion/work/alpaca-broker35.Pt8mDki1/replay.XXXXXX)
export TMPDIR="$scratch"
mkdir "$scratch/checkout"
cp -a README.md alpaca-broker-authx.cabal stack.yaml stack.yaml.lock scripts src test "$scratch/checkout/"
cd "$scratch/checkout"
bash scripts/offline.sh stack --system-ghc --no-install-ghc --lock-file error-on-write \
  --jobs 2 test >"$scratch/checkout.log" 2>&1
if grep -q AUTHX_PRIVATE_ "$scratch/checkout.log"; then exit 1; fi
bash scripts/offline.sh cabal sdist --output-directory="$scratch"
sha256sum "$scratch/alpaca-broker-authx-0.1.0.0.tar.gz"
tar -xf "$scratch/alpaca-broker-authx-0.1.0.0.tar.gz" -C "$scratch"
(
  cd "$scratch/alpaca-broker-authx-0.1.0.0"
  bash scripts/offline.sh stack --system-ghc --no-install-ghc --lock-file error-on-write \
    --jobs 2 test >"$scratch/archive.log" 2>&1
  if grep -q AUTHX_PRIVATE_ "$scratch/archive.log"; then exit 1; fi
)
```

## Token management review (#63)

A configured `Client` owns the cache and the in-flight refresh. Its scope is the immutable environment, correspondent, credentials and client instance. Reuse that client across authorized reads for accounts under the same correspondent. The account ID belongs to the Broker operation. Rotating credentials or changing environment or correspondent requires a fresh client. Separate instances with identical configuration also have separate caches.

The concurrent contract seeds at fake time 0, releases eight overlapping callers at exact expiry 10 and repeats at expiry 20. Each wave checks that seven callers joined the owner before allowing the exchange to complete. The expected total is three exchanges including the seed. The isolation and redaction cases check other hosts, clients, and correspondents and render typed failures with synthetic credential markers excluded.

Connect represents end-user delegated consent. Its grants, tokens, lifecycle and storage require a separate client and scope. The partner-service cache in this package serves only the paired US Broker origin. These results come from injected clocks and transports. Sandbox token issuance and partner entitlements remain deferred.

## Maintainer handoff

Cabal produces the source archive for local replay. Stack's release-oriented source check requires license metadata. The maintainer owns repository placement, publication metadata and release decisions, the network adapter, the separately scoped JWT assertion option, and any Broker Accounts or other API operations. Trading and Connect are outside this client.

A future manual sandbox smoke run needs separate maintainer opt-in and confirmation of the US sandbox correspondent, restricted credentials, and pinned sandbox origins. The #34 budget allows at most one token exchange if needed, with a five-second deadline, zero retries and zero redirects. A separately implemented and approved read-only account handoff may add one sequential lookup of a pre-existing, isolated synthetic account with the exact grant and expected result confirmed first. Stop on 429, zero reported headroom, timeout, redirect, access denial, unexpected data or other failure. Record only the outcome, counts and applicable rate-limit headers. Keep load tests local.
