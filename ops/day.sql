-- :synthetic is false only on the operational server.
-- What happened between :from and :to in one period, slot by slot, as one JSON. Reads only. Used by ops/watch.mjs day.
\set ON_ERROR_STOP on
begin isolation level repeatable read read only;
set local timezone='UTC';
select jsonb_build_object(
 'synthetic',:'synthetic'::boolean,'period',(select name from ops.period),'from',:'from'::timestamptz,'to',:'to'::timestamptz,'now',(api.period()->>'now')::timestamptz,
 'plan',(select jsonb_build_object('scan',count(*) filter(where kind='scan'),'monitor',count(*) filter(where kind='monitor')) from ops.slots where due>=:'from' and due<:'to'),
 'scan',coalesce((select jsonb_agg(jsonb_build_object('due',s.due,'rows',(select coalesce(jsonb_agg(jsonb_build_object('status',c.status,'start',c.started_at,'end',c.finished_at,'error',c.metrics->>'error','execution',l.owner_id,
   'taapi',(select sum(taapi) from crypto_b7.calls x where x.cycle=l.cycle),'retries',(select sum(retries) from crypto_b7.calls x where x.cycle=l.cycle))),'[]')
   from crypto_b4.scan_cycles c left join crypto_b7.slot_leases l on l.cycle=c.scan_cycle_id where c.t=crypto_b5.ms(s.due-interval '2 minutes'))) order by s.due) from ops.slots s where s.kind='scan' and s.due>=:'from' and s.due<:'to'),'[]'),
 'other_scans',(select count(*) from crypto_b4.scan_cycles c where c.t>=crypto_b5.ms(:'from'::timestamptz) and c.t<crypto_b5.ms(:'to'::timestamptz) and not exists(select from ops.slots s where s.kind='scan' and c.t=crypto_b5.ms(s.due-interval '2 minutes'))),
 -- The Monitor also works in the drain, so its slots are every hour of the window, not only those of the plan.
 'monitor',(select coalesce(jsonb_agg(jsonb_build_object('due',h,'rows',(select coalesce(jsonb_agg(jsonb_build_object('status',r.status,'errors',r.errors,'start',r.started_at,'end',r.finished_at) order by r.started_at),'[]') from crypto_b5.paper_monitor_runs r where not r.probe and r.scheduled_for=h)) order by h),'[]') from generate_series(date_trunc('hour',:'from'::timestamptz)+interval '5 minutes',:'to'::timestamptz-interval '1 second',interval '1 hour') h where h>=:'from'),
 'skipped',(select coalesce(jsonb_agg(jsonb_build_object('due',h,'rows',(select coalesce(jsonb_agg(jsonb_build_object('status',r.status,'errors',r.errors,'start',r.started_at,'end',r.finished_at) order by r.started_at),'[]') from crypto_skip.paper_monitor_runs r where r.scheduled_for=h)) order by h),'[]') from generate_series(date_trunc('hour',:'from'::timestamptz)+interval '10 minutes',:'to'::timestamptz-interval '1 second',interval '1 hour') h where h>=:'from'),
 'gaps',(select count(*) from crypto_b5.paper_positions where data_status='DATA_GAP')+(select count(*) from crypto_skip.paper_positions where data_status='DATA_GAP'),
 'paused',(select count(*) from crypto_b5.paper_config where paused is not null)+(select count(*) from crypto_skip.paper_config where paused is not null),
 'delayed',(select delayed from crypto_b7.paper_health_v where run_id='b4'),
 -- Three independent ways to the same money: the account, the sum of the positions, and what the Dashboard shows. As text: a JSON number is rounded when it is read.
 'ledger',(select jsonb_build_object('account',c.balance::text,'positions',(c.initial_capital+coalesce((select sum(coalesce(gross,0)-coalesce(entry_fee,0)-exit_fees+funding_usd-other_costs) from crypto_b5.paper_positions p where p.run_id=c.run_id),0))::text,'report',api.report()->'portfolio'->>'balance') from crypto_b5.paper_config c where run_id='b4'),
 'counts',jsonb_build_object('open',(select count(*) from crypto_b5.paper_positions where status in ('QUEUED','PENDING','OPEN','AMBIGUOUS')),'positions',(select count(*) from crypto_b5.paper_positions)));
rollback;
