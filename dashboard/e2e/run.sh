#!/usr/bin/env bash
# The Dashboard image in a real Chromium, with the real API and PostgreSQL 17.
#   dashboard/e2e/run.sh [desktop|mobile|errors|image ...]   needs Docker, Node 22, `npm ci` in api/, Playwright, crypto-ai-{dashboard,api,backup}:dev
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
suites=("$@"); [[ $# -gt 0 ]] || suites=(desktop mobile errors image); bad=0
for s in "${suites[@]}"; do echo "== $s"; out=$(mktemp); file=$s; [[ $s != desktop && $s != mobile ]] || file=routes
  VIEW=$s node --test --test-reporter=spec --test-timeout=300000 "dashboard/e2e/$file.test.mjs" 2>&1 | tee "$out" || bad=1; grep -q '^ℹ pass [1-9]' "$out" && grep -q '^ℹ fail 0' "$out" && grep -q '^ℹ skipped 0' "$out" || bad=1; rm -f "$out"; done
[[ $bad == 0 ]] && echo 'BROWSER ALL PASS'
