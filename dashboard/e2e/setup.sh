#!/usr/bin/env bash
# Inside the throwaway container: 46 synthetic hours in the live period, the first 20 of them in the archive old2, and old1 without a row.
. "$(dirname "$0")/../../db/tests/common.sh"
bash api/test/setup.sh load >/dev/null
hours() { q -d crypto_live1 -c "select format('select t.hour(%L);',h) from generate_series('$1'::timestamptz,'$2',interval '1 hour') h" > "$tmp/hours"; q -d crypto_live1 -f "$tmp/hours" >/dev/null; }
hours 2026-12-17T14:00Z 2026-12-18T09:00Z
q -d postgres -c 'drop database crypto_old2' -c 'create database crypto_old2 template crypto_live1 owner crypto_owner' -c 'revoke all on database crypto_old2 from public' -c 'grant connect on database crypto_old2 to crypto_report' -c "alter database crypto_old2 set timezone='UTC'"
q -d crypto_old2 -c "update ops.period set name='old2'" -c 'alter database crypto_old2 set default_transaction_read_only=on'
hours 2026-12-18T10:00Z 2026-12-19T12:00Z
echo 'setup ok'
