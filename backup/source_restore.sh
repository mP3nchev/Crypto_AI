#!/usr/bin/env bash
# Checks a SOURCE archive: restores source.dump in an EMPTY plain PostgreSQL 17 database and compares data, owners, privileges,
# RLS, policies and code with the manifest and the inventory. For proof and reading only, never for running the system.
#   source_restore.sh <crypto_ai|legacy> <archive set directory> <age identity file>
# Creates the missing roles of the source without login, and stand-ins for the parts of schema auth that the source refers to.
. "$(dirname "$0")/lib.sh"
kind=${1:-}; set_dir=${2:-}; identity=${3:-}
[[ "$kind" == crypto_ai || "$kind" == legacy ]] && [[ -d "$set_dir" && -s "$identity" ]] || die 'usage: source_restore.sh <crypto_ai|legacy> <set> <identity>' 2
need psql pg_restore age sha256sum
require_empty_target
(cd "$set_dir" && sha256sum --quiet -c SHA256SUMS) >/dev/null 2>&1 || die CHECKSUM
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for f in source.dump manifest.txt inventory.txt; do
  [[ -s "$set_dir/$f.age" ]] || die "MISSING_$f"
  age -d -i "$identity" -o "$tmp/$f" "$set_dir/$f.age" 2>/dev/null || die DECRYPT
done
inventory_complete "$tmp/inventory.txt" "$tmp/manifest.txt" || die INVENTORY_INCOMPLETE
pg_restore -l "$tmp/source.dump" > "$tmp/list" || die DUMP_UNREADABLE
# The archive never holds passwords or the managed schemas.
! grep -vE '^;' "$tmp/list" | grep -E ' (auth|storage|realtime|vault) ' >&2 || die UNEXPECTED_OBJECT
sql() { psql -XqAt -v ON_ERROR_STOP=1 "$@"; }
{ sed -n 's/^role \([A-Za-z0-9_-]*\) .*/\1/p' "$tmp/inventory.txt"; echo supabase_admin; } | sort -u | while read -r r; do
  sql -v r="$r" <<<"select format('create role %I nologin',:'r') where not exists(select from pg_roles where rolname=:'r') \gexec" || die ROLES; done
sql <<'S' || die STAND_INS
create schema auth;
create table auth.users(id uuid primary key,email_confirmed_at timestamptz);
create function auth.uid() returns uuid language sql stable as 'select null::uuid';
create function auth.role() returns text language sql stable as 'select null::text';
create function auth.jwt() returns jsonb language sql stable as 'select null::jsonb';
S
# Schema public already exists in every database and carries built-in privileges; only its owner is set.
grep -vE ' SCHEMA - public ' "$tmp/list" > "$tmp/use" || die LIST
owner=$(sed -n 's/^owner schema public //p' "$tmp/inventory.txt")
sql -v o="$owner" <<<"select format('alter schema public owner to %I',:'o') \gexec" || die STAND_INS
r() { pg_restore --exit-on-error -L "$tmp/use" --section="$1" -d "$PGDATABASE" "$tmp/source.dump" >/dev/null 2>"$tmp/err" || { grep -m3 -E 'error:|Command was' "$tmp/err" >&2; die "RESTORE_$1"; }; }
sql -c "alter database \"$PGDATABASE\" set check_function_bodies=off" || die STAND_INS
r pre-data
r data
[[ "$(sql -c "select to_regclass('crypto_b7.reader') is null")" == t ]] || sql -c 'insert into auth.users(id) select user_id from crypto_b7.reader on conflict do nothing' || die STAND_INS
r post-data
sql -c 'analyze'
if [[ $kind == crypto_ai ]]; then schemas='^crypto_(b2|b4|b5|b7|skip)$'; scope='^(public|crypto_.*|supabase_migrations)$'; else schemas='^public$'; scope='^public$'; fi
manifest "$schemas" yes > "$tmp/manifest" || die MANIFEST
diff "$tmp/manifest.txt" "$tmp/manifest" > "$tmp/diff" || { cut -d' ' -f1-3 "$tmp/diff" | head -20 >&2; die MANIFEST_DIFFERS; }
inventory "$scope" > "$tmp/inventory" || die INVENTORY
# Role attributes, memberships, settings and extensions belong to the source server; they are recorded, not restored.
f() { grep -vE '^(role|member|setting|extension|end) ' "$1"; }
diff <(f "$tmp/inventory.txt") <(f "$tmp/inventory") > "$tmp/diff" || { grep '^[<>]' "$tmp/diff" | cut -c1-160 | head -20 >&2; die INVENTORY_DIFFERS; }
echo "OK $kind source tables=$(grep -c '^table ' "$tmp/manifest") facts=$(f "$tmp/inventory" | wc -l) match=yes"
