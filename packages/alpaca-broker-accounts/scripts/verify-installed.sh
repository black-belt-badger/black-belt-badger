#!/usr/bin/env bash
# Run from the package root inside the repository's offline network namespace.
set -euo pipefail
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch"/{dist,bin,run}
cabal sdist --output-directory="$scratch/dist"
archives=("$scratch"/dist/*.tar.gz)
test "${#archives[@]}" -eq 1
tar -xzf "${archives[0]}" -C "$scratch"
cd "$scratch/$(basename "${archives[0]}" .tar.gz)"
stack --system-ghc --no-install-ghc --lock-file=error-on-write --local-bin-path "$scratch/bin" install
cd "$scratch/run"
example="$scratch/bin/broker-accounts-empty-list"
"$example"
for fixture in two-page no-progress unknown-status list-denial lookup lookup-denial; do
  echo "Running --$fixture"
  "$example" "--$fixture"
done
"$scratch/bin/broker-onboarding-rehearsal"
"$scratch/bin/broker-history-rehearsal"
# Accept only fixed diagnostics. Never forward unexpected output to CI logs.
expected=$'InvalidMetadata\nResponseTooLarge\nReadFailed\nDownloadFailed\nInvalidRedirect\nVerified fictional activities, document dates, bounded downloads and redacted failures'
if ! "$scratch/bin/broker-reporting-rehearsal" 2>&1 | cmp -s - <(printf '%s\n' "$expected"); then
  echo 'Broker reporting rehearsal failed its output contract' >&2
  exit 1
fi
echo 'Verified fictional activities, document dates, bounded downloads and redacted failures'
