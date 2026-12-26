#!/usr/bin/env bash
# The database of a period and the register as they are now, encrypted for the owner. Reads only.  keep.sh <directory> <period>
set -Eeuo pipefail
cd "$(dirname "$0")/.."; . backup/lib.sh; . db/period_lib.sh; dir=${1:-}; name=${2:-}
[[ -d "$dir" && "$name" =~ ^[a-z][a-z0-9_]{2,40}$ ]] || die 'usage: keep.sh <directory> <period>' 2
[[ -s "${AGE_RECIPIENTS:-}" ]] || die AGE_RECIPIENTS_MISSING; ! grep -q 'AGE-SECRET-KEY' "$AGE_RECIPIENTS" || die PRIVATE_KEY_AS_RECIPIENT; need pg_dump age sha256sum
umask 077; set_dir="$dir/rollback-$name-$(date -u +%Y%m%dT%H%M%SZ)"; mkdir "$set_dir"
for d in "crypto_$name" "$app"; do pg_dump -Fc "$d" | age -R "$AGE_RECIPIENTS" -o "$set_dir/$d.dump.age" || die "DUMP_$d"; PGDATABASE=$d manifest '.' yes | age -R "$AGE_RECIPIENTS" -o "$set_dir/$d.manifest.age"; done
(cd "$set_dir" && sha256sum ./*.age > SHA256SUMS && sha256sum --quiet -c SHA256SUMS); echo "OK dump files=$(wc -l < "$set_dir/SHA256SUMS")"
