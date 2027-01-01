# Confined scratch removal on disposable fixtures

The `scratch-tests` component exercises a real Linux removal operation in a
new, private test directory. Only that test component links the C helper.
There is no installed cleaner, host register discovery or live apply mode.
Keep using [read-only previews](PREVIEW.md) for existing runs.

## Reproduce

Use the reviewed checkout, an unprivileged user, Linux with `openat2` and
procfs, and the repository's pinned Stack toolchain. With dependencies already
available, run from the repository root.

```sh
stack --system-ghc --no-install-ghc --lock-file error-on-write \
  test storage-audit:test:scratch-tests --ghc-options=-Werror
```

The tests use no Git, GitHub, network service or administrative helpers.
Each example has a ten-second watchdog. To check a trusted, prebuilt copy
outside the checkout, install the test binary and its synthetic inputs into
a fresh private directory and run with an empty environment.

```sh
umask 077
stage=$(mktemp -d)
install -d -m 700 "$stage/example"
install -m 700 storage-audit/.stack-work/dist/*/*/build/scratch-tests/scratch-tests "$stage/"
install -m 600 storage-audit/example/{preview,delivery,launch,resume,handoff}.json "$stage/example/"
(cd "$stage" && env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 timeout 60s ./scratch-tests)
```

The staged copy stays with its operator. The test harness creates a new
owner-only sandbox under `/tmp` for each case. Its normal temporary-directory
teardown happens **after** the assertions. The batch cannot select the
sandbox, a test input path or a caller-supplied directory for removal.

## Decision and recovery

1. The fixture supervisor owns the root descriptor and a sealed plan. Its
   private controller journal goes through the [run replay](HANDOFF.md).
   The fixture gives a separate review decision for exactly the example
   handoff hold. No live hold is released. The approved declaration must
   match the replayed owner, successor, delivery and resources.
2. The supervisor binds the offline delivery, retained hashes, controller
   and scratch identities and original file manifest to the preview generation.
   The batch accepts the logical run ID and this generation. It requires the
   typed result for the registered private output. A printed report cannot
   authorize an action.
3. The only supported output is a flat, predeclared directory containing
   two private build files. Recheck the register, review decision, receipt,
   evidence, visibility, exclusive lease and entire remaining manifest before
   every removal. An additional directory, even an ordinary one, holds the
   batch. All lookups use single components below trusted descriptors.
   `openat2` refuses links and mount crossings. Recheck owner-only modes,
   device, inode, link count, content and change time. Use `unlinkat` on the
   pinned parent and sync the directory.
4. Sync an intent before each unlink and a completion record afterwards.
   Only a valid prefix of the expected generation's records is accepted.
   An outstanding intent can account for precisely its own missing entry.
   On retry, revalidate the remaining suffix and sync the parent before
   recording completion. A failed append halts the batch. A torn receipt,
   unexplained disappearance, resumed run or lost supervisor seal requires
   reconciliation. A completed retry performs no removal or receipt write.

The fixture uses the [joint consumer's retention list](../checks/joint/README.md)
and [Counter's isolation and lifetime rules](../counter/README.md).
Synthetic plans, logs, the deliberately damaged cache, its healthy peer,
Git metadata, shared data and database sidecars remain outside the boundary.
The tests compare their hashes before and after the batch. Allocation uses
`st_blocks × 512`. Available bytes use `f_bavail × f_frsize` on the same
descriptor. Receipt growth and concurrent activity can change the observed
delta. No fixed free-space increase is required.

## Limits before a live pilot

- The supervisor owns every fixture worker. A worker holds a shared lease
  while reading. The batch also checks the supervisor's own open descriptors
  and waits for successful reaping. It never signals a process to release
  storage. Missing visibility holds the batch. The cancellation test interrupts
  only its own test thread. As in Counter #97 and #98, a primary failure
  survives a simultaneous release failure with both diagnostics available.
- The worker-crash tests keep the supervisor alive. They cover exit before
  and after unlink, a lost completion acknowledgement and real kernel write
  failures. They establish no recovery authority after a host restart.
- Lease cooperation and an isolated writable domain are required. Linux
  has no atomic unlink-by-open-descriptor operation. A same-account writer
  outside the lease protocol could race the final lookup. Procfs checks here
  cover the fixture. Workstation-wide visibility remains unverified.
- [The separate pilot](https://github.com/black-belt-badger/black-belt-badger/issues/159)
  still needs a scoped authorization, trusted deployment and independent
  observations of live isolation, workers, mounts, retained evidence and
  delivery. Keep uncertain resources held.
