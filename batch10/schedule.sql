create extension if not exists pg_cron;
select cron.schedule('crypto-skip-start','10 * * * *',$job$select crypto_skip.start_hour() where now() < timestamptz '2027-01-20 16:00Z'$job$);
select cron.schedule('crypto-skip-finish','11,13 * * * *',$job$select crypto_skip.finish_hour() where now() < timestamptz '2027-01-20 16:00Z'$job$);
