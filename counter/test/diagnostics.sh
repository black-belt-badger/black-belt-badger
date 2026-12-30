#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
stack --system-ghc --no-install-ghc --lock-file error-on-write exec --package evidence-json -- \
  ghc -Wall -Werror -threaded -itest -outputdir "$scratch" Main.hs -o "$scratch/counter-smoke"
cd "$scratch"
export COUNTER_TEST=healthy
expected='PASS two isolated runs, 4 generated / 3 distinct / 0 queued, belowTwo exit 12 [0,1,2], rejection controls and cleanup'
timeout 5s ./counter-smoke >out 2>err
test ! -s err
printf '%s\n' "$expected" | diff -u - out
for mode in before after name status trace; do
  status=0
  COUNTER_TEST=$mode timeout 5s ./counter-smoke >out 2>err || status=$?
  test "$status" = 1
  test ! -s out
  grep -Fq 'expected an undefined invariant' err
  echo "PASS undefined-invariant control rejects $mode"
done

check_sink() {
  local status=0
  "$@" 2>err || status=$?
  test "$status" = 1
  grep -Fq 'counter-smoke: stdout:' err
}
check_sink timeout 5s ./counter-smoke >/dev/full
check_sink perl -e '
  pipe(my $reader, my $writer) or die $!;
  close $reader or die $!;
  open STDOUT, ">&", $writer or die $!;
  close $writer or die $!;
  exec @ARGV or die $!;
' -- timeout 5s ./counter-smoke
echo "PASS Counter reports both failed output sinks"
