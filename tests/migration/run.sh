#!/usr/bin/env bash
# Stage 6, T1 to T6 (TECHNICAL_SPEC 11.2): the old and the new system get the same inputs, and their results are compared exactly.
#   tests/migration/run.sh                                        synthetic archive, made here; proves the method, not the real period
#   tests/migration/run.sh --archive <set> --key <age identity>   the downloaded portable archive of the real period
#   --work <directory>                                          keep the canonical texts (private with a real archive)
#   --out <directory>   for summary.json (default: tests/migration/out, which Git ignores)
# Needs Docker, Node 22 and alasql@4.23.5. Works only in its own container, which has no network, and removes it.
# Exit: 0 all proven, 1 a difference or an error, 3 an input is missing (NOT PROVEN). Values of the archive are never printed.
set -Eeuo pipefail
cd "$(dirname "$0")/../.."; here=tests/migration; set_dir='' key='' work='' out=$here/out
while [[ $# -gt 0 ]]; do case "$1" in --archive) set_dir=$2; shift 2 ;; --key) key=$2; shift 2 ;; --out) out=$2; shift 2 ;; --work) work=$2; shift 2 ;; *) sed -n '2,9p' "$0"; exit 2 ;; esac; done
mkdir -p "$out"; rm -f "$out/summary.json"; w=$(mktemp -d); chmod 0777 "$w"; c=mig$$-$RANDOM; img=${TEST_IMAGE:-crypto-ai-backup:dev}
not_proven() { node $here/data.mjs not-proven "$out" "$1"; exit 3; }
trap 'docker rm -fv $c >/dev/null 2>&1 || true; docker run --rm -v "$w:/w" --entrypoint sh "$img" -c "rm -rf /w/*" >/dev/null 2>&1 || true; rm -rf "$w"' EXIT
if [[ -n "$set_dir$key" ]]; then
  data=archive; [[ -s "$set_dir/SHA256SUMS" && -s "$set_dir/portable.dump.age" && -s "$set_dir/manifest.txt.age" && -s "$key" ]] || not_proven 'the archive or its key is missing'
  (cd "$set_dir" && sha256sum --quiet -c SHA256SUMS) || { echo 'the archive differs from its checksums'; exit 1; }
  mkdir "$w/set"; cp "$set_dir"/* "$w/set/"; install -m 0644 "$key" "$w/key"
else data=synthetic; fi
docker run -d --name $c --network none -v "$PWD:/repo:ro" -v "$w:/w" -w /repo -e THROWAWAY=yes -e PGHOST=127.0.0.1 -e PGUSER=postgres -e POSTGRES_PASSWORD=x -e PGPASSWORD=x -e TO="${TO:-}" \
  -e POSTGRES_INITDB_ARGS='--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8' --entrypoint docker-entrypoint.sh "$img" postgres -c timezone=UTC -c fsync=off -c listen_addresses='*' >/dev/null
for i in $(seq 120); do docker exec $c psql -Xqc 'select 1' >/dev/null 2>&1 && break; [[ $i != 120 ]] || { docker logs $c; exit 1; }; sleep 0.5; done
say() { echo "== $1 ($(($(date +%s)-t0)) s)"; }; t0=$(date +%s)
sql() { docker exec -i $c psql -XqAt -v ON_ERROR_STOP=1 "$@"; }
if [[ $data == synthetic ]]; then
  say 'synthetic history'; docker exec $c bash $here/synthetic.sh source
  body="select crypto_b4.base_run(jsonb_build_object('op','done','T',t,'scan_cycle_id',scan_cycle_id))::text from crypto_b4.scan_cycles c where finished_at is not null and exists(select from crypto_b4.scan_results r where r.scan_cycle_id=c.scan_cycle_id) order by t"
  sql -d b8_test_2 -c "$body" | node $here/data.mjs rows | sql -d b8_test_2 -f -; sql -d b8_test_2 -c "$body" | node $here/data.mjs decisions | sql -d b8_test_2 -f -
  docker exec $c bash $here/synthetic.sh archive; docker exec $c chmod -R a+rX /w/set
fi
say 'restore and load'; docker exec $c bash $here/replay.sh load
sql -d mig_history -c "select jsonb_build_object('symbols',(select jsonb_agg(distinct symbol) from crypto_b5.paper_positions),'days',(select jsonb_agg(d order by d) from (select distinct (available_at at time zone 'UTC')::date d from crypto_b5.paper_positions where available_at is not null) x),'ids',(select jsonb_agg(i) from (select min(signal_id) i from crypto_b5.paper_positions group by status,reason,side) x),'pages',(select count(*)/50 from crypto_b5.paper_positions))::text" | node $here/data.mjs questions > "$w/reports.args"
say 'engine'; docker exec $c bash $here/replay.sh engine & a=$!; docker exec $c bash $here/replay.sh scenarios & b=$!; wait $a; wait $b
say 'reports'; docker exec $c bash $here/replay.sh reports; docker exec $c chmod -R a+rX /w/out
[[ -z "$work" ]] || cp -r "$w/out" "$w/set" "$w/reports.args" "$work/"
say 'comparison'; rc=0; node $here/data.mjs compare "$w" "$out" $data || rc=$?; say "end, exit $rc"; exit $rc
