#!/usr/bin/env bash
# Inside the throwaway container: a server from zero. Only the register, the roles, and the old system (crypto_twin1), whose market the mock uses.
. "$(dirname "$0")/../../db/tests/common.sh"
db/period.sh init isolated >/dev/null
q -d postgres -c "alter role crypto_api password 'api-password-api-password-api-password'; alter role crypto_report password 'report-password-report-password-report-p'"
new_db crypto_twin1; q -d crypto_twin1 -v name=twin1 -v warmup_from=2026-12-17T14:00Z -v starts_at=2026-12-17T16:00Z -v scan_end=2027-01-16T16:00Z -v drain_end=2027-01-20T16:00Z -f db/period.sql >/dev/null
q -d crypto_twin1 -f db/tests/clock.sql -f db/tests/world.sql -f db/tests/rpc_new.sql; q -d postgres -c "alter database crypto_twin1 set timezone='UTC'"
echo 'setup ok'
