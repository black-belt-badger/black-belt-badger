# Replay an issue through main CI

If an issue closes two seconds before the push workflow starts, what evidence
could establish that the landed code passed? Try the three recorded examples
from the repository root with Stack 3.11.1 and GHC 9.10.3.

```sh
stack test
stack run workflow-replay
stack run workflow-replay -- --tools-56
```

Stack may download build dependencies on the first run. The executable itself
uses only local files and needs no credentials. With no arguments it prints
18 verdicts in order. The second command-line mode adds a separate nine-case
walkthrough. Both modes exit nonzero if an expectation fails.

## Inspect the evidence

| Example | Public source | What to try |
| --- | --- | --- |
| [Ollama Client](fixtures/ollama-client.json) | [Issue 103](https://github.com/black-belt-badger/ollama-client/issues/103), [merge 104](https://github.com/black-belt-badger/ollama-client/pull/104), [push](https://github.com/black-belt-badger/ollama-client/actions/runs/51344521524) | Reverse the two parents. The replay asks for reconciliation. |
| [SEC/EDGAR API](fixtures/sec-edgar-api.json) | [Issue 29](https://github.com/black-belt-badger/sec-edgar-api/issues/29), [squash 30](https://github.com/black-belt-badger/sec-edgar-api/pull/30), [push](https://github.com/black-belt-badger/sec-edgar-api/actions/runs/51411688190) | Only the base should be the parent. Substituting the PR head loses that evidence. |
| [Verification Tools](fixtures/haskell-verification-tools.json) | [Issue 56](https://github.com/black-belt-badger/haskell-verification-tools/issues/56), [merge 60](https://github.com/black-belt-badger/haskell-verification-tools/pull/60), [push](https://github.com/black-belt-badger/haskell-verification-tools/actions/runs/52821451762), [next merge](https://github.com/black-belt-badger/haskell-verification-tools/pull/61) | Inspect the interval between closure and the last of six jobs finishing. |

The examples reconstruct a plan from public PR metadata and the head tree.
The observation uses the landed commit, ordered parents, tree and push attempt.
Each example models the tip at the time of the successful run. Times are UTC.
These are historical reconstructions. They cannot establish approval at merge
time, general branch protection, publication or current board state.

On 30 December 2026 Tools #56 closed at 19:15:57. The push began at 19:15:59.
The two status changes at 19:30:32 and 19:30:57 occurred while the last job was
still running. It finished at 19:33:00. The workflow recorded success at
19:33:01, before the final status change at 19:36:05. The walkthrough uses
these cutoffs to reconstruct in-progress observations. Board labels have no
authority over the verdict. Missing, failed, future and PR-head receipts are
deliberate controls. The later tip comes from PR #61.

## Evaluate a pair of local JSON files

Use the `plan` and `observed` objects in a fixture as the input format. For
example, with jq installed, run the following in a subshell.

```sh
(
  set -eu
  work=$(mktemp -d)
  sample=workflow-replay/fixtures/ollama-client.json
  jq '.plan' "$sample" > "$work/plan.json"
  jq '.observed | .checks = []' "$sample" > "$work/seen.json"
  stack run workflow-replay -- --verdict "$work/plan.json" "$work/seen.json"
)
```

Expect `integrated, push CI pending`. A successful evaluation returns zero
for **any** verdict. Read the verdict to decide what the supplied evidence
establishes. Invalid arguments, unreadable files and decoding errors fail the
command. The evaluator trusts its inputs and does not authenticate receipts.

1. Changed proposal identity requires `renew review`.
2. Missing integration evidence, a different tree, incorrect parentage or an
   advanced tip yields `reconcile integration`.
3. Require one observed CI push on the landed SHA with positive run and
   attempt numbers and ordered timestamps. Ambiguous attempts and failed
   pushes retain the historical `integrated, push CI pending` verdict.
4. Only that successful push within the observation window yields
   `verified main` for the supplied check.

### Git object identity

The JSON reader requires 40 hexadecimal digits for each Git object ID.
The pure `verdict` function also checks IDs supplied directly by callers.
It ignores hex letter case when comparing base, head, result, tip, trees,
ordered merge parents, the squash parent and CI run SHAs. Other fields,
including branch names, still use exact equality.

The base, PR head and landed commit must be three distinct objects.
A result that differs from the head only in case requires reconciliation.
Two attempts for the same landed SHA remain ambiguous even when one uses
uppercase. Forty zeros represent missing evidence and cannot establish a
match. The replay trusts the supplied repository and issue metadata, Git
history and run records. It does not look up objects or contact GitHub.

[Decision rules](src/Replay.hs) · [Examples and controls](src/Examples.hs) ·
[Plain output](test/plain.txt) · [Tools output](test/tools-56.txt)

The CLI flushes stdout before reporting success. A write or flush failure,
including a closed pipe, produces a diagnostic on stderr and exit status 1.
