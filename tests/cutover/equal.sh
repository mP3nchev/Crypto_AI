#!/usr/bin/env bash
# F67R-04: what db/period_lib.sh answers to every decision in a directory: one line, 1 allowed, 0 refused. Changes nothing.
#   equal.sh <prepare|start> <directory> <period>          prepare: want_dates and GIT_SHA as "period.sh create" sets them
set -Eeuo pipefail; cd "$(dirname "$0")/../.."; . backup/lib.sh; . db/period_lib.sh
one() { if (GATE=$1; APPROVAL=$1.ok; permit "$2" "$3") >/dev/null 2>&1; then echo 1; else echo 0; fi; }
i=0; t=$(mktemp -d); for f in "$2"/*.json; do one "$f" "$1" "$3" > "$t/$(basename "$f")" & i=$((i+1)); [[ $((i%12)) != 0 ]] || wait; done; wait; cat "$t"/*.json; rm -rf "$t"
