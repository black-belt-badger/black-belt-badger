#!/usr/bin/env bash
set -euo pipefail
unset STACK_YAML GHC_ENVIRONMENT GHC_PACKAGE_PATH
cd "$(dirname "$0")"
stack=(stack --system-ghc --no-install-ghc --lock-file error-on-write)
"${stack[@]}" build counter-smoke
counter=$("${stack[@]}" path --local-install-root)/bin/counter-smoke

scratch=$(mktemp -d)
cleanup() {
  local primary=$? removal=0
  trap '' INT TERM
  rm -rf -- "$scratch" || removal=$?
  if (( primary != 0 )); then
    exit "$primary"
  fi
  exit "$removal"
}
trap cleanup EXIT
export QUINT_TOOLS_DIR="$scratch/cache\tools" TMPDIR="$scratch/tmp"
mkdir "$QUINT_TOOLS_DIR" "$TMPDIR" "$scratch/offline"
check_cleanup() {
  local files
  files=$(LC_ALL=C ls -A1 "$QUINT_TOOLS_DIR")
  [[ $files == $'apalache.tgz\nquint-linux-amd64' ]] || { echo "Unexpected cache contents" >&2; exit 1; }
  find "$TMPDIR" -mindepth 1 -print -quit > "$scratch/leftovers"
  if [[ -s "$scratch/leftovers" ]]; then
    echo "Temporary files survived" >&2
    exit 1
  fi
}

# Bash defers traps during a foreground command. An interruptible wait
# lets a launcher-only signal reach Counter and its supervised workers.
cancel() {
  trap '' INT TERM
  kill -TERM %+ 2>/dev/null || true
  wait || true
  exit "$1"
}

run_counter() {
  local status=0
  trap 'cancel 143' TERM
  trap 'cancel 130' INT
  "$counter" &
  wait "$!" || status=$?
  trap - TERM INT
  return "$status"
}

echo "Cold cache"
run_counter
check_cleanup
printf '%s\n' '#!/bin/sh' 'touch "$TMPDIR/download-attempt"' 'exit 1' > "$scratch/offline/curl"
chmod +x "$scratch/offline/curl"
export PATH="$scratch/offline:$PATH"
echo "Warm cache with tool downloads disabled"
run_counter
check_cleanup

printf 'damaged\n' > "$QUINT_TOOLS_DIR/quint-linux-amd64"
status=0
run_counter > "$scratch/out" 2> "$scratch/err" || status=$?
# Require the complete primary error. GHC may append call-stack frames.
expected="counter-smoke: user error (Incorrect SHA-256 for quint-linux-amd64 (cache: $QUINT_TOOLS_DIR/quint-linux-amd64))"
if [[ $status != 1 || -s "$scratch/out" ]] || ! EXPECTED="$expected" awk '
  NR == 1 { primary = ($0 == ENVIRON["EXPECTED"]); next }
  NR == 2 && $0 == "HasCallStack backtrace:" { stack = 1; next }
  stack && /^  [^[:space:]].*, called at / && !ended { next }
  /^$/ { ended = 1; next }
  { extra = 1 }
  END { exit !(primary && !extra) }
' "$scratch/err"; then
  echo "Expected a digest failure, got exit $status" >&2
  cat "$scratch/err" >&2
  exit 1
fi
check_cleanup
echo "PASS damaged cache rejected and temporary files removed"
