#!/usr/bin/env bash
# Archives of a Supabase project (spec 3.6). Reads only.
#   source_archive.sh <crypto_ai|legacy> <output directory prepared by host_check.sh>
# Needs PostgreSQL 17 client tools, age, a libpq service or PG* variables, and AGE_RECIPIENTS (a file with public keys)
# and ARCHIVE_DIR_TOKEN from host_check.sh.
. "$(dirname "$0")/lib.sh"
kind=${1:-}; out=${2:-}
[[ "$kind" == crypto_ai || "$kind" == legacy ]] && [[ -n "$out" ]] || die 'usage: source_archive.sh <crypto_ai|legacy> <directory>' 2
need psql pg_dump pg_restore age sha256sum
[[ -s "${AGE_RECIPIENTS:-}" ]] || die AGE_RECIPIENTS_MISSING 2
! grep -q 'AGE-SECRET-KEY' "$AGE_RECIPIENTS" || die PRIVATE_KEY_AS_RECIPIENT 2
[[ $(pg_dump --version | grep -oE '[0-9]+' | head -1) == 17 ]] || die CLIENT_NOT_17 2
require_private_output "$out"; out=$out_real
# The scanner, the monitor and the skip cron work in the first minutes of every hour.
minute=$(date -u +%-M); [[ "${ANY_MINUTE:-}" == 1 || ( $minute -ge 20 && $minute -le 55 ) ]] || die OUTSIDE_WINDOW_20_55 3
stamp=$(date -u +%Y%m%dT%H%M%SZ); dir="$out/$kind-$stamp"; mkdir "$dir"
trap 'rc=$?; [[ $rc == 0 ]] || { rm -rf "$dir"; echo "FAILED $kind" >&2; }' EXIT
log="$dir/.log"
snapshot_open "$log"
if [[ $kind == crypto_ai ]]; then
  schemas='^crypto_(b2|b4|b5|b7|skip)$'; scope='^(public|crypto_.*|supabase_migrations)$'
  dump_encrypted "$dir/source.dump.age" --snapshot="$SNAPSHOT" -n public -n 'crypto_*' -n supabase_migrations || die SOURCE_DUMP
  dump_encrypted "$dir/portable.dump.age" --snapshot="$SNAPSHOT" --no-owner --no-privileges \
    -n crypto_b2 -n crypto_b4 -n crypto_b5 -n crypto_b7 -n crypto_skip -T crypto_b7.reader --exclude-table-data=crypto_b2.access_guard || die PORTABLE_DUMP
  for t in cron.job net._http_response; do # evidence only, never restored
    { printf "begin isolation level repeatable read read only; set transaction snapshot '%s';\n" "$SNAPSHOT"
      echo "\\copy (select * from $t) to stdout with (format csv, header)"; } | psql -XqAt -v ON_ERROR_STOP=1 | age -R "$AGE_RECIPIENTS" -o "$dir/$t.csv.age" || die "CSV_$t"
  done
else
  schemas='^public$'; scope='^public$'
  dump_encrypted "$dir/source.dump.age" --snapshot="$SNAPSHOT" -n public || die SOURCE_DUMP
fi
manifest "$schemas" yes "$SNAPSHOT" > "$dir/.manifest" || die MANIFEST
inventory "$scope" "$SNAPSHOT" > "$dir/.inventory" || die INVENTORY
grep -q '^table ' "$dir/.manifest" || die EMPTY_MANIFEST
inventory_complete "$dir/.inventory" "$dir/.manifest" || die INVENTORY_INCOMPLETE
snapshot_close
age -R "$AGE_RECIPIENTS" -o "$dir/inventory.txt.age" "$dir/.inventory"
age -R "$AGE_RECIPIENTS" -o "$dir/manifest.txt.age" "$dir/.manifest"
tables=$(grep -c '^table ' "$dir/.manifest"); rm -f "$dir/.manifest" "$dir/.inventory" "$log"
(cd "$dir" && sha256sum -- *.age > SHA256SUMS)
echo "OK $kind tables=$tables files=$(wc -l < "$dir/SHA256SUMS") set=$(basename "$dir")"
