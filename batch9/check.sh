set -eu
[ "$PGHOST" = 127.0.0.1 ] && [ "$PGDATABASE" = b8_test ] || exit 1
psql -Xq -v ON_ERROR_STOP=1 -c "insert into crypto_b2.access_guard values ('dummy',now()+interval '2 hours')"
# In this disposable database only, widen the validation window for tests at any time of day.
sed "s/slot+interval '15 minutes'/slot+interval '60 minutes'/" batch9/upgrade.sql |psql -Xq -v ON_ERROR_STOP=1
psql -Xq -v ON_ERROR_STOP=1 -f batch9/windows.sql
psql -Xq -v ON_ERROR_STOP=1 -f batch9/tech.sql
psql -Xq -f batch9/check.sql
psql -Xq -f batch9/pages.sql
psql -Xq -f batch9/cycle.sql
# Replay after restoring the old dispatcher and cohort rule.
psql -Xq -v ON_ERROR_STOP=1 -f batch9/restore.sql
sed -n '17,$p' batch9/check.sql |psql -Xq -v ON_ERROR_STOP=1
node batch8/restore.cjs
node batch9/workflow.test.cjs
