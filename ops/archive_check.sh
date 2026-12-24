#!/usr/bin/env bash
# M7-02: what audit A3 needs to know about the restored archive, as one JSON. Reads only; tried as the roles of the application, not only looked up.
#   archive_check.sh <period> <archive set> <identity>      after db/restore_period.sh and "period.sh archive"; connection PG* of a superuser
set -Eeuo pipefail
cd "$(dirname "$0")/.."; . backup/lib.sh; . db/period_lib.sh; name=${1:-}; [[ "$name" =~ ^[a-z][a-z0-9_]+$ && -d "${2:-}" && -s "${3:-}" ]] || die 'usage: archive_check.sh <period> <set> <identity>' 2
db=crypto_$name; tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT; bad=(); row() { sq -d "$app" -v n="$name" <<<"select $1 from crypto_app.periods where name=:'n'"; }
is() { if [[ "$2" == "$3" ]]; then echo "ok $1"; else echo "FAIL $1: $2"; bad+=("$1"); fi; }
sha=$(archive_sha "$2"); is 'the archive is whole' "$(cd "$2" && sha256sum --quiet -c SHA256SUMS >/dev/null 2>&1 && echo yes)" yes; is 'identity in the register' "$(row "concat_ws(' ',status,origin,archive_sha)")" "ARCHIVED restored $sha"
is 'mark on the database' "$(db_comment "$db")" "finished restore_period.sh archive=$sha"; is 'dates' "$(row "concat_ws(' ',to_char(warmup_from at time zone 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"'),to_char(starts_at at time zone 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"'),to_char(scan_end at time zone 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"'),to_char(drain_end at time zone 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"'))")" "$(awk -v n="$name" '$1==n {print $2,$3,$4,$5}' db/archived_periods.txt)"
is 'objects and fingerprint' "$(db/tools/check_objects.sh "$db" >/dev/null 2>&1 && echo same)" same; is 'migrations' "$(db/migrate.sh "$db" period --check >/dev/null 2>&1 && echo complete)" complete
f() { grep -vE '^table crypto_(b7\.reader|b2\.access_guard) '; }; age -d -i "$3" "$2/manifest.txt.age" 2>/dev/null | f > "$tmp/want" || true; PGDATABASE=$db manifest '^crypto_(b2|b4|b5|b7|skip)$' yes | f > "$tmp/have"
is 'rows and reports are those of the old system' "$([[ -s "$tmp/want" ]] && cmp -s "$tmp/want" "$tmp/have" && echo same)" same; reports=$(grep -c '^report' "$tmp/want" || true); is 'the manifest holds reports' "$([[ $reports -gt 0 ]] && echo yes)" yes
as() { psql -XqAt -v ON_ERROR_STOP=1 -d "$db" -c "set role $1" -c "set default_transaction_read_only=off" -c "$2" 2>&1 || true; }
is 'report as crypto_report' "$(as crypto_report "select api.report()->>'run'")" b4; for r in crypto_report crypto_api; do for q in "update crypto_b5.paper_config set balance=balance" "select api.control('{}')" "select api.skip_begin(now())" "create table public.x(i int)"; do is "$r cannot: ${q%% set*}" "$(as $r "$q" | grep -c 'permission denied')" 1; done; done
is 'crypto_api has no way in' "$(sq -d postgres -c "select has_database_privilege('crypto_api','$db','connect')")" f; is 'read only by default' "$(sq -d "$db" -c "select current_setting('default_transaction_read_only')")" on
sq -d postgres -v p="$name" -v a="$sha" -v m="$(sha256sum < "$tmp/want" | cut -d' ' -f1)" -v t="$(grep -c '^table ' "$tmp/want" || true)" -v r="$reports" -v y="${SYNTHETIC:-yes}" -v b="$(IFS='|'; echo "${bad[*]:-}")" <<'S'
select jsonb_build_object('kind','archive','period',:'p','at',to_char(clock_timestamp() at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'synthetic',:'y'<>'no','archive_sha',:'a','manifest_sha',:'m','tables',:'t'::int,'reports',:'r'::int,'result',case when :'b'='' then 'PASS' else 'FAIL' end,'failed',string_to_array(nullif(:'b',''),'|'));
S
[[ ${#bad[@]} == 0 ]]
