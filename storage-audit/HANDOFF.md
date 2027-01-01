# Register a run and hand it off

Use one local command, `storage-run`, for an issue, a review or an experiment.
The operator runs it from a trusted installation. It never executes a workload,
calls Git or GitHub, frees a reservation or deletes data. Keep all inputs,
journals, register exports and Git captures private.

## Before the first large write

1. Use the existing [workstation profile and capacity journal](CAPACITY.md).
   Provision an empty `runs.jsonl` **once** alongside `claims.jsonl`, with the
   same owner, mode `0600` and single-link requirement. Keep the directory
   private (`0700`). Never truncate either file. Use one controller account
   per trust boundary. Do not mount that state into an untrusted build.
2. Adapt the [ordinary launch](example/launch.json) or [trial](example/trial.json).
   Supply one active [v1 declaration](README.md#the-v1-register), the agent,
   host, repository and a growth budget. Use a fresh logical ID. Supply the
   initial hold's reason, next owner and recheck condition even for short work.
   Name exact resources, including private stores, Git state, databases,
   evidence and shared users. Record an unavailable revision or path as null
   where v1 allows it. Keep native worktrees in place.
3. Run `storage-run start PLAN.json`. Only **exit 0 and `registered and reserved`**
   allow the launcher to proceed. Otherwise hold. The command records the
   registration under the run lock and the capacity lock, after checking the
   profile and before syncing the grant. It never creates the workload roots.
   Do not issue a second reservation for this start.

Use a profile root name for each growth entry. At least one declared resource
under that root must match its filesystem key (`uuid:` followed by the pinned
UUID, or `tmpfs:` followed by the mount path). These are declared associations.
The launcher remains responsible for complete estimates, actual destinations
and trusted mounts. This check provides neither confinement nor a quota.

If the command is interrupted, check both journals. A registration can
survive without a grant. A grant can survive lost output. Never infer permission
to start from a log line, or retry a launch under a different ID to get past a
hold. A truncated line or a journal over 16 MiB requires operator reconciliation.

## During work

Capture an audit inventory and Git registrations at baseline and again at
handoff. Use a trusted checkout and private files. For example, with the
controller's logical ID in `run` and current part ID in `part`, run

```sh
umask 077
git worktree list --porcelain -z > "$trees" &&
  storage-run sample "$run" "$part" complete "$inventory" "$trees"
```

Use `partial` on warnings, unreadable paths or uncertain coverage. A failed
collector cannot establish complete coverage. With no Git capture, supply an
empty file and treat registration as unknown. Do not run Git against untrusted
metadata. The reader keeps the exact matching worktree block, including HEAD,
branch or detached status and any native flags. A change is an observation,
never integration evidence.

A [sample](example/sample.json) uses the read-only inventory contract. Capture
disjoint roots in one allocation pass with hard links counted once. The journal
timestamps receipt, keeps matching roots and run associations, and drops
unrelated rows. A free-space delta requires matching trusted filesystem keys
in `free_after`. An unverified mount path alone does not identify a disk.
Review the original private inventory for unassigned usage outside this run.

| Source | Procedure |
| --- | --- |
| Codex or a human | Use the logical run ID as the first part. Capture the existing worktree and branch. Use `manual` for the human route. |
| ZeroShot | Use `runId` as the stable key. Follow `currentPartId` back through each recovery record's `resumedFrom` to that key. Record [successors](example/resume.json) oldest first with `storage-run record RESUME.json`. Check the delivery run and head against the controller receipt. Never join by title. |
| Copilot, Antigravity, IntelliJ | Where an approved start, suspend or stop event is available, pass a bounded notice to the controller. Otherwise the operator registers and hands off manually. Remote workers attest to their own environment. |

A successor retains previous resources and holds. List only additional claims.
A resume event grants no extra budget. Before expansion arrange separate
admission for extra work. A stale, broken, reused or overlapping part ID
blocks the transition. A missing end event leaves the registered owner in
charge. Run `storage-run recover` to list unresolved parts and holds privately.
`storage-run register` exports the v1 view for `storage-audit`. Both are read-only.
Use that export and an independent [hold preview](PREVIEW.md) before considering
a separate decision on finished resources.

Hooks can only pipe one JSON notice to `storage-run signal` and close stdin.
For example, `{"run":"job","part":"successor","signal":"stopped"}`. The filter
accepts at most 4,096 bytes and exactly three fields. IDs use 1–128 ASCII
letters, digits, underscores, dots or hyphens. Signals are `started`, `suspended`,
`stopped` or `failed`. The filter returns a normalized private notice. It has no
state access or authority to register, resume, close, publish or remove anything.
The trusted controller reconciles notices independently. No hooks are installed.

## At handoff

Record the current part with `storage-run record HANDOFF.json`. The
[example](example/handoff.json) follows the sample successor. Supply explicit
state, remote branch observation, the hold and optional delivery pointer.
Use null delivery for an experiment. A finished phase or PR reference does
not verify integration. An identical handoff retry adds no row. A conflicting
overwrite fails. Track actual remaining capacity separately through the
[capacity procedure](CAPACITY.md#reserve-expected-growth).

- `storage-run local RUN` renders a receipt, including for an experiment.
  Experiments stay local. Keep their reasoning and evidence in private state.
- `storage-run summary RUN` refuses experiments. It renders a single sanitized
  block for the selected issue run. Review it before sharing. Only an authorized
  publisher may update the owning issue **or** PR. Replace the existing
  `<!-- bbb-storage-v1 -->` block on that target. On a lost acknowledgement,
  re-read first, skip identical text and hold on multiple matches. Never repeat
  registration or handoff to retry a report. There is no network publisher here.

Residual bytes cover exactly matched, undisputed roots, with shared storage
labelled separately. Missing or partial coverage keeps totals unknown.
Changes compare the first and last samples. Peak is the largest observed
sample. Real peak, remote allocation and ownership of unexplained growth may
remain unknown. No result authorizes cleanup. [Integration and hold checks](https://github.com/black-belt-badger/black-belt-badger/issues/157)
are a separate decision.

## Offline checks

From the repository root, run
`stack --system-ghc --no-install-ghc --lock-file error-on-write test storage-audit`.
The tests use isolated journals, synthetic profiles and the existing audit
rules. They exercise Codex and ZeroShot, interrupted registration, successor
linkage, native Git changes, partial inputs, conflicting holds, bounded notices,
private trials and byte-identical reporting retries.
