#!/usr/bin/env bash
# Run from the repository root with the prebuilt executable.
set -euo pipefail
bin=$1
sample=storage-audit/example
inputs=("$sample/register.json" "$sample/inventory.json")
PATH="" "$bin" --complete "${inputs[@]}" | diff -u "$sample/report.txt" -
status=0
output=$(PATH="" "$bin" --summary --partial "${inputs[@]}") || status=$?
test "$status" = 2
diff -u <(sed '1s/as supplied/partial/; /^Row /,$d' "$sample/report.txt") <(printf '%s\n' "$output")
status=0
message=$("$bin" --complete "$sample/private-path-must-not-leak" "${inputs[1]}" 2>&1) || status=$?
test "$status" = 1
test "$message" = "storage-audit input or output failure"
status=0
"$bin" --complete "${inputs[@]}" >/dev/full 2>/dev/null || status=$?
test "$status" = 1
status=0
"$bin" --apply "${inputs[@]}" >/dev/null 2>&1 || status=$?
test "$status" = 1

# The companion must fail closed without local state, even in preview mode.
capacity="$(dirname "$bin")/storage-capacity"
for action in check reserve remaining; do
  status=0
  message=$(XDG_STATE_HOME=/dev/null "$capacity" "$action" "$sample/growth.json" 2>&1) || status=$?
  test "$status" = 1
  test "$message" = "storage-capacity I/O or probe failure, hold and inspect private state"
done
status=0
"$capacity" --apply "$sample/growth.json" >/dev/null 2>&1 || status=$?
test "$status" = 1
