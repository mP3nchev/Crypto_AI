-- The state of both portfolios for the final export, and in the second line what is left. Reads only. :drain is the end of the drain.
begin isolation level repeatable read read only;
select jsonb_build_object(
 'main',(select jsonb_object_agg(s,(select count(*) from crypto_b5.paper_positions where status=s)) from unnest(array['QUEUED','PENDING','OPEN','AMBIGUOUS']) s),
 'skipped',(select jsonb_object_agg(s,(select count(*) from crypto_skip.paper_positions where status=s)) from unnest(array['QUEUED','PENDING','OPEN','AMBIGUOUS']) s),
 'skip_waiting',(select count(*) from crypto_b5.paper_positions a where a.status='SKIPPED' and a.available_at is not null and not exists(select from crypto_skip.paper_positions b where b.signal_id=a.signal_id)),
 'gaps',(select count(*) from crypto_b5.paper_positions where data_status='DATA_GAP')+(select count(*) from crypto_skip.paper_positions where data_status='DATA_GAP'),
 'paused',(select count(*) from crypto_b5.paper_config where paused is not null)+(select count(*) from crypto_skip.paper_config where paused is not null),
 'unfinished',(select count(*) from crypto_b5.paper_monitor_runs where finished_at is null and not probe)+(select count(*) from crypto_skip.paper_monitor_runs where finished_at is null)+(select count(*) from crypto_b4.scan_cycles where finished_at is null),
 'main_drained',exists(select from crypto_b5.paper_monitor_runs where not probe and status in ('OK','EMPTY') and errors=0 and until_ms>=crypto_b5.ms(:'drain'::timestamptz)),
 'skipped_drained',exists(select from crypto_skip.paper_monitor_runs where status in ('OK','EMPTY') and errors=0 and until_ms>=crypto_b5.ms(:'drain'::timestamptz))) as f \gset
select :'f';
select case when not ((f->>'main_drained')::boolean and (f->>'skipped_drained')::boolean) then 'NOT_DRAINED' else coalesce((select string_agg(k||'='||n,' ' order by o,k) from (
 select 1 o,p||'.'||key k,value::int n from unnest(array['main','skipped']) p, jsonb_each_text(f->p) union all select 2,k,(f->>k)::int from unnest(array['skip_waiting','gaps','paused','unfinished']) k) x where n>0),'') end from (select :'f'::jsonb f) z;
commit;
