# Which archives did the caller use?

The joint consumer tests one [external executable](caller/Main.hs) against
the released Ollama and SEC/EDGAR families. A passing program alone cannot
distinguish the two same-version substitutions here.

## Replay

Use Linux with GHC 9.10.3, cabal-install 3.16.1.0, Stack 3.11.1, curl, OpenSSL,
iproute2, util-linux, C++17, cmark-gfm and Pandoc. Start at the BBB repository root. Choose a new
directory on a filesystem with room for multiple Cabal stores.

```sh
work=$(mktemp -d)
(cd checks/joint && stack --system-ghc --no-install-ghc --lock-file error-on-write build joint-verifier)
bin="$(cd checks/joint && stack --system-ghc --no-install-ghc --lock-file error-on-write path --local-install-root)/bin/joint-verifier"
"$bin" prepare "$work/joint"
unshare -Urn sh -ec '
  ip link set lo up
  exec "$1" replay "$2"
' joint "$bin" "$work/joint"
```

The separate Stack plan locks `archive-inventory`,
`cabal-origin` and `interactive-process` at the verified tools revision. The replay verifies
origins and installed receipts before exercising the executable. Its TLS
peer creates disposable certificates using OpenSSL and never connects upstream.
Preparation fetches GitHub exports by commit, runs `cabal sdist`, updates a
per-run signed Hackage index and downloads sources. It verifies and runs the
[tagged Client's probe builder](https://github.com/black-belt-badger/ollama-client/blob/5ae4cdf/tools/build-grammar-probe)
to compile the pinned llama.cpp b12734 grammar tools in the temporary directory.
The structured output checks need neither a model nor a server. No sibling
checkout is needed. The [hosted job](../../.github/workflows/joint.yml) shows
how to create the network namespace on runners without unprivileged user
namespaces. Haskell builds and tests require only loopback.
Cabal 3.16.1.0 refused cached
tarballs with `--offline` in the initial check, so the namespace enforces
isolation for the whole replay, including the compiler and test executables.

The [input pins](inputs.json) record the source and Cabal file SHA-256 values
separately. The signed index state is `2026-12-28T02:40:38Z`, after the
[Ollama](https://github.com/black-belt-badger/ollama-api/issues/25) and
[EDGAR](https://github.com/black-belt-badger/sec-edgar-client/issues/5) releases.
All six descriptors at this state match their bundled files (revision 0).
The two API candidates have different archive and descriptor hashes from the
releases. Their library source trees match the releases byte for byte. The
changes cover tests, fixtures, documentation and packaging. This makes a
stale build particularly easy to mistake for the right build.

## Dependency map at 28 December 2026

| Consumer and manifest | Direct family requirements | Source selected by its Stack lock |
| --- | --- | --- |
| [Ollama Client](https://github.com/black-belt-badger/ollama-client/blob/5ae4cdf/ollama-client.cabal) | API >=0.1.3.0 and <0.2 | [Git API fb718db](https://github.com/black-belt-badger/ollama-client/blob/5ae4cdf/stack.yaml.lock) |
| [Ollama Demo](https://github.com/black-belt-badger/ollama-demo/blob/abc5521/ollama-demo.cabal) | Workflows use API >=0.1.3.0 and <0.2 and Client >=0.1.0.0 and <0.2. The CLI uses the workflows and Client. | [Git API fb718db and Client 5ae4cdf](https://github.com/black-belt-badger/ollama-demo/blob/abc5521/stack.yaml.lock) |
| [EDGAR Client](https://github.com/black-belt-badger/sec-edgar-client/blob/1ae3322/sec-edgar-client.cabal) | Public library via private `client-internal` to API >=0.1.0.0 and <0.2 | [Git API 175c0dc](https://github.com/black-belt-badger/sec-edgar-client/blob/1ae3322/stack.yaml.lock), earlier than release b8e7c37 |
| [EDGAR Demo](https://github.com/black-belt-badger/sec-edgar-demo/blob/04da044/sec-edgar-demo.cabal) | Library uses API 0.1.0.*. CLI uses API and Client 0.1.0.*. | [Hackage API and Client 0.1.0.0, rev 0](https://github.com/black-belt-badger/sec-edgar-demo/blob/04da044/stack.yaml.lock) |
| [Joint caller](caller/package.yaml) | Ollama API 0.1.3.0, Ollama Client and both EDGAR libraries 0.1.0.0 | Separate Cabal project. All four public libraries are direct dependencies. |

The EDGAR Demo lock identifies Cabal file hashes and Pantry trees. Use the
archive hashes for package bytes. Cabal resolves independently of these Stack
pins. The external release plan uses four secure Hackage `repo-tar` sources.
Only the named API becomes a `local-tar` in each replacement. The affected
Client still comes from Hackage and must acquire a new unit ID. The other
family and Aeson must retain their IDs. The replay pins QuickCheck 2.15.0.1
and optparse-applicative 0.18.1.0 to use the same dependencies as the suites.

## Evidence and controls

Each external project gets the same caller and a fresh build directory and
store seeded with third-party dependencies only. [Verification](JointOrigin.hs)
checks the compiler, public and private dependency edges, exact versions,
source kind, repository or local path, descriptor and archive bytes. It
compares the plan with installed library receipts. The executable runs from
the plan's own binary path. No source directory from a supplier is on its
import path.

1. Build the release, then substitute [Ollama API 6fc7bf3](https://github.com/black-belt-badger/ollama-api/commit/6fc7bf34e9cbd6cfb976dc8347d0263f0c2aa8ab) and [EDGAR API 3e41e1d](https://github.com/black-belt-badger/sec-edgar-api/commit/3e41e1dfa0aa2d1270cf6b89cd3825e1e67b170b) separately.
2. Deliberately omit both substitutions in a fresh control project. Run the
   caller successfully and verify the release plan. Require a source mismatch
   for each candidate claim. Restore each archive in its own project and
   require the original candidate units again.
3. In a separate project, add the three [Hekate libraries at 1416779](https://github.com/black-belt-badger/hekate/tree/1416779d15bd5c4c035f8369939a133eb3573df0/packages)
   to the executable's dependencies. Build with Aeson 2.2.5.1. Repeat the
   solve with 2.3.3.0 and require the specific Ollama Client conflict.
4. Unpack each set of six verified archives into a fresh suite project.
   Build all components and run all seven suites for the releases and both
   substitutions. Reject pending tests. These plans use unpacked local sources
   to expose tests. The separate executable projects above establish installed
   consumption.

The replay limits build time by disabling optimization except for Aeson and
Ollama API. Both use Cabal's normal `-O1`. With every package at `-O0`, the
released API's 16,000-digit timestamp test exceeded its 64 MiB allocation
budget. Optimizing only the API still failed. Optimizing both passed the
same seed with the original budget and assertions.

Keep `units.json`, each project's `cabal.project`, `dist-newstyle/cache/plan.json`,
`build.log`, the three `tests-*/test.log` files and `hekate-conflict/solver.log`
under `$work/joint` for review. Full logs and plans include local paths.
When trying a new supplier, change its commit and independently reviewed
sdist and descriptor hashes in `inputs.json`. Keep the caller fixed. Edit
`caller/package.yaml` and regenerate with Hpack only when changing the
application's own requirements.

## Behavior and failure interpretation

The caller checks that `829224` and `0000829224` compare equal and render as
`0000829224`. Empty, zero, mixed, overlong and non-ASCII inputs must fail.
The [loopback scenario](JointWire.hs) connects the existing [Ollama interim test](https://github.com/black-belt-badger/ollama-client/blob/5ae4cdf/test/ClientSpec.hs#L509-L522)
and [EDGAR informational test](https://github.com/black-belt-badger/sec-edgar-client/blob/1ae3322/test/ClientSpec.hs#L227-L235).
Send 102 and then the final response on the original connection. Read through
close and check the listening socket after process exit. Each case must have
one application request and one connection. EDGAR's CONNECT sets up the local
TLS tunnel. The fixture never forwards it.

| Public call | Final 200 | Final 429 with a non-JSON body |
| --- | --- | --- |
| Ollama single Chat | Final assistant content `Hello!` | `UnexpectedStatus 429`, phase `OpenThroughHeaders`, `ReceivedStatus 429`, no cleanup failure |
| EDGAR ticker table | Unique TEST issuer with the normalized CIK | `ResponseError (UnsuccessfulStatus …)` with code 429 and reason `Fixture limit` |

A compile failure can expose a changed export, type or instance used by the
caller, including CIK equality or the client's error equality. A wrong body,
interim status, changed error or second request is a behavioral failure even
if the program still compiles. A source mismatch invalidates the run before
any compatibility claim. The check covers the exercised public surface only.

Hekate split into shared, client and server packages after the [original
archive check](https://github.com/black-belt-badger/hekate/blob/dcde283/scripts/package.sh).
All three accept Aeson 2.*. The released Ollama Client requires 2.2.*.
The forced 2.3.3.0 conflict therefore occurs before compilation, with no
evidence of an API, instance or runtime failure. The probe uses a post-release
index in its own project and leaves Hekate's earlier index and bounds intact.
[Hekate #13](https://github.com/black-belt-badger/hekate/issues/13), its
prerequisites, live calls and publication remain separate.

## Offline failure controls

Use a threaded Linux build with pidfd support. The verifier uses the shared
`interactive-process` runner to stop owned process groups and reap their
leaders. A direct INT or TERM cancels the phase. Build commands have a
30-minute per-command deadline. The wire exchanges retain their ten-second
deadline. The runner allows up to five seconds for reaping and handle cleanup
after a stop attempt. The caller treats every unsuccessful phase as
incomplete and accepts a replay only with exit zero and its final PASS.

```sh
(cd checks/joint && stack --system-ghc --no-install-ghc --lock-file error-on-write test joint-verifier)
timeout -k 2s 25s perl checks/joint/cancellation.pl "$bin"
```

The tests cover directed INT and TERM during preparation with a live child
and grandchild, a deadline with a TERM-resistant worker, and preservation of
Cabal's exit status with readable and missing build logs.
The solver control reads one regular-file snapshot of up to 1 MiB. Missing,
nonregular and oversized logs retain the solver exit status as the primary
diagnostic. The offline suite includes a solver log replaced by a held-open
FIFO, with a two-second watchdog for the diagnostic.
