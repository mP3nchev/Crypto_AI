#!/usr/bin/env bash
# The runner itself: a suite that is empty, too short, broken or wrongly counted has to fail the job.
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
for s in baseline rights skip period; do
  if out=$(SUITE_DIR=db/tests/negative db/tests/run.sh $s 2>&1); then echo "FAIL: accepted: $(sed -n 2p db/tests/negative/$s.sh)"; exit 1; fi
  grep -q "^SUITE FAILED: $s" <<<"$out" || { echo "$out"; exit 1; }; echo "ok refused: $(sed -n '2s/^# //p' db/tests/negative/$s.sh)"
done
if db/tests/run.sh nothing >/dev/null 2>&1; then echo 'FAIL: unknown suite accepted'; exit 1; fi; echo 'ok refused: unknown suite'
