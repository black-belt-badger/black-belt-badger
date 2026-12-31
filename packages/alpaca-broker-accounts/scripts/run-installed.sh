#!/usr/bin/env bash
# Run the installed fixtures from an empty directory.
set -euo pipefail
bin=${1:?expected absolute installation directory}
example="$bin/broker-accounts-empty-list"
"$example"
for fixture in two-page no-progress unknown-status list-denial lookup lookup-denial; do
  echo "Running --$fixture"
  "$example" "--$fixture"
done
"$bin/broker-onboarding-rehearsal"
"$bin/broker-history-rehearsal"
# Accept only fixed diagnostics. Never forward unexpected output to CI logs.
expected=$'InvalidMetadata\nResponseTooLarge\nReadFailed\nDownloadFailed\nInvalidRedirect\nVerified fictional activities, document dates, bounded downloads and redacted failures'
if ! "$bin/broker-reporting-rehearsal" 2>&1 | cmp -s - <(printf '%s\n' "$expected"); then
  echo 'Broker reporting rehearsal failed its output contract' >&2
  exit 1
fi
echo 'Verified fictional activities, document dates, bounded downloads and redacted failures'
"$bin/broker-funding-rehearsal"
"$bin/broker-availability-rehearsal"
"$bin/broker-crypto-wallet-rehearsal"
"$bin/broker-rebalance-rehearsal"
"$bin/broker-ipo-rehearsal"
"$bin/broker-lending-rehearsal"
"$bin/broker-tokenization-rehearsal"
"$bin/broker-eu-account-rehearsal"
"$bin/broker-uk-account-rehearsal"
"$bin/broker-gift-city-rehearsal"
"$bin/broker-regional-origin-matrix"
"$bin/broker-fix-profile-rehearsal"
