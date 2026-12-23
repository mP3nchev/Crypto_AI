#!/usr/bin/env bash
# Restores the portable archive in an EMPTY plain PostgreSQL 17 database and compares it with the manifest (spec 3.6, steps 2-4 and 6).
#   portable_restore.sh <archive set directory> <age identity file>
. "$(dirname "$0")/lib.sh"
set_dir=${1:-}; identity=${2:-}
[[ -d "$set_dir" && -s "$identity" ]] || die 'usage: portable_restore.sh <set> <identity>' 2
need psql pg_restore age sha256sum
[[ "$(psql -XAtc "select current_setting('server_version_num')::int/10000")" == 17 ]] || die SERVER_NOT_17
[[ "$(psql -XAtc "select count(*) from pg_namespace where nspname !~ '^(pg_|information_schema|public)'")" == 0 ]] || die TARGET_NOT_EMPTY
(cd "$set_dir" && sha256sum --quiet -c SHA256SUMS) >/dev/null 2>&1 || die CHECKSUM
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
age -d -i "$identity" -o "$tmp/dump" "$set_dir/portable.dump.age" 2>/dev/null || die DECRYPT
age -d -i "$identity" -o "$tmp/manifest" "$set_dir/manifest.txt.age" 2>/dev/null || die DECRYPT
pg_restore -l "$tmp/dump" > "$tmp/all" || die DUMP_UNREADABLE
# Objects that only make sense in Supabase: the reader policy and the pg_net/pg_cron functions.
grep -vE ' (POLICY|FUNCTION crypto_skip (start_hour|finish_hour)\(|(COMMENT|ACL) .*(start_hour|finish_hour|reader))' "$tmp/all" > "$tmp/list" || die LIST
! grep -vE '^;' "$tmp/list" | grep -E ' (EXTENSION|PUBLICATION|EVENT TRIGGER) | crypto_b7 reader|(start|finish)_hour| public ' >&2 || die UNEXPECTED_OBJECT
r() { pg_restore --exit-on-error --no-owner --no-privileges -L "$tmp/list" --section="$1" -d "$PGDATABASE" "$tmp/dump" || die "RESTORE_$1"; }
r pre-data
r data
r post-data
psql -XqAt -v ON_ERROR_STOP=1 >/dev/null -c 'analyze'
manifest '^crypto_(b2|b4|b5|b7|skip)$' yes > "$tmp/actual" || die MANIFEST
# Excluded on purpose: reader is not in the archive and access_guard is restored empty.
f() { grep -vE '^table crypto_(b7\.reader|b2\.access_guard) ' "$1"; }
diff <(f "$tmp/manifest") <(f "$tmp/actual") > "$tmp/diff" || { cut -d' ' -f1-3 "$tmp/diff" | head -20 >&2; die MANIFEST_DIFFERS; }
bad=$(psql -XAt -v ON_ERROR_STOP=1 <<'S'
select 'function '||p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname ~ '^crypto_' and p.prosrc ~ '\m(auth|net|cron|storage|vault|extensions)\.'
union all select 'view '||schemaname||'.'||viewname from pg_views where schemaname ~ '^crypto_' and definition ~ '\m(auth|net|cron)\.'
union all select 'policy '||policyname from pg_policies
union all select 'guard' from crypto_b2.access_guard
union all select 'role '||rolname from pg_roles where rolname in ('anon','authenticated','service_role');
S
)
[[ -z "$bad" ]] || { echo "$bad" >&2; die SUPABASE_REFERENCE; }
echo "OK restored tables=$(grep -c '^table ' "$tmp/actual") lines=$(f "$tmp/actual" | wc -l) match=yes"
