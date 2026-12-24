#!/usr/bin/env bash
# clock.sh <period>: after "period.sh create" the clock of the new database and of the register is the one of the test. No other change.
. "$(dirname "$0")/../../db/tests/common.sh"
q -d "crypto_$1" -f db/tests/clock.sql >/dev/null
q -d crypto_app <<'S' >/dev/null
create schema if not exists tclock; create table if not exists tclock.t(ts timestamptz not null); insert into tclock.t select clock_timestamp() where not exists(select from tclock.t);
create or replace function tclock.now() returns timestamptz language sql stable security definer set search_path='' as 'select ts from tclock.t'; grant usage on schema tclock to public; grant execute on function tclock.now() to public;
do $$begin execute replace(pg_get_functiondef('crypto_app.move'::regproc),'clock_timestamp()','tclock.now()');end$$;
S
