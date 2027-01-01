# Can another stage start?

Use `storage-capacity` on a trusted Linux workstation before a large write.
It reports mounts, estimates headroom and coordinates cooperating launchers.
It never starts a job, moves a checkout, deletes files or enforces a quota.
The [ownership register](README.md) still records who owns the work.

## Choose a profile

Keep one profile per workstation account. The examples have **invented paths,
identifiers, slot counts and tiny test budgets**. Measure local needs before
setting any policy. Never commit a real profile, journal or probe output.

| Destination | [Internal only](example/internal-only.json) | [External volume](example/external-volume.json) |
| --- | --- | --- |
| `repos` | Durable `~/Projects/black-belt-badger/repos/<repo>` | Same |
| `evidence` | Retained `~/Projects/black-belt-badger/workspaces/<project>/<run>` | Same |
| `worktrees`, `runner` | Existing native worktree parents | Local or bound to the verified disk |
| `scratch` | Private run directories under a bounded local parent | Private run directories on the verified disk |
| `tmp` and additional memory mounts | Each tmpfs has a separate budget | Same |

Use absolute paths to existing parents. The launcher owns the eventual
private child directories. Add a named root for each tool store, database,
build destination or additional native worktree parent that may grow.
Account separately for the shared Git database when it can grow. Keep
evidence and durable sources outside scratch, including through aliases.
The tool checks declared roots, not arbitrary descendants or future mounts.

1. With trusted project configuration and tools, run `storage-capacity discover`.
   It uses Stack's system-GHC, no-install and locked-project settings and
   `cabal path --output-format=json`. It reports the configured and resolved
   compiler, package and build paths with mount metadata. A missing path has
   a null mount. Find its existing intended parent before budgeting it.
   Tool queries can initialize their own state. Run them separately from
   admission, after verifying the required media. Check other project-specific
   overrides and local work directories where they are actually used.
2. Pin each disk's **expected** UUID and exact mount target from a trusted
   installation record. Never learn them on demand from a possibly empty
   mountpoint. A null UUID is valid only for a declared tmpfs. List each
   filesystem once. A bind alias belongs in `roots` under the same volume.
   Choose free-space floors in bytes and inodes for recovery and unrelated
   writers, and set a positive `slots` ceiling for concurrent stages.
3. Run `storage-capacity inspect PRIVATE-PROFILE.json`. Review the private
   JSON on success. Linux `findmnt` reports the mount ID, filesystem root,
   device, type, UUID and write flag. GNU `stat -f` supplies available blocks
   times block size and free inodes. Mounts are rechecked around measurement.
   Unknown inode counts, wrong media, read-only destinations and unresolved
   locations block admission. The external profile requires the configured
   disk throughout. There is no fallback to the underlying internal directory.

## Reserve expected growth

Use one trusted local `$XDG_STATE_HOME/bbb-capacity` directory (default
`~/.local/state/bbb-capacity`) outside checkouts with mode `0700`. Provision
`profile.json` and an initially empty `claims.jsonl` once, both owner-only
regular files with mode `0600` and one link. Never truncate an existing
journal. All launchers must use the same local state, mount namespace and
profile. Isolate other users and untrusted code from this account.

| Command with a private [request](example/growth.json) | Effect |
| --- | --- |
| `storage-capacity check REQUEST.json` | Read-only estimate. A fit alone gives no reservation. |
| `storage-capacity reserve REQUEST.json` | Remeasure and record all destinations together before starting. Require exit 0 and `reserved`. |
| `storage-capacity remaining REQUEST.json` | Replace the run's full outstanding budget with equal or smaller amounts per filesystem. Omitted pools drop to zero. Use empty `growth` only after verified completion. |

Use a fresh logical stage ID for each start. The request names only configured
destinations. Count incremental growth once. For example, with 2,000 bytes
free, a 1,000-byte floor and 700 already promised, a 300-byte build fits.
Another 400 bytes through a bind mount of that disk cannot fit. Apply the
same arithmetic independently to inodes. A full slot count also queues work.

For a routine trusted build, reuse compatible tools and estimate only the
additional writes. If the proof needs a cold or independent copy, add its
measured size and inode estimate to the private destination. Include download,
unpacking and overlap at peak. In the [earlier measurements](https://github.com/black-belt-badger/black-belt-badger/issues/152),
four private compiler trees alone accounted for 12.57 GiB. Never turn a
required isolation check into a warm run because a reservation failed.

### Failure and concurrency boundaries

The CLI uses one process per call and a POSIX record lock over the whole
journal. One lock covers all filesystems and prevents partial grants or
different lock orders. It spans replay, fresh probes, the decision and a
single append synced before success. Reservations use stable disk UUIDs or
tmpfs mount paths. Mount IDs and device numbers identify aliases within a
sample. A second start sees the first claim. Already written bytes are
reflected in free space, so reduce the estimate as work progresses.

Exit 2 means hold. Exit 1 means an input, state, probe or I/O failure.
On **any** uncertainty, including lost output, inspect the private journal
before retrying. A committed grant may already be present. No claim expires
on a timeout, crash or PID exit. An unfinished line, invalid transition or
journal above 16 MiB requires operator reconciliation. Keep state and mounts
stable during use. This protocol coordinates cooperating processes only.
Other writers, quotas and memory pressure may reduce actual capacity.

## Evidence and limits

Run `stack --system-ghc --no-install-ghc --lock-file error-on-write test storage-audit`
from the repository root. Both fixtures exercise the same calculation and
two independent OS processes competing for a single affordable reservation.
The existing CI job also checks that a missing state directory fails closed.

| Profile | Observation for #155 |
| --- | --- |
| External volume | Observed on one Linux workstation. Both tools resolved the same compiler. A native worktree bind shared the external disk. Two tmpfs mounts were distinct. A wrong UUID was refused. |
| Internal only | Exercised on synthetic fixtures. The second workstation was offline. Its mounts, tool paths, free space and appropriate floors remain unverified. |

For a new managed stage, [register the run](HANDOFF.md) with `storage-run start`.
It performs the reservation in this same journal. Do not reserve twice.
No live rollout is implied.
