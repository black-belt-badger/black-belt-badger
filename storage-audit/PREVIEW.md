# Can this run go to a separate decision?

`storage-preview` ranks the declared resources of one completed part by
allocated bytes. It never follows paths in a receipt, invokes Git, changes
the register or offers an apply command. Run it from a trusted installation
with a trusted environment. Keep real inputs, generations and reports private.

## Try it offline

From the repository root with the Stack executables built, run

```sh
bin=$(stack --system-ghc --no-install-ghc --lock-file error-on-write path --local-install-root)/bin
sample=storage-audit/example
"$bin/storage-preview" offline "$sample/preview.json" "$sample/delivery.json"
```

The [synthetic case](example/preview.json) and [GitHub fixture](example/delivery.json)
show a squash with two successful jobs. The output and clean checkout can go
to review. The branch is still checked out. The evidence and app state stay
held. The remote ref has a separate decision. Missing remote bytes stay unknown.

**Exit zero means a report was printed.** Read the dispositions. Even
`workflow-replay` can exit zero with `integrated, push CI pending`. Invalid
or unavailable inputs, partial reads that cannot be parsed and output errors
fail the command. Discard partial output and hold everything on failure.
Offline receipts simulate the checks and cannot authenticate a delivery.

## Supply an independent private capture

Use one host and one fresh `capture` identifier throughout the case. Pick the
current `part`. Keep the whole [v1 register](README.md#the-v1-register) from
`storage-run register` so competing claims are visible. Supply the complete
read-only inventory with its capture ID, disjoint allocations and observed
owners. Keep the original declarations and outstanding holds. A null handoff
hold is necessary even when delivery has passed.

The operator or trusted local collector supplies the following observations.
This command correlates them. It cannot establish local process visibility,
filesystem identity or the integrity of its own inputs on a shared account.
Never copy assertions out of PR text, build output or a path mentioned in a log.

| Section | What to corroborate |
| --- | --- |
| `native` | Read the controller and [handoff](HANDOFF.md) independently. Pin the owner, work, repository, branch, controller, ordered parts from the original through the latest successor, PR and delivered head. Require a finished phase for each part. Leave `complete` false on gaps, outstanding workers, changed history or stale observations. |
| Evidence | Keep one separate evidence root with a manifest covering all retained material. Pin its SHA-256 as `expectedDigest` outside the native capture. Verify all entries and supply the rechecked manifest digest as `native.observedDigest`. On any failure mark the capture incomplete. Extra or mixed evidence roots require reconciliation. |
| `probes` | For each exact root corroborate the volume key and mount, original root identity, independent ownership, locks, leases, open readers, other users and native custody. Count descendants too. Set `exclusive` only after excluding shared links and mount crossings. Set `outputsOnly` only for isolated private scratch or build products outside checkouts. Preserve shared stores, databases, source, logs and evidence. |
| `git` | From a trusted repository, compare the native worktree list, checkout HEAD, local branch tip, upstream and all consumers. Inspect status including ignored and untracked files and recursive submodules. Check portable volumes, locks, missing registrations, shared or stacked changes, unpushed work, protection and release policy. Count other checkouts and remote users independently. Never execute configuration from a candidate tree. |
| Coverage | Record unknown facts as null or fail the capture. Incomplete reader, mount or user visibility holds the run. App-managed state always stays with its native owner. A checked-out branch stays held even when the checkout itself is ready for review. |

A private output is independent of branch retirement. A dirty checkout or a
missing remote ref cannot be retired on the strength of green CI. An explicitly
held, active, suspended, failed or disputed run cannot become ready by aging.

## Verify delivery on GitHub

```sh
"$bin/storage-preview" github "$case_file"
"$bin/storage-preview" --expect "$previous_generation" github "$case_file"
```

Use a trusted `gh` on PATH with read access to repository metadata, contents,
pull requests and Actions on github.com. The command uses fixed GET requests
with the same bounded child handling as `board-audit`. Each request has a
20-second deadline. Collection has a 120-second deadline. No credentials
belong in the case. Keep this online step separate from any future offline
operation.

1. Pin the repository ID, reviewed [plan](../workflow-replay/README.md),
   expected landed commit and complete push workflow and job list in `policy`.
   Obtain the required set independently of the observed runs. Include every
   matrix job by its exact displayed name. This version assumes same-repository
   PRs to `main`, a launch revision equal to the reviewed base, and merge or
   squash integration. The issue comes from the registered work and controller
   handoff. The PR supplies its own identity, source and destination.
2. Check both repository identities, merged status, exact PR head, base,
   landed SHA, tree and ordered parents. Read the default tip before and after
   collection. Only equality with the landing proves the supported history.
   An advanced or rewritten tip requires separate history reconciliation.
   Never substitute the landing for the observed tip.
3. Require an exact workflow ID, path, name, repository, event, branch, SHA,
   completed success and complete matching job set for each run attempt.
   Reject ambiguity, omitted, extra, skipped or failed jobs and partial pages.
   A run or job page over 100 entries stays held. Project each matched run
   into the single observed CI slot of `Replay.verdict` and require `Verified`
   for every workflow. The replay line alone cannot clear other holds.
4. Check the exact source branch in the first 100 live branches. Missing,
   advanced, protected or unobserved tips hold the remote decision. A
   merge-time branch deletion supplies no CI evidence.

## End a no-delivery experiment

Use `storage-preview experiment CASE` with `policy` set to null and matching
`work.experiment` in the declaration and native record. Require an explicit
successful end (`ended` true), `delivery` null, `sourceChanges` false and
`needsIntegration` false. The same owner, evidence and resource checks apply.
Only private outputs can reach review. No network request is made.

## Recheck

A row index refers to the selected declaration's resource order. The generation
binds the mode, full case and observed delivery to a SHA-256 change detector.
A mismatched `--expect` holds all previously reviewable rows. It cannot
authenticate an old capture or protect against changes after a read. Reobserve
the controller, allocations, evidence, activity, Git and GitHub before a
separate decision. A new capture or changed observation needs fresh review.
No preview is a removal grant.
The [offline scratch suite](SCRATCH.md) tests revalidation and recovery on
new fixtures with its own supervisor and an explicit synthetic decision.
