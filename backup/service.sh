#!/usr/bin/env bash
# Runs backup.sh once per three hour window, after minute 20, and retries a failed window every ten minutes.
# The variables are for accelerated tests only; the defaults give the schedule of the specification.
set -uo pipefail
here=$(dirname "$0"); : "${STATE_DIR:?}"; period=${PERIOD_SECONDS:-10800}; offset=${OFFSET_SECONDS:-1200}; again=${RETRY_SECONDS:-600}; tick=${TICK_SECONDS:-20}
date -u +%s > "$STATE_DIR/started"
trap 'exit 0' TERM INT
retry=0
while :; do
  now=$(date -u +%s); slot=$(( (now-offset)/period )); done_slot=$(cat "$STATE_DIR/slot" 2>/dev/null || echo -1)
  if [[ $slot != "$done_slot" && $now -ge $retry ]]; then
    if "$here/backup.sh"; then echo "$slot" > "$STATE_DIR/slot"; else retry=$(($(date -u +%s)+again)); fi
  fi
  # For /healthz of the API, which must not see the archives in STATE_DIR.
  if [[ -n "${STATUS_FILE:-}" ]]; then printf '%s %s\n' "$(date -u +%s)" "$("$here/health.sh" || true)" > "$STATUS_FILE.new" && mv "$STATUS_FILE.new" "$STATUS_FILE"; fi
  sleep "$tick" & wait $!
done
