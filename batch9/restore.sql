-- Isolation rehearsal only. Keep protections and diagnostic records, stop schedules before recovery.
do $$begin if current_database() !~ '^b8_test' or inet_server_addr()<>'127.0.0.1'::inet then raise exception 'LOCAL_ONLY';end if;end$$;
alter function crypto_b2.dispatch(jsonb) rename to dispatch_hold;
alter function crypto_b2.dispatch_b7(jsonb) rename to dispatch;
do $$declare body0 text;begin
 body0:=pg_get_functiondef('crypto_b4.base_run(jsonb)'::regprocedure);
 execute replace(body0,'expected_symbols < (case when p#>>''{metrics,profile}''=''TECH3'' then 3 else 5 end) or exists','expected_symbols<5 or exists');
end$$;
create or replace view schedule_log with (security_invoker=true) as
 with grid as (select s.* from generate_series(0,30) i cross join lateral crypto_b7.slots((now() at time zone 'UTC')::date-i) s
 join crypto_b7.schedule_origin g on g.kind=s.kind and s.due>=g.since_at where s.due<=now())
 select g.kind,g.due,coalesce(c.status,m.status,case when now()>g.due+interval '10 minutes' then 'MISSED' else 'DUE' end) status,
 extract(epoch from coalesce(c.finished_at,m.finished_at)-coalesce(c.started_at,m.started_at)) seconds,
 (c.metrics->>'requests')::int requests,(c.metrics->>'retries')::int retries,m.errors
 from grid g left join crypto_b4.scan_cycles c on g.kind='scan' and c.t=crypto_b5.ms(g.due-interval '2 minutes')
 left join lateral (select * from crypto_b5.paper_monitor_runs r where g.kind='monitor' and not r.probe and r.run_id='b4' and r.started_at>=g.due and r.started_at<g.due+interval '1 hour' order by r.started_at limit 1) m on true;
