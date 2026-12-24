#!/usr/bin/env bash
# Inside the throwaway container, before the first hour of the live period: two archives with different histories, 20 and 8 hours.
. "$(dirname "$0")/../../db/tests/common.sh"
for x in old2:2026-12-18T09:00Z old3:2026-12-17T21:00Z; do d=${x%%:*}; q -d postgres -c "drop database crypto_$d" -c "create database crypto_$d template crypto_twin1 owner crypto_owner" -c "alter database crypto_$d set timezone='UTC'"
  q -d "crypto_$d" -c "select format('select t.hour(%L);',h) from generate_series('2026-12-17T14:00Z'::timestamptz,'${x#*:}',interval '1 hour') h" > "$tmp/hours"; q -d "crypto_$d" -f "$tmp/hours" >/dev/null
  q -d "crypto_$d" -c "update ops.period set name='$d'" -c 'revoke execute on all functions in schema api from crypto_api' -c "alter database crypto_$d set default_transaction_read_only=on"
  q -d postgres -c "revoke all on database crypto_$d from public" -c "revoke connect on database crypto_$d from crypto_api" -c "grant connect on database crypto_$d to crypto_report"; done
echo 'archives ok'
