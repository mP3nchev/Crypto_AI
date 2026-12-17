-- First complete TECH3 slot, stored independently of the first successful execution.
do $$begin
 if exists(select from crypto_b5.paper_positions where run_id='b4') or exists(select from crypto_b7.schedule_origin) then raise exception 'NOT_CLEAN';end if;
 if exists(select from crypto_b4.scan_cycles where finished_at is null or t>=crypto_b5.ms(timestamptz '2026-12-17 16:00Z')) then raise exception 'CYCLE_CONFLICT';end if;
end$$;
insert into crypto_b7.schedule_origin(kind,since_at) values ('scan','2026-12-17 16:02Z'),('monitor','2026-12-17 16:05Z');
create view crypto_b7.tech3_slots with(security_invoker=true) as
with grid as (
 select s.kind,s.due from generate_series(0,30) d cross join lateral crypto_b7.slots(date '2026-12-17'+d) s
 where s.due>=timestamptz '2026-12-17 16:00Z' and s.due<timestamptz '2027-01-16 16:00Z'
)
select g.kind,g.due,coalesce(c.status,m.status,case when now()>g.due+interval '10 minutes' then 'MISSED' when g.due>now() then 'FUTURE' else 'DUE' end) status,
 c.scan_cycle_id,c.metrics,m.id job,m.errors,m.until_ms
 from grid g left join crypto_b4.scan_cycles c on g.kind='scan' and c.t=crypto_b5.ms(g.due-interval '2 minutes')
 left join crypto_b5.paper_monitor_runs m on g.kind='monitor' and m.scheduled_for=g.due and m.run_id='b4' and not m.probe;
revoke all on crypto_b7.tech3_slots from public,anon,authenticated;
do $$begin
 if (select count(*) from crypto_b7.tech3_slots where kind='scan')<>240 or (select count(*) from crypto_b7.tech3_slots where kind='monitor')<>720 then raise exception 'BAD_GRID';end if;
end$$;
