#!/usr/bin/env bash
# Run from the repository root with the Stack install's bin directory.
set -euo pipefail
bin=${1:?expected a bin directory}
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
sample=board-audit/example
receipt=workflow-replay/fixtures/haskell-verification-tools.json
jq .plan "$receipt" > "$work/plan"
jq '.observed | .checks=[]' "$receipt" > "$work/seen"
printf '%s\n' 'integrated, push CI pending' > "$work/pending"

closed_pipe() {
  # Close the only reader before exec. The exit status belongs to the producer.
  perl -e 'pipe(my $r, my $w) or die $!; close $r or die $!;
           open STDOUT, ">&", $w or die $!; close $w or die $!;
           exec @ARGV or die $!' -- "$@"
}

check_mode() {
  local expected=$1
  shift
  timeout 5 "$@" > "$work/out"
  cmp "$expected" "$work/out"
  for sink in full pipe; do
    local rc=0
    if [[ $sink == full ]]; then
      timeout 5 "$@" > /dev/full 2>"$work/err" || rc=$?
    else
      closed_pipe timeout 5 "$@" 2>"$work/err" || rc=$?
    fi
    if [[ $rc != 1 ]] || ! grep -Fq 'stdout' "$work/err"; then
      echo "$1 ($sink): expected stdout failure, got exit $rc" >&2
      cat "$work/err" >&2
      exit 1
    fi
  done
}

check_mode "$sample/report.txt" "$bin/board-audit" offline "$sample/scope.json" "$sample"
check_mode workflow-replay/test/plain.txt "$bin/workflow-replay"
check_mode workflow-replay/test/tools-56.txt "$bin/workflow-replay" --tools-56
check_mode "$work/pending" "$bin/workflow-replay" --verdict "$work/plan" "$work/seen"

cp "$sample"/[0-9][0-9].json "$work/"
jq '.[0:1]' "$sample/03.json" > "$work/03.json"
rc=0
timeout 5 "$bin/board-audit" offline "$sample/scope.json" "$work" > /dev/full 2>"$work/err" || rc=$?
test "$rc" = 1
grep -Fx 'ValueError: Incomplete or changing inventory. Re-read before drawing conclusions.' "$work/err"

# Force a write failure while emitting a large draft title, before the final flush.
jq 'map(.data.organization.projectV2.items.nodes |= map(
  if .type == "DRAFT_ISSUE" then .content.title = ("x" * 131072) else . end))' \
  "$sample/03.json" > "$work/03.json"
rc=0
timeout 5 "$bin/board-audit" offline "$sample/scope.json" "$work" > /dev/full 2>"$work/err" || rc=$?
test "$rc" = 1
grep -Fq 'board-audit: stdout:' "$work/err"
