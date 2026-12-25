#!/usr/bin/env bash
# T10 with a synthetic market and a moved clock: the old system lives one night, the copy lives the same night with the new Monitor and SKIPPED.
# On the host: tests/migration/night.sh. Proves the procedure, not a real night.
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
if [[ "${1:-}" != inside ]]; then
  w=$(mktemp -d); chmod 0777 "$w"; c=night$$-$RANDOM; img=${TEST_IMAGE:-crypto-ai-backup:dev}
  trap 'docker rm -fv $c >/dev/null 2>&1 || true; docker run --rm -v "$w:/w" --entrypoint sh "$img" -c "rm -rf /w/*" >/dev/null 2>&1 || true; rm -rf "$w"' EXIT
  docker run -d --name $c --network none -v "$PWD:/repo:ro" -v "$w:/w" -w /repo -e THROWAWAY=yes -e PGHOST=127.0.0.1 -e PGUSER=postgres -e POSTGRES_PASSWORD=x -e PGPASSWORD=x \
    -e POSTGRES_INITDB_ARGS='--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8' --entrypoint docker-entrypoint.sh "$img" postgres -c timezone=UTC -c fsync=off -c listen_addresses='*' >/dev/null
  for i in $(seq 120); do docker exec $c psql -Xqc 'select 1' >/dev/null 2>&1 && break; sleep 0.5; done
  docker exec $c bash tests/migration/night.sh inside; docker exec $c chmod -R a+rwX /w/night /w/late /w/empty; node tests/migration/night_check.mjs "$w"; exit
fi
. db/tests/common.sh; export PGOPTIONS='-c client_min_messages=warning'; N=ops/night.sh; name=tech3_2026_12
# A night without the faults that t.hour makes on purpose: one Monitor and one SKIPPED in each hour.
quiet="create function t.night(h timestamptz) returns void language plpgsql as \$\$begin perform tclock.set(h+interval '5 minutes 8 seconds');perform t.monitor();perform tclock.set(h+interval '10 minutes 5 seconds');perform rpc.skip_hour('good');end\$\$"
night() { q -d "$1" -c "set default_transaction_read_only=off; select t.night(h) from generate_series('${e}T23:00Z'::timestamptz,'${m}T$2:00Z',interval '1 hour') h" >/dev/null; }
live() { q -d b8_test_1 -c "select t.hour(h) from generate_series('$1'::timestamptz,'$2'::timestamptz,interval '1 hour') h" >/dev/null; }
build_source b8_test_1; q -d b8_test_1 -c "alter database b8_test_1 set timezone='UTC'"; q -d b8_test_1 -f db/tests/clock.sql
q -d b8_test_1 -c "update crypto_b5.paper_config set since_at='2026-12-17T14:00Z'" -f db/tests/world.sql -f db/tests/rpc_old.sql -f db/tests/hour.sql -c "$quiet"
age-keygen -o /w/key 2>/dev/null; age-keygen -y /w/key > "$tmp/pub"
archive() { # archive <name>: the state of the old system now, through a database with its real objects
  build_source b8_test_2; pg_dump -a --disable-triggers -n 'crypto_*' -T crypto_b7.reader -T crypto_b2.access_guard -d b8_test_1 > "$tmp/data" 2>/dev/null
  { echo 'begin; set session_replication_role=replica;'; q -d b8_test_2 -c "select 'truncate '||string_agg(c.oid::regclass::text,',')||';' from pg_class c join pg_namespace n on n.oid=relnamespace where relkind='r' and nspname like 'crypto\_%'"; cat "$tmp/data"; echo 'commit;'; } | grep -vE '^\\(un)?restrict ' | q -d b8_test_2 -f - >/dev/null
  q -d b8_test_2 -c "create schema supabase_migrations; create table supabase_migrations.schema_migrations(version text primary key); insert into supabase_migrations.schema_migrations values ('1'); create schema cron; create table cron.job(jobid int,command text); insert into cron.job values (1,'x'); create schema net; create table net._http_response(id int,content text); insert into net._http_response values (1,'x')"
  mkdir "$tmp/a$1"; chmod 0777 "$tmp/a$1"; PGDATABASE=b8_test_2 ANY_MINUTE=1 AGE_RECIPIENTS="$tmp/pub" ARCHIVE_DIR_TOKEN="$(backup/host_check.sh "$tmp/a$1" | sed 's/.*=//')" backup/source_archive.sh crypto_ai "$tmp/a$1" >/dev/null; mkdir "/w/$1"; mv "$tmp/a$1"/crypto_ai-* "/w/$1/"; q -d postgres -c 'drop database b8_test_2'; }
# The evening is the first one after three days in which a position is open.
live 2026-12-17T14:00Z 2026-12-19T22:00Z; for day in 19 20 21 22; do e=2026-12-$day; [[ "$(q -d b8_test_1 -c "select count(*) from crypto_b5.paper_positions where status='OPEN'")" == 0 ]] || break; live "2026-12-${day}T23:00Z" "2026-12-$((day+1))T22:00Z"; done
m=2026-12-$((day+1)); archive evening; night b8_test_1 07; archive morning
q -d postgres -c 'drop database b8_test_1' -c 'drop role anon' -c 'drop role authenticated'; db/period.sh init isolated >/dev/null
expect OUTSIDE_22_20_TO_24_00 'a night cannot start in the afternoon' env NIGHT_NOW="${e}T15:00Z" $N start /w/evening/* /w/key $name
expect ARCHIVE_IS_NOT_OF_THIS_EVENING 'with the real clock the archive has to be of this evening' bash -c 'date(){ if [[ "$*" == *"-d now"* ]]; then command date -u -d 2026-12-19T22:40Z "${@: -1}"; else command date "$@"; fi; }; export -f date; '"$N start /w/evening/* /w/key $name"
expect MOMENT_NOT_READABLE 'a chosen moment that is not there' env MOMENT=/w/none NIGHT_NOW="${e}T22:40Z" $N start /w/evening/* /w/key $name; echo '{"from":1}' > /w/moment
MOMENT=/w/moment NIGHT_NOW="${e}T22:40Z" $N start /w/evening/* /w/key $name | tail -1
eq 'the Monitor is allowed, the Scanner is not' "$(q -d crypto_app -c "select crypto_app.live()->>'scanner_approved'")$(q -d crypto_$name -c "set timezone='UTC'; select scan_end from ops.period")" "false$e 22:00:00+00"
q -d crypto_$name -c 'set default_transaction_read_only=off' -f db/tests/clock.sql -f db/tests/world.sql -f db/tests/rpc_new.sql -c "select setval('tclock.ids',500000)" -c "$quiet" >/dev/null
q -d postgres -c "create database b8_test_3 template crypto_$name"
night crypto_$name 07; expect OUTSIDE_07_06_TO_08_02 'the copy cannot be stopped after the morning scan' env NIGHT_NOW="${m}T08:05Z" $N stop $name /w/night
expect NIGHT_NOT_STOPPED 'no comparison with a night that still works' $N morning /w/morning/* /w/key /w/night
NIGHT_NOW="${m}T07:30Z" $N stop $name /w/night; expect 'permission denied' 'afterwards nothing is written' psql -XqAt -v ON_ERROR_STOP=1 -U crypto_api -d crypto_$name -c 'select api.control(null)'
$N morning /w/morning/* /w/key /w/night | tail -1
NIGHT_NOW="${e}T12:00Z" $N choose $name /w/night; expect ALREADY_CHOSEN 'a moment is chosen once' $N choose $name /w/night; $N replay $name /w/night
# The same night, but the last Monitor of the copy starts 70 seconds later: it reads one minute further.
night b8_test_3 06; q -d b8_test_3 -c "set default_transaction_read_only=off; select tclock.set('${m}T07:06:18Z'); select t.monitor(); select tclock.set('${m}T07:10:05Z'); select rpc.skip_hour('good')" >/dev/null
q -d postgres -c "alter database crypto_$name rename to crypto_first_night" -c "alter database b8_test_3 rename to crypto_$name"; q -d crypto_app -c "update crypto_app.periods set status='DRAINING' where name='$name'"
NIGHT_NOW="${m}T07:30Z" $N stop $name /w/late; cp /w/night/old /w/night/morning.json /w/late/; mkdir -p /w/empty; finish
