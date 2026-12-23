#!/usr/bin/env bash
# The files that this repository adds to an image, its environment and its history must hold no credential.
set -euo pipefail
img=${1:?}; d=$(mktemp -d); c=$(docker create "$img"); trap 'docker rm -f "$c" >/dev/null; rm -rf "$d"' EXIT
for p in /opt/backup /app /usr/share/nginx/html; do docker cp "$c:$p" "$d/" 2>/dev/null || true; done
docker inspect "$img" > "$d/inspect"; docker history --no-trunc "$img" > "$d/history"
[[ $(find "$d" -type f | wc -l) -gt 2 ]] || { echo 'nothing to scan'; exit 1; }
if grep -rnE 'AGE-SECRET-KEY-1[A-Z0-9]{20}|gh[pousr]_[A-Za-z0-9]{30}|sb_secret_[A-Za-z0-9]+|eyJ[A-Za-z0-9_-]{20,}\.eyJ|-----BEGIN [A-Z ]*PRIVATE KEY|[0-9]{8,10}:[A-Za-z0-9_-]{35}|postgres(ql)?://[^ ]*:[^ @]+@' "$d"; then echo 'FAIL: secret-like value'; exit 1; fi
[[ "$(docker inspect -f '{{.Config.User}}' "$img")" =~ ^[1-9a-z] ]] || { echo 'FAIL: runs as root'; exit 1; }
echo "ok $img"
