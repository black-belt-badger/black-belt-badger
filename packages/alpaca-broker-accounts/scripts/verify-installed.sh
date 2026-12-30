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
archiveRoot="$scratch/$(basename "${archives[0]}" .tar.gz)"
cd "$archiveRoot"
stack --system-ghc --no-install-ghc --lock-file=error-on-write --local-bin-path "$scratch/bin" install
cd "$scratch/run"
bash "$archiveRoot/scripts/run-installed.sh" "$scratch/bin"
