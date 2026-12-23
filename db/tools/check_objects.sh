#!/usr/bin/env bash
# Compares the crypto_* objects of a database with those of the running system: only the allowed differences may be found.
#   check_objects.sh <database>
set -Eeuo pipefail
cd "$(dirname "$0")/../.."; export LC_ALL=C; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
sed -n 's/^< //p' db/tests/allowed_differences.txt | sort > "$t/allowed"
sort db/live/objects.txt | comm -23 - "$t/allowed" > "$t/want"
psql -XqAt -v ON_ERROR_STOP=1 -d "${1:?database}" -f db/tests/fingerprint.sql | sort > "$t/have"
[[ $(wc -l < "$t/want") -gt 700 ]] && diff "$t/want" "$t/have" >&2 || { echo 'ERROR OBJECTS_DIFFER' >&2; exit 1; }
echo "OK objects=$(wc -l < "$t/have")"
