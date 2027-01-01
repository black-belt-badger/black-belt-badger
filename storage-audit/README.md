# Who owns this space?

Before a large write, record who needs the resource and why. At handoff, say
what remains, who will check it next and what would release the hold. Apply the
same rule to a feature, a review and a ten-minute experiment.

Use [the launch and handoff command](HANDOFF.md) to create a v1 registration.
After handoff, [verify integration and preview holds](PREVIEW.md) with `storage-preview`.
The [confined removal checks](SCRATCH.md) run only in fresh disposable fixtures.
Before an expensive stage, [check the workstation profile and budget](CAPACITY.md).
The separate `storage-capacity` command coordinates concurrent starts.
`storage-audit` remains a read-only comparison of supplied snapshots.

This first pass compares two local snapshots. It cannot grant permission to
remove anything. It needs no credentials, Git commands or inspection of the
paths named in the snapshots. Keep real inputs and detailed reports private.

## The v1 register

See the [synthetic register](example/register.json) and matching
[inventory](example/inventory.json). One register covers a single host. Keep it
outside checkouts and scratch under private local state. Give remote runs their
own registers. An owner is responsible for the handoff even if a hook never
fires. Existing runs without a register remain visible.

The JSON object has integer `version` 1 and a `runs` array. Use an empty array
when no history was recorded. Each entry describes one logical run.

| Field | Meaning |
| --- | --- |
| `id`, `owner` | Unique local run ID and accountable contributor or launcher. Use the controller's logical run ID where available. |
| `work` | One nonempty `issue` or `experiment` identifier. Use the repository-qualified issue for delivery. |
| `revision`, `branch`, `checkout` | Exact Git revision, branch and private checkout path when known. Use JSON null for unknown or inapplicable values such as a detached branch. Record the repository with the issue or experiment. |
| `previousParts` | Earlier attempt IDs in this lineage, oldest first. An ID may belong to only one lineage. A successor inherits any outstanding holds. |
| `state` | `active`, `suspended`, `failed`, `finished` or `unknown`. Finished records still require independent delivery and evidence checks. |
| `hold` | Private reason, `nextOwner` and `recheck` condition, or null if no explicit hold was recorded. Absent proof remains unknown. |
| `resources` | Exact roots with `path`, `class`, `filesystem` and boolean `shared`. Use the same private filesystem key for aliases of one mounted volume, or null when unresolved. |

Resource classes are `git`, `compiler`, `packages`, `build`, `scratch`,
`database`, `volume` and `evidence`. Record a private build directory and its
shared toolchain separately. Treat a database and its sidecars as one unit.
Keep retained evidence outside disposable roots wherever possible. For mixed
roots the evidence hold applies to the whole root. For example, the
[joint consumer](../checks/joint/README.md) retains a plan inside a cache.

## Read-only observations

Use a single snapshot from a trusted collector. The existing inventory exports
`mode` equal to `audit`, `runs` containing `id` and `phase`, and `roots`
containing `path`, `bytes`, `owners` and `kind`. A root's zero-based row
number is its private lookup key. Treat `owners` as observed associations.
A log mention, a path name and a controller's finished flag are weak evidence.
The audit never executes input text or follows a path in these records.

Use absolute, normalized Linux paths. Reject duplicate run IDs, duplicate
JSON keys, negative sizes and overlapping observed roots. Collect disjoint
roots in one allocation scan, counting hard links once. An outer observation
cannot prove how its bytes split across nested claims. Report any unmatched
declaration as missing from this snapshot. It may still exist.

| Observation | Accounting decision |
| --- | --- |
| One exclusive declaration with no conflicting observation | Declared. This includes an experiment with no controller association. |
| Explicitly shared declarations with consistent metadata, or multiple observations without declarations | Shared. Count once, leave each user's share unknown. |
| Competing exclusive claims, inconsistent metadata or an unexpected observed owner | Disputed. Keep out of individual totals. |
| No matching declaration and at most one observed owner | Unregistered, even if a log names a run. |
| Claim without an exact observation | Missing. Never invent zero bytes or assume removal. |

Keep suspended, active, failed, unresolved and explicitly held runs visible.
A successful experiment without a PR needs an explicit end, verified retained
evidence and confirmation that no source changes need integration. A delivered
change requires authenticated review and landed CI. An issue closure, a green
PR and a zero exit status from [workflow replay](../workflow-replay/README.md)
cannot establish these on their own.

## Measurements and disclosure

- Count allocated bytes, including shared Git objects only once. Report the
  class and filesystem when known. Worktrees can share an object database.
  Do not charge a whole store to every user. Separate tmpfs from physical
  disks. Mount identity, remaining inodes and reservations belong to the host
  profile. A path prefix alone cannot establish a volume.
- `errors`, `unreadable_parts`, collector failure or a warning on stderr make
  coverage partial. A missing measurement is unknown. A legacy collector can
  emit zero for an unreadable root. Partial totals describe reported values
  only. Reject non-audit input and any planned or removed bytes.
- For a closeout, retain timestamped observations per filesystem. A sampled
  peak is the maximum measured allocation across samples. Mark it unknown
  without samples. Allocation removed sums verified removed resources once.
  The change in available space is after minus before on the same filesystem.
  Concurrent writes or open files can make the numbers differ. An audit alone
  measures no reclaimed space.
- Keep raw IDs, paths, hostnames, refs, logs, database contents, free-space
  maps and diagnostics local. Build a public summary from counters and fixed
  categories only. No raw fields, even in error messages. One local receipt
  suffices for an experiment without an issue.

The synthetic example has **1,536 reported bytes** across three roots. A
suspended run and an experiment share 1,024 bytes. The experiment declares
512 private bytes. One observed root has no registration and one declared
evidence root has no observation. No cleanup took place.

## Replay the example

From the repository root with the pinned Stack project and GHC 9.10.3, run

```sh
stack --system-ghc --no-install-ghc --lock-file error-on-write test storage-audit
bin="$(stack --system-ghc --no-install-ghc --lock-file error-on-write path --local-install-root)/bin/storage-audit"
sample=storage-audit/example
"$bin" --complete "$sample/register.json" "$sample/inventory.json"
```

Compare [the expected report](example/report.txt). The four ownership rows
show the number of roots and their reported bytes. Detail follows in decreasing
size order with ties in input order. Look up a row by its zero-based index
in the private inventory. Filesystem labels are aliases within this report
only. A question mark means unresolved. Mixed registered boundaries are
disputed even when the collector returned just one outer root. A disputed
row requires a check. Other rows list known activity or an unknown state.
Run flags can overlap. A finished phase is silent about success.

## Inspect an existing snapshot

Supply two trusted local JSON files. Use an empty register for legacy history
(`{"version":1,"runs":[]}`). Preserve collector exit status and diagnostics
separately. Choose `--partial` whenever warnings, failure or unknown coverage
accompany usable JSON. Choose `--complete` only for an intact scan of the
intended scope. Embedded errors or unreadable parts always force partial
coverage. Neither option authenticates the collector or guarantees a complete
view of the machine. This reader compares snapshots supplied by the operator.
It does not launch a collector, repair Git registrations or estimate savings.

```sh
"$bin" --summary --partial register.json inventory.json
```

Use `--summary` to omit the ranked rows. Review the aggregate before sharing.
Exit 0 means the supplied comparison ran with no reported coverage gap.
Exit 2 returns a partial report. Exit 1 indicates bad input, usage or I/O.
Never interpret an exit status or a lack of matches as cleanup approval.
