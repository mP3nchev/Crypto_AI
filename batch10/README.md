# SKIPPED paper simulations

Apply shadow.sql once after Batch 9 and then schedule.sql on Supabase with pg_net and pg_cron. test.sql is for isolated fixtures only. Each b4 SKIPPED origin has its own independent paper run. Do not combine P&L with b4. The engine is a snapshot of the installed B5 functions. Review it whenever the primary model changes.

Private start_hour at HH:10 UTC fetches public market data. finish_hour at HH:11 and HH:13 ingests and evaluates. Jobs are gated until 2027-01-20 16:00 UTC. Check crypto_skip.paper_monitor_runs and cron.job_run_details for gaps and failures. To stop, unschedule crypto-skip-start and crypto-skip-finish. The authenticated reader report is public.crypto_skip_report(), displayed on /skipped.
