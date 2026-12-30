#!/usr/bin/env bash
# Exercise the installed binaries. Insert duplicate members as text after jq.
set -euo pipefail
bin=${1:?supply the absolute binary directory}
sample=board-audit/example
fixture=workflow-replay/fixtures/haskell-verification-tools.json
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/pages" "$tmp/fixtures"
cp "$sample"/[0-9][0-9].json "$tmp/pages/"
jq .plan "$fixture" > "$tmp/plan"
jq .observed "$fixture" > "$tmp/seen"
touch "$tmp/empty"
head -1 "$sample/report.txt" > "$tmp/prefix"

reject() {
    local expected_stdout=$1 message=$2 rc=0
    shift 2
    "$@" > "$tmp/out" 2> "$tmp/err" || rc=$?
    if [[ $rc != 1 ]]; then echo "expected exit 1, got $rc for $*" >&2; exit 1; fi
    diff -u "$expected_stdout" "$tmp/out"
    grep -F "$message" "$tmp/err"
}

# In separate objects the same decoded key is legitimate.
jq '.extra = [{"label": 1}, {"label": 2}]' "$tmp/seen" > "$tmp/input"
"$bin/workflow-replay" --verdict "$tmp/plan" "$tmp/input" | grep -Fx 'verified main'

for order in forward reverse; do
    first=success second=failure
    a='[]' b='[{"message":"failure"}]'
    if [[ $order == reverse ]]; then first=failure second=success; a=$b; b='[]'; fi
    for spelling in literal escaped; do
        status=status errors=errors
        if [[ $spelling == escaped ]]; then status='statu\u0073'; errors='err\u006frs'; fi
        FIRST=$first SECOND=$second KEY=$status perl -pe \
            's/"status": "success"/"status": "$ENV{FIRST}", "$ENV{KEY}": "$ENV{SECOND}"/' \
            "$tmp/seen" > "$tmp/input"
        reject "$tmp/empty" 'duplicate key: "status"' "$bin/workflow-replay" --verdict "$tmp/plan" "$tmp/input"

        FIRST=$a SECOND=$b KEY=$errors perl -pe \
            's/"data":/"errors": $ENV{FIRST}, "$ENV{KEY}": $ENV{SECOND}, "data":/' \
            "$sample/03.json" > "$tmp/pages/03.json"
        reject "$tmp/prefix" 'duplicate key: "errors"' "$bin/board-audit" offline "$sample/scope.json" "$tmp/pages"
    done
done

# Check even an ignored, deeply nested object on the other entry points.
inject() { sed '1s/{/{"extra":[{"k":1,"k":2}],/' "$1" > "$2"; }
inject "$sample/scope.json" "$tmp/scope"
reject "$tmp/empty" 'duplicate key: "k"' "$bin/board-audit" offline "$tmp/scope" "$tmp/pages"
inject "$tmp/plan" "$tmp/input"
reject "$tmp/empty" 'duplicate key: "k"' "$bin/workflow-replay" --verdict "$tmp/input" "$tmp/seen"
inject "$fixture" "$tmp/fixtures/haskell-verification-tools.json"
reject "$tmp/empty" 'duplicate key: "k"' env workflow_replay_datadir="$tmp" "$bin/workflow-replay" --tools-56

# A prefix parser would accept a valid receipt followed by a second document.
cat "$tmp/seen" "$tmp/seen" > "$tmp/input"
reject "$tmp/empty" 'endOfInput' "$bin/workflow-replay" --verdict "$tmp/plan" "$tmp/input"
