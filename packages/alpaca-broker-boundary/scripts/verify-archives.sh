#!/usr/bin/env bash
# Run inside the verified offline namespace with locked dependencies available.
set -euo pipefail
packages=$(cd "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch"/{archives,bin,run}
for pkg in alpaca-broker-authx alpaca-broker-accounts alpaca-broker-boundary; do
  (cd "$packages/$pkg" && cabal sdist --output-directory="$scratch/archives")
  archives=("$scratch/archives/$pkg"-*.tar.gz)
  test "${#archives[@]}" -eq 1
  mkdir "$scratch/$pkg"
  tar -xzf "${archives[0]}" --strip-components=1 -C "$scratch/$pkg"
done
cd "$scratch/alpaca-broker-boundary"
opts=(--system-ghc --no-install-ghc --lock-file=error-on-write --local-bin-path "$scratch/bin")
stack "${opts[@]}" install
cd "$scratch/run"
bash "$scratch/alpaca-broker-accounts/scripts/run-installed.sh" "$scratch/bin"
expected='Verified archive consumer: exact expiry, account isolation, denial and failed refresh'
if ! "$scratch/bin/broker-boundary-rehearsal" 2>&1 | cmp -s - <(printf '%s\n' "$expected"); then
  echo 'Broker archive consumer failed its output contract' >&2
  exit 1
fi
echo "$expected"
