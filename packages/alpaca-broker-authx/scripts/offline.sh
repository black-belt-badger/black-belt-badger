#!/usr/bin/env bash
# Run a command in a fresh, verified loopback-only network namespace.
set -euo pipefail

exec unshare -Urn bash -eu -o pipefail -c '
  ip link set lo up
  links=$(ip -o link show | cut -d: -f2 | tr -d " ")
  [[ "$links" == lo ]]
  for family in -4 -6; do
    routes=$(ip "$family" -o route show table all)
    if [[ -n "$routes" ]]; then
      awk '"'"'$1 !~ /^(local|broadcast|multicast)$/ || $0 !~ / dev lo( |$)/ { exit 1 }'"'"' <<< "$routes"
    fi
  done
  ip -br link show
  ip -4 route show table all
  ip -6 route show table all
  exec "$@"
' offline "$@"
