#!/usr/bin/env bash
# F67-08: a backup set holds every registered period; a recovery of several databases, also archived, aborted, draining and planned ones; a set
# without one of them, interruptions, repetition; and no writing before the owner says so after a proven backup.
. "$(dirname "$0")/common.sh"
P=db/period.sh; g=$(( $(date +%s) / 7200 * 7200 )); t() { date -u -d "@$((g + $1 * 3600))" +%FT%TZ; }
mk() { $P create "$1" "$(t "$2")" "$(t $(($2+24)))" "$(t $(($2+98)))" "$(t $(($2-4)))" | grep -qx "OK created $1"; }
st() { q -d crypto_app -c "select status from crypto_app.periods where name='$1'"; }
put() { q -d crypto_app -c "update crypto_app.periods set status='$2' where name='$1'"; } # only the status of this test is written by hand
live() { put "$1" "$2"; q -d "crypto_$1" -c 'grant execute on function api.control(jsonb),api.skip_begin(timestamptz),api.skip_finish(jsonb) to crypto_api'; } # its warmup is far ahead, so by hand too
rights() { q -d "crypto_$1" -c "select concat_ws(' ',has_database_privilege('crypto_api',current_database(),'connect'),current_setting('default_transaction_read_only'),has_function_privilege('crypto_api','api.control(jsonb)','execute'),has_function_privilege('crypto_api','api.skip_begin(timestamptz)','execute'),has_database_privilege('crypto_report',current_database(),'connect'))"; }
ours() { q -d postgres -c "select coalesce(string_agg(datname,' ' order by datname),'none') from pg_database where datname like 'crypto\_%'"; }
gone() { q -d postgres -c "select format('drop database %I;',datname) from pg_database where datname like 'crypto\_%'" | psql -Xq -v ON_ERROR_STOP=1 -d postgres 2>/dev/null; }
all='first second third fourth'; state() { for d in $all; do echo "$d $(q -d "crypto_$d" -f db/tests/state.sql | md5sum)"; done; q -d crypto_app -c 'select to_jsonb(p) from crypto_app.periods p order by name' -c 'select to_jsonb(l) from crypto_app.period_log l order by id' | md5sum; }

echo '== The server with one period of each kind'
$P init isolated >/dev/null; mk first 4; $P warmup first >/dev/null; put first DRAINING; $P close first >/dev/null; $P archive first >/dev/null
sum=$(printf 'd%.0s' $(seq 64)); q -d crypto_app -c "update crypto_app.periods set origin='restored',archive_sha='$sum' where name='first'"
mk second 200; live second ACTIVE; $P abort second --decision 'Stopped in this test.' >/dev/null; mk fifth 900; $P discard fifth >/dev/null; mk fourth 600; mk third 400; live third DRAINING
for d in $all; do q -d "crypto_$d" -c "set default_transaction_read_only=off" -c "update crypto_b5.paper_config set since_at='2030-01-0$((${#d}-3))'"; done # each has something of its own
eq 'four periods and a discarded one' "$(for d in $all fifth; do echo "$d=$(st "$d")"; done | xargs)" 'first=ARCHIVED second=ABORTED third=DRAINING fourth=PLANNED fifth=DISCARDED'

echo '== The set'
age-keygen -o "$tmp/key" 2>/dev/null; mkdir "$tmp/sec" "$tmp/state" "$tmp/drive"; age-keygen -y "$tmp/key" > "$tmp/sec/recipients"; printf '[t]\ntype = alias\nremote = %s\n' "$tmp/drive" > "$tmp/sec/rclone.conf"
# With the settings of a real server; the off-site place is a directory here.
real() { env DATA_CLASS=real BACKUP_SECRETS="$tmp/sec" AGE_RECIPIENTS="$tmp/sec/recipients" RCLONE_CONFIG="$tmp/sec/rclone.conf" REMOTE=t:crypto-ai/test STATE_DIR="$tmp/state" "$@"; }
backup() { real DATABASES=crypto_app backup/backup.sh; }
q -d postgres -c 'alter database crypto_first rename to elsewhere'; expect DUMP_crypto_first 'a registered database that is not there fails the backup' backup; q -d postgres -c 'alter database elsewhere rename to crypto_first'
q -d crypto_app -c 'alter table crypto_app.periods rename to p2'; expect REGISTER_NOT_READ 'a register that cannot be read fails the backup' backup; q -d crypto_app -c 'alter table crypto_app.p2 rename to periods'
sleep 1; backup | grep -q 'offsite=yes$'; set=$(ls -d "$tmp"/drive/crypto-ai/test/2*); eq 'the settings name only the register; the set holds every period' "$(cd "$set" && ls -- *.dump.age | sed 's/.dump.age//' | xargs)" 'crypto_app crypto_first crypto_fourth crypto_second crypto_third'
before=$(state); gone; eq 'the server is empty' "$(ours)" none
R=(ops/recover.sh "$set" "$tmp/key")

echo '== Sets that are not complete change nothing, with and without --execute'
# without <directory> <file …>: the same set without these files, with checksums that fit
without() { local d=$tmp/$1/$(basename "$set"); shift; mkdir -p "$(dirname "$d")"; cp -r "$set" "$d"; (cd "$d" && rm -- "$@" && sha256sum -- *.age > SHA256SUMS); echo "$d"; }
for x in first second third fourth; do d=$(without "no$x" "crypto_$x.dump.age" "crypto_$x.manifest.age"); for e in '' --execute; do expect "SET_INCOMPLETE crypto_$x\$" "without $x ${e:-dry run}" ops/recover.sh "$d" "$tmp/key" $e; done; done
d=$(without two crypto_first.dump.age crypto_first.manifest.age crypto_second.dump.age crypto_second.manifest.age); expect 'SET_INCOMPLETE crypto_first crypto_second$' 'the archived and the aborted one are both named' ops/recover.sh "$d" "$tmp/key" --execute
d=$(without nomanifest crypto_first.manifest.age); expect NO_MANIFEST_crypto_first 'without the manifest of the archive' ops/recover.sh "$d" "$tmp/key" --execute; d=$(without noregister crypto_app.dump.age); expect REGISTER_NOT_IN_SET 'without the register' ops/recover.sh "$d" "$tmp/key" --execute
d=$(without extra crypto_fourth.manifest.age); cp "$set/crypto_fourth.manifest.age" "$d/"; expect FILES_DIFFER_FROM_CHECKSUMS 'a file that nobody signed' ops/recover.sh "$d" "$tmp/key" --execute; d=$(without changed crypto_fourth.manifest.age); echo x >> "$d/crypto_first.dump.age"; expect CHECKSUM 'a changed file' ops/recover.sh "$d" "$tmp/key" --execute
age-keygen -o "$tmp/other" 2>/dev/null; expect REGISTER_NOT_READABLE 'another key' ops/recover.sh "$set" "$tmp/other" --execute
"${R[@]}" | grep -qx "WOULD restore crypto_app crypto_first crypto_fourth crypto_second crypto_third from $(basename "$set"), periods=4"; pass 'a dry run names the databases'; eq 'nothing was created' "$(ours)" none

echo '== Interrupted and repeated'
fails() { AT=$1 bash -c 'pg_restore() { [[ "${PGDATABASE:-}" != "$AT" || "$*" == *periods* ]] || return 1; command pg_restore "$@"; }; export -f pg_restore; "$@"' _ "${R[@]}" --execute; }
expect RESTORE_crypto_second 'stopped at the third database' fails crypto_second; eq 'no register: the API knows no period' "$(ours)" 'crypto_first crypto_fourth crypto_second'; expect TARGET_UNKNOWN 'and no period can be resumed' $P resume fourth --decision 'Too early in this test.'
expect RESTORE_crypto_app 'stopped at the register' fails crypto_app; unread() { bash -c 'psql() { [[ "$*" != *"where status='"'ARCHIVED'"'"* ]] || return 3; command psql "$@"; }; export -f psql; "$@"' _ "${R[@]}" --execute; }; expect REGISTER_NOT_READ 'the archived periods cannot be read: not finished' unread; expect RECOVERY_NOT_FINISHED 'an unfinished register allows nothing' $P resume third --decision 'Too early in this test.'
five=crypto_app,crypto_first,crypto_fourth,crypto_second,crypto_third
"${R[@]}" --execute > "$tmp/out"; eq 'the same command goes on: what is whole is kept' "$(grep -c '^OK already' "$tmp/out") $(grep -c '^OK restored' "$tmp/out") $(tail -1 "$tmp/out")" "4 1 OK recovered set=$(basename "$set") databases=5 archive=$(sha256sum < "$set/SHA256SUMS" | cut -d' ' -f1) required=$five restored=$five archived=crypto_first:$sum"
eq 'every period is named with what is next' "$(sed -n 's/^PERIOD \([a-z]* [A-Z]* \(closed\|nothing\)\).*/\1/p' "$tmp/out" | sort | xargs)" 'first ARCHIVED nothing fourth PLANNED closed second ABORTED nothing third DRAINING closed'
eq 'rows, register and log are those before the disaster' "$(state)" "$before"
eq 'the rights: archived read only, nobody writes' "$(for d in $all; do rights "$d"; done | xargs -n5 | paste -sd,)" 'f on f f t,t off f f t,t off f f t,t off f f t'
"${R[@]}" --execute > "$tmp/out"; eq 'a third time changes nothing' "$(grep -c '^OK already' "$tmp/out") $(state)" "5 $before"
q -d crypto_third -c 'grant execute on function api.control(jsonb) to crypto_api'; expect RIGHTS_DIFFER_crypto_third 'a right that should not be there is found' "${R[@]}" --execute; q -d crypto_third -c 'revoke execute on function api.control(jsonb) from crypto_api'
q -d crypto_app -c "update crypto_app.periods set drain_end=drain_end+interval '1 hour' where name='fourth'"; expect PERIOD_DIFFERS_FROM_REGISTER_crypto_fourth 'a database of other dates is found' "${R[@]}" --execute; q -d crypto_app -c "update crypto_app.periods set drain_end=drain_end-interval '1 hour' where name='fourth'"

echo '== Closed for writing until the owner goes on'
same() { eq "$1" "$(st third) $(rights third) $(st fourth) $(rights fourth)" 'DRAINING t off f f t PLANNED t off f f t'; }
expect WRITE_HOLD_USE_RESUME 'drain of a DRAINING period' $P drain third; expect WRITE_HOLD_USE_RESUME 'warmup of a planned one' $P warmup fourth; same 'no command has opened anything'
expect DECISION_REQUIRED 'resume without a decision' $P resume third; expect DECISION_REQUIRED 'with an empty one' $P resume third --decision ok; for x in first:ARCHIVED second:ABORTED; do expect "STATUS_IS_${x#*:}_NOTHING_TO_RESUME" "resume of ${x%:*}" $P resume "${x%:*}" --decision 'Go on in this test.'; done
# From here like a real server: the kind is written by hand, everything else is as in production.
q -d crypto_app -c 'set session_replication_role=replica' -c "update crypto_app.environment set kind='operational'"; rm "$tmp/state/proofs"; go=(real $P resume third --decision 'Checked by the owner in this test.')
expect OWNER_RESTORE_PROOF_MISSING 'resume without a proven backup of this server' "${go[@]}"
sleep 1; backup | grep -q 'offsite=yes$'; new=$(ls -d "$tmp"/drive/crypto-ai/test/2* | tail -1); echo "PROOF $(basename "$new") $(age -d -i "$tmp/key" "$new/proof.age")" > "$tmp/sec/restore_proof"; cp "$tmp/state/proofs" "$tmp/proofs"
proof() { sed "s/ $1\b//" "$tmp/proofs" > "$tmp/state/proofs"; }; proof crypto_first; expect 'PROVEN_SET_WITHOUT crypto_first' 'the proven copy has no archive' "${go[@]}"; proof crypto_second; expect 'PROVEN_SET_WITHOUT crypto_second' 'the proven copy has no aborted period' "${go[@]}"; same 'still closed'
cp "$tmp/proofs" "$tmp/state/proofs"
# Killed between the log and the end of the hold: still closed, and repeating goes on with one line in the log.
bash -c 'psql() { if [[ "$*" == *"comment on database"* ]]; then kill -9 $$; fi; command psql "$@"; }; export -f psql; "$@"' _ "${go[@]}" >/dev/null 2>&1 || true; same 'killed before the hold ended'
eq 'resumed' "$("${go[@]}") $(rights third) $(q -d crypto_app -c "select count(*) from crypto_app.period_log where note like 'resumed after recovery: Checked%'")" 'RESUMED DRAINING t off t t t 1'
eq 'repeated' "$("${go[@]}")" 'ALREADY_RESUMED DRAINING'; eq 'drain works again' "$(real $P drain third)" ALREADY_DRAINING; expect WRITE_HOLD_USE_RESUME 'each period needs its own decision' real $P warmup fourth
eq 'a planned one is resumed, and stays closed until its warmup' "$(real $P resume fourth --decision 'Checked by the owner in this test.') $(rights fourth)" 'RESUMED PLANNED t off f f t'; expect 'NOT_ALLOWED no decision for start' 'which needs the decision to start' real $P warmup fourth
"${R[@]}" --execute > "$tmp/out"; eq 'the recovery once more takes nothing back' "$(grep -c 'already resumed by the owner' "$tmp/out") $(rights third)" '2 t off t t t'
finish
