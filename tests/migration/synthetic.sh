#!/usr/bin/env bash
# A synthetic source, the size of some days of the real one: the old system lives through the hours, then its portable archive is made with the
# same script as the real one. In two steps, because the scan rows are filled in by the Node side (tests/migration/data.mjs).
#   synthetic.sh source     the databases b8_test_1 (with the test clock) and b8_test_2 (with the real objects and the data)
#   synthetic.sh archive    /w/set and /w/key
. "$(dirname "$0")/../../db/tests/common.sh"
from=2026-12-17T14:00Z; to=${TO:-2026-12-21T16:00Z}
if [[ "$1" == source ]]; then
  build_source b8_test_1; q -d b8_test_1 -c "alter database b8_test_1 set timezone='UTC'"; q -d b8_test_1 -f db/tests/clock.sql
  q -d b8_test_1 -c "update crypto_b5.paper_config set since_at='$from'" -f db/tests/world.sql -f db/tests/rpc_old.sql -f db/tests/hour.sql
  q -d b8_test_1 -c "select format('select t.hour(%L);',h) from generate_series('$from'::timestamptz,'$to'::timestamptz,interval '1 hour') h" > "$tmp/h"; q -d b8_test_1 -f "$tmp/h" >/dev/null
  build_source b8_test_2; pg_dump -a --disable-triggers -n 'crypto_*' -T crypto_b7.reader -T crypto_b2.access_guard -d b8_test_1 > "$tmp/data" 2>/dev/null
  { echo 'begin; set session_replication_role=replica;'; q -d b8_test_2 -c "select 'truncate '||string_agg(c.oid::regclass::text,',')||';' from pg_class c join pg_namespace n on n.oid=relnamespace where relkind='r' and nspname like 'crypto\_%'"; cat "$tmp/data"; echo 'commit;'; } | grep -vE '^\\(un)?restrict ' | q -d b8_test_2 -f - >/dev/null
  q -d b8_test_2 -c "create schema supabase_migrations; create table supabase_migrations.schema_migrations(version text primary key); insert into supabase_migrations.schema_migrations values ('1'); create schema cron; create table cron.job(jobid int,command text); insert into cron.job values (1,'x'); create schema net; create table net._http_response(id int,content text); insert into net._http_response values (1,'x')"
else
  age-keygen -o /w/key 2>/dev/null; age-keygen -y /w/key > "$tmp/pub"; mkdir "$tmp/arch"; chmod 0777 "$tmp/arch"; token=$(backup/host_check.sh "$tmp/arch" | sed 's/.*=//')
  PGDATABASE=b8_test_2 ANY_MINUTE=1 AGE_RECIPIENTS="$tmp/pub" ARCHIVE_DIR_TOKEN="$token" backup/source_archive.sh crypto_ai "$tmp/arch"; mv "$tmp"/arch/crypto_ai-* /w/set; q -d postgres -c 'drop database b8_test_1' -c 'drop database b8_test_2' -c 'drop role anon' -c 'drop role authenticated' # the target has no roles of Supabase
fi
