# Counter smoke test

From the BBB root run `./counter/verify.sh`. The [model](Counter.qnt) starts
at zero, increments to two and stays there. The consumer checks two claims.

* `bounded` holds. TLC must complete with four generated states, three
  distinct states, an empty queue and no error trace.
* `belowTwo` fails. Require exit 12, the named violation and a trace whose
  numbered states and transitions agree on counts 0, 1, 2. A missing trace,
  malformed JSON, a different failure or an undefined invariant fails as evidence.

The [separate Stack plan](stack.yaml) locks the public
[quint-tlc runner](https://github.com/black-belt-badger/haskell-verification-tools/tree/87f2b44c94f8408d76a68d6828d0a8f49753540d/quint-tlc)
and uses BBB's [JSON decoder](../packages/evidence-json/src/Evidence/JSON.hs).
A single BBB checkout suffices. Use Linux x86-64 with pidfd support and
headers, GHC 9.10.3, Stack 3.11.1, Java 21, Bash, curl, GNU tar, gzip and
sha256sum. The build and initial tool downloads require network access.

Each invocation uses a fresh temporary tool cache. Two concurrent sessions
must have distinct endpoints and workspaces. The script repeats with curl
disabled, then damages the cached Quint executable and requires a digest
failure. It checks cleanup after each phase. A pair has a nine-minute timeout.
The results describe this finite model and runner configuration only.

## Offline launcher checks

After building, run from the BBB root with Perl and GNU timeout.

```sh
bin=$(cd counter && stack --system-ghc --no-install-ghc --lock-file error-on-write path --local-install-root)/bin
timeout -k 2s 45s perl counter/lifetime.pl "$bin/counter-smoke"
timeout -k 2s 90s bash counter/test/diagnostics.sh
```

A Linux subreaper observes the real executable with local download stand-ins.
Each case has a five-second watchdog. Send TERM to the launcher or its process
group, send INT to the group, or fail one download while the other waits.
The launcher forwards cancellation and waits for Counter before removing
scratch. Counter cancels its two sessions once. The pinned runner signals
its worker groups and allows two seconds for each final reap. A denied signal
or a stuck kernel operation can prevent cleanup. The pair deadline is a
cancellation request, not a hard bound on release time.

The same harness runs four offline launcher cases with a three-second timeout
each. A Counter failure (23) keeps its exit status even if scratch removal
also fails (42). Both diagnostics remain visible. A cleanup failure alone
returns 42. Check the launcher exit status before accepting any phase output.


The offline tests reject contradictory TLC errors and checksum diagnostics
that describe the wrong asset or accompany another failure. They also check
that a full device or closed pipe makes the executable fail and report the
write error.
