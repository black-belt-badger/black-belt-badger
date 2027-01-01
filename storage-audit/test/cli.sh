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

# Hook notices have no state or launcher authority. A missing register blocks
# a real start even when a plan is syntactically valid.
run="$(dirname "$bin")/storage-run"
notice='{"run":"example","part":"part-2","signal":"stopped"}'
message=$(XDG_STATE_HOME=/dev/null PATH="" "$run" signal <<<"$notice")
test "$(jq -r .signal <<<"$message")" = stopped
if "$run" signal <<<'{"run":"r","part":"p","signal":"remove"}' >/dev/null 2>&1; then exit 1; fi
if XDG_STATE_HOME=/dev/null "$run" start "$sample/launch.json" >/dev/null 2>&1; then exit 1; fi
if "$run" --apply "$sample/launch.json" >/dev/null 2>&1; then exit 1; fi

# No Git, gh or filesystem probes are needed to replay a private capture.
preview="$(dirname "$bin")/storage-preview"
request="$sample/preview.json"
delivery="$sample/delivery.json"
output=$(PATH="" "$preview" offline "$request" "$delivery")
grep -Fx 'Replay verified main' <<<"$output"
grep -Fx 'private output [0] bytes=8192 review only' <<<"$output"
stamp=$(awk '/^Generation / {print $2}' <<<"$output")
test "$(PATH="" "$preview" --expect "$stamp" offline "$request" "$delivery")" = "$output"
# Like workflow-replay, exit zero means the report was produced, even on pending CI.
pending=$(PATH="" "$preview" offline "$request" <(jq '.runs={total_count:0,workflow_runs:[]} | .jobs=[]' "$delivery"))
grep -Fx 'Replay integrated, push CI pending' <<<"$pending"
if grep -Fq 'review only' <<<"$pending"; then exit 1; fi
if "$preview" --apply "$request" >/dev/null 2>&1; then exit 1; fi
if "$preview" offline "$request" "$delivery" >/dev/full 2>/dev/null; then exit 1; fi
