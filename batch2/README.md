# Batch 2 · TASK-11–18

Manual USD-M simulation. No exchange orders, schedule, Telegram delivery or production writes.

## Run modes

- PREVIEW uses real public market inputs and the existing TAAPI credential. Database responses are simulated in memory. Preview symbol IDs and input hashes must never enter the persistent register.
- B1 routes to the previous manual single-symbol control.
- B2 requires a separately verified private credential and a server-side access grant. Keep disabled until the integration check passes. The migration deliberately grants no anonymous access. The draft must remain unpublished.

## Review and reproduction

The baseline is the B1 control branch. control.js contains portable node parameters, connections (source, output, target, input) and changes to existing edges. Bind the project URL and credentials in n8n. scoring.patch applies to existing row3/row4 sources. Use git apply --check batch2/scoring.patch before applying. No credentials or raw exchange responses belong in this repository.

Run node batch2/tests.js. For SQL tests install registry.sql once in an empty test project with the standard Supabase roles. Run tests.sql with ON_ERROR_STOP. The test rolls back. Each comparison run requires an isolated namespace. Do not mix test and production results.

| Task | Control |
|---|---|
| 11 | Join futures metadata and turnover. A tie is resolved by symbol. Zero selection is an error. |
| 12 | Join replies by cycle, T, symbol, interval and limit. Keep the 20-bar and long 2h requests separate. |
| 13 | Validate closed bars, medians, overlap and required fields before scoring. |
| 14 | Compare cached values before accepting. A 40-hour window must have 20 distinct 2h closes. |
| 15 | Read historical rows by cycle, preserving the 43-column projection and the exact series. |
| 16 | Store candidate outcomes including pre-score failures. |
| 17 | Verify input and tier before reusing a result. Compare once-only decisions. |
| 18 | Return one acknowledgement per batch. Finalize once even on empty input. |

Five preview candidates yielded three batches and five terminal decisions. All-invalid and simulated rate-limit scenarios were tested separately. The SQL replay of two identical runs kept five decisions, five tiers and 170 cached short-window rows. Direct n8n to registry authorization remains unverified.

## Rollback

Restore the n8n version preceding Batch 2. Keep the isolated tables for inspection, with RPC access revoked. No changes to the earlier public results RPC are necessary. Never enable the write path using an unrestricted anonymous grant.
