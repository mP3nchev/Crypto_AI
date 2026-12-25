#!/usr/bin/env bash
# The workflows in a real n8n of the server's version, against the real API and PostgreSQL 17, on a network without a way out.
#   n8n/test/run.sh [equal|skipped|faults|breaks|scan|smoke|control ...]     needs Docker, Node 22, `npm ci` in api/, crypto-ai-{api,backup}:dev
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
suites=("$@"); [[ $# -gt 0 ]] || suites=(equal skipped faults breaks scan smoke control); bad=0
for s in "${suites[@]}"; do echo "== $s"; out=$(mktemp); node --test --test-reporter=spec --test-timeout=900000 "n8n/test/$s.test.mjs" 2>&1 | tee "$out" || bad=1; grep -q '^ℹ pass [1-9]' "$out" && grep -q '^ℹ fail 0' "$out" && grep -q '^ℹ skipped 0' "$out" || bad=1; rm -f "$out"; done
[[ $bad == 0 ]] && echo 'N8N ALL PASS'
