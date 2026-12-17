#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"/..
[[ "$PGDATABASE" =~ ^b8_test[0-9_]*$ && "$PGHOST" == 127.0.0.1 ]]
sha256sum -c batch8/SHA256SUMS
for f in batch2/tests.js batch3/verify.js batch4/tests.js batch6/scenarios.js batch7/workflow.test.cjs batch8/restore.cjs;do node "$f"; done
psql -Xq -f batch8/setup.sql
psql -Xq -f batch8/regression.sql
node batch8/test.cjs
psql -Xq -v ON_ERROR_STOP=1 -c "do \$\$begin if exists(select from crypto_b5.paper_positions) or exists(select from crypto_b5.paper_candles) then raise exception 'LEAK';end if;end\$\$;"
