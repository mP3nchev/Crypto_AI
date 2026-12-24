#!/usr/bin/env bash
# Inside the throwaway container: the register, a live period with synthetic data and an archived one.
. "$(dirname "$0")/../../db/tests/common.sh"
db/period.sh init isolated >/dev/null
q -d postgres -c "alter role crypto_api password 'api-password-api-password-api-password'; alter role crypto_report password 'report-password-report-password-report-p'"
period() { # period <name> <warmup> <start> <scan_end> <drain_end>
  new_db "crypto_$1"; q -d "crypto_$1" -v name="$1" -v warmup_from="$2" -v starts_at="$3" -v scan_end="$4" -v drain_end="$5" -f db/period.sql >/dev/null; }
period live1 2026-12-17T14:00Z 2026-12-17T16:00Z 2027-01-16T16:00Z 2027-01-20T16:00Z
q -d crypto_live1 -f db/tests/clock.sql -c "update crypto_b5.paper_config set since_at='2026-12-17T14:00Z'" -f db/tests/world.sql
q -d postgres -c "create database crypto_twin1 template crypto_live1 owner crypto_owner"
for d in live1 twin1; do q -d postgres -c "alter database crypto_$d set timezone='UTC'"; done
q -d crypto_twin1 -f db/tests/rpc_new.sql -f db/tests/hour.sql; [[ $1 == load ]] || q -d crypto_twin1 -f api/test/record.sql
period old1 2026-10-01T14:00Z 2026-10-01T16:00Z 2026-10-31T16:00Z 2026-11-04T16:00Z
# The rights of "period.sh archive".
q -d crypto_old1 <<'S'
revoke connect on database crypto_old1 from crypto_api;
revoke execute on all functions in schema api from crypto_api;
alter database crypto_old1 set default_transaction_read_only=on;
S
q -d crypto_app <<'S'
insert into crypto_app.periods(name,database,warmup_from,starts_at,scan_end,drain_end,status,prepared_at) values
 ('live1','crypto_live1','2026-12-17T14:00Z','2026-12-17T16:00Z','2027-01-16T16:00Z','2027-01-20T16:00Z','ACTIVE',now()),
 ('old1','crypto_old1','2026-10-01T14:00Z','2026-10-01T16:00Z','2026-10-31T16:00Z','2026-11-04T16:00Z','ARCHIVED',now()),
 ('plan1','crypto_plan1','2027-03-01T14:00Z','2027-03-01T16:00Z','2027-03-31T16:00Z','2027-04-04T16:00Z','PLANNED',null);
S
if [[ $1 == limits || $1 == load ]]; then # a third and a fourth period, for connections to many databases
  for d in old2 old3; do q -d postgres -c "create database crypto_$d template crypto_old1 owner crypto_owner"; q -d "crypto_$d" -c "update ops.period set name='$d'"; done
  q -d crypto_app -c "insert into crypto_app.periods(name,database,warmup_from,starts_at,scan_end,drain_end,status,prepared_at) select 'old'||n,'crypto_old'||n,warmup_from-n*interval '60 days',starts_at-n*interval '60 days',scan_end-n*interval '60 days',drain_end-n*interval '60 days',status,now() from crypto_app.periods,generate_series(2,3) n where name='old1'"
fi
[[ $1 != load ]] || q -d crypto_live1 -f db/tests/rpc_new.sql -f db/tests/hour.sql # the test makes the same hours in both databases
if [[ $1 == contract ]]; then # two days of the three schedules, written down call by call
  q -d crypto_twin1 -c "select format('select t.hour(%L);',h) from generate_series('2026-12-17T14:00Z'::timestamptz,'2026-12-19T12:00Z',interval '1 hour') h" > "$tmp/hours"; q -d crypto_twin1 -f "$tmp/hours" >/dev/null; fi
echo 'setup ok'
