#!/usr/bin/env bash
# Prints OK, LATE, LOCAL_ONLY, STARTING or FAILED. Exit code 1 only for FAILED.
# The age of the last off-site copy decides; REQUIRE_OFFSITE=false is for test environments and can never report OK.
set -euo pipefail
f="${STATE_DIR:?}/status.json"; now=${NOW:-$(date -u +%s)}
v() { sed -n "s/.*\"$1\":\([0-9]*\).*/\1/p" "$f"; }
started=$(cat "$STATE_DIR/started" 2>/dev/null || echo "$now")
if [[ "${REQUIRE_OFFSITE:-true}" == false ]]; then key=last_success; good=LOCAL_ONLY; else key=last_offsite; good=OK; fi
last=0; [[ ! -s "$f" ]] || last=$(v $key); last=${last:-0}
if [[ $last == 0 ]]; then
  [[ $((now-started)) -le 1800 ]] && { echo STARTING; exit 0; }
  echo "FAILED never"; exit 1
fi
age=$((now-last))
if   [[ $age -gt 21600 ]]; then echo "FAILED age=${age}s"; exit 1
elif [[ $age -gt 14400 ]]; then echo "LATE age=${age}s"
else echo "$good age=${age}s"; fi
