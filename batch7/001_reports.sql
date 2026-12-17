begin;
create schema crypto_b7;
revoke all on schema crypto_b7 from public,anon,authenticated;
set local search_path=crypto_b7,pg_catalog;
create table slot_leases (cycle text primary key,owner_id text not null,started timestamptz not null,heartbeat timestamptz not null);
create table schedule_origin (kind text primary key check(kind in ('scan','monitor')),since_at timestamptz not null);
alter table slot_leases enable row level security;
alter table schedule_origin enable row level security;

create function slots(d date) returns table(kind text,due timestamptz) language sql immutable set search_path='' as $$
 select 'scan',(d::timestamp+make_interval(hours=>h,mins=>2)) at time zone 'UTC' from generate_series(8,22,2) h
 union all select 'monitor',(d::timestamp+make_interval(hours=>h,mins=>5)) at time zone 'UTC' from generate_series(0,23) h
$$;
create view schedule_log with (security_invoker=true) as
 with grid as (select s.* from generate_series(0,30) i cross join lateral slots((now() at time zone 'UTC')::date-i) s
 join schedule_origin g on g.kind=s.kind and s.due>=g.since_at where s.due<=now())
 select g.kind,g.due,coalesce(c.status,m.status,case when now()>g.due+interval '10 minutes' then 'MISSED' else 'DUE' end) status,
 extract(epoch from coalesce(c.finished_at,m.finished_at)-coalesce(c.started_at,m.started_at)) seconds,
 (c.metrics->>'requests')::int requests,(c.metrics->>'retries')::int retries,m.errors
 from grid g left join crypto_b4.scan_cycles c on g.kind='scan' and c.t=crypto_b5.ms(g.due-interval '2 minutes')
 left join lateral (select * from crypto_b5.paper_monitor_runs r where g.kind='monitor' and not r.probe and r.run_id='b4' and r.started_at>=g.due and r.started_at<g.due+interval '1 hour' order by r.started_at limit 1) m on true;
create view paper_health_v with (security_invoker=true) as
 select c.run_id,c.cursor_ms,c.paused,l.finished_at last_ok,l.until_ms last_processed,
 coalesce(l.until_ms<crypto_b5.ms(now()-interval '3 hours'),true) delayed,
 (select count(*) from schedule_log where status='MISSED') missed_31d,
 (select count(*) from crypto_b5.paper_positions p where p.run_id=c.run_id and p.data_status='DATA_GAP') gaps,
 (select count(*) from crypto_b5.paper_positions p where p.run_id=c.run_id and p.status='AMBIGUOUS') unresolved,
 (select count(*) from schedule_origin) configured_starts,
 (select max(expires) from crypto_b2.access_guard) credential_expires
 from crypto_b5.paper_config c left join lateral (select finished_at,until_ms from crypto_b5.paper_monitor_runs j
 where j.run_id=c.run_id and not probe and status in ('OK','EMPTY') and errors=0 and finished_at is not null order by until_ms desc limit 1) l on true;

create function claim(p jsonb) returns text language plpgsql set search_path='' as $$
declare cycle0 text:=p->>'scan_cycle_id'; slot0 bigint:=(p->>'T')::bigint; who text:=p->>'b7_owner';
 ts timestamptz:=clock_timestamp(); scheduled boolean:=coalesce((p->>'b7_schedule')::boolean,false);
begin
 if who is null or who='' then return 'MISSING_OWNER';end if;
 if exists(select from crypto_b4.scan_cycles where scan_cycle_id=cycle0 and finished_at is not null) then return 'ARCHIVED';end if;
 if scheduled then
 if not exists(select from crypto_b7.slots((ts at time zone 'UTC')::date) where kind='scan' and crypto_b5.ms(due)=slot0+120000 and ts>=due) then return 'OUTSIDE_SLOT';end if;
 insert into crypto_b7.schedule_origin values('scan',to_timestamp(slot0/1000)+interval '2 minutes') on conflict do nothing;
 end if;
 if ts>to_timestamp(slot0/1000)+interval '45 minutes' then return 'MISSED';end if;
 if (select delayed from crypto_b7.paper_health_v where run_id='b4') then return 'MONITOR_DELAYED';end if;
 insert into crypto_b7.slot_leases as l values(cycle0,who,ts,ts)
 on conflict(cycle) do update set owner_id=who,heartbeat=ts where l.owner_id=who or l.heartbeat<ts-interval '12 minutes';
 if not found then return 'SKIPPED_LOCKED';end if;
 return 'CLAIMED';
end $$;

create or replace function crypto_b2.dispatch(p jsonb) returns jsonb language plpgsql set search_path='' as $$
declare r jsonb; t bigint; j uuid; tasks jsonb;
begin
 if p->>'op'='paper_get_monitor_targets' and p->>'b7_schedule'='true' then
 insert into crypto_b7.schedule_origin values('monitor',date_trunc('hour',clock_timestamp(),'UTC')+interval '5 minutes') on conflict do nothing;
 end if;
 if p->>'op'='paper_evaluate_positions' and exists(select from crypto_b5.paper_monitor_runs z where z.id=(p->>'job')::uuid and not z.probe and z.finished_at is null and z.until_ms<crypto_b5.ms(clock_timestamp()-interval '3 hours')) then
 r:=jsonb_build_object('status','STALE_JOB','job',p->>'job');
 update crypto_b5.paper_monitor_runs set status='STALE_JOB',errors=errors+1,finished_at=clock_timestamp(),result=r where id=(p->>'job')::uuid and finished_at is null;
 return r;
 end if;
 if p->>'op'='paper_probe_b6' then
 t:=crypto_b5.ms(clock_timestamp())/60000*60000-600000;
 if p->>'recheck' is not null then
 select until_ms-60000 into strict t from crypto_b5.paper_monitor_runs where id=(p->>'recheck')::uuid and probe and targets->3->>'kind'='agg';
 end if;
 select jsonb_agg(jsonb_build_object('symbol','BTCUSDT','kind',k,'lo',t,'hi',t+60000) order by i) into tasks from unnest(array['trade','mark','funding']) with ordinality q(k,i);
 select tasks||jsonb_agg(jsonb_build_object('symbol','BTCUSDT','kind','agg','lo',t+i*10000,'hi',t+(i+1)*10000) order by i) into tasks from generate_series(0,5) i;
 insert into crypto_b5.paper_monitor_runs(run_id,until_ms,probe,targets) values('b4',t+60000,true,tasks) returning id into j;
 return jsonb_build_object('job',j,'targets',tasks,'until_ms',t+60000,'probe',true);
 end if;
 if p->>'op'='paper_get_monitor_targets' then return crypto_b5.paper_get_monitor_targets(coalesce((p->>'probe')::boolean,false));end if;
 if p->>'op'='paper_ingest_candles' then return crypto_b5.paper_ingest_candles(p);end if;
 if p->>'op'='paper_evaluate_positions' then return crypto_b5.paper_evaluate_positions((p->>'job')::uuid);end if;
 if p->>'scan_cycle_id' like 'b4:%' then
 if p->>'op' in ('stage','confirm') and p->>'scan_cycle_id'='b4:USDM:2h:'||(p->>'T') and clock_timestamp()>to_timestamp((p->>'T')::bigint/1000)+interval '45 minutes' and exists(select from crypto_b4.scan_cycles where scan_cycle_id=p->>'scan_cycle_id' and finished_at is null) then
 return crypto_b4.control(jsonb_build_object('op','fail','scan_cycle_id',p->>'scan_cycle_id','T',p->'T'));
 end if;
 if p->>'op'='start' then
 r:=to_jsonb(crypto_b7.claim(p));
 if r#>>'{}' not in ('ARCHIVED','CLAIMED') then return jsonb_build_object('status',r,'skip',true,'scan_cycle_id',p->>'scan_cycle_id');end if;
 elsif p->>'op' not in ('receipts','read') and exists(select from crypto_b7.slot_leases where cycle=p->>'scan_cycle_id') then
 update crypto_b7.slot_leases set heartbeat=clock_timestamp() where cycle=p->>'scan_cycle_id' and owner_id=p->>'b7_owner';
 if not found then raise exception 'LEASE_LOST';end if;
 end if;
 p:=p-'b7_schedule'-'b7_owner';
 r:=crypto_b4.control(p);
 if p->>'op'='confirm' then return r||jsonb_build_object('paper_positions',(select count(*) from crypto_b5.paper_positions where run_id='b4' and scan_cycle_id=p->>'scan_cycle_id'));end if;
 return r;
 end if;
 return crypto_b2.dispatch_v2(p);
end $$;

set local search_path=crypto_b7,pg_catalog;
create view observations with(security_invoker=true) as
 select s.symbol,c.t,100*(s.input_snapshot#>>'{row,atr_1h}')::numeric/nullif((s.input_snapshot#>>'{row,close_price}')::numeric,0) as atr_pct
 from crypto_b4.scan_results s join crypto_b4.scan_cycles c using(scan_cycle_id)
 where s.input_snapshot#>>'{row,data_status}'='VALID' and (c.t/3600000)%24 between 8 and 22;
create view paper_positions_v with (security_invoker=true) as
 select p.run_id,p.signal_id,p.scan_cycle_id,p.symbol,p.version,p.config_version,p.status,p.data_status,p.reason,
 p.source->>'timeframe' as timeframe,p.source->>'signal_direction' as direction,p.source->>'tier' as tier,
 p.source->>'market_condition' as regime,(p.source->>'total_score')::numeric score,
 case when q.s>=85 and q.s<=100 then '[85,100]' when q.s>=75 and q.s<85 then '[75,85)' when q.s>=65 and q.s<75 then '[65,75)' when q.s>=0 and q.s<65 then '[0,65)' else 'UNKNOWN' end as band,
 case when q.adx is null then 'UNKNOWN' when q.adx<15 then 'RANGE' else 'OTHER' end as structure,
 case when btc.n<>361 or btc.start_price<=0 or btc.end_price is null then 'UNKNOWN'
 when btc.end_price>1.10*btc.start_price then 'BULL' when btc.end_price<0.90*btc.start_price then 'BEAR' else 'INTERMEDIATE' end as cycle,
 case when a.n<>720 or q.atr is null then 'UNKNOWN' when q.atr<a.bounds[1] then 'LOW' when q.atr>a.bounds[2] then 'HIGH' else 'NORMAL' end volatility,
 p.available_at,p.entry_expires_at,p.model_entry_ms,p.entry_lo,p.entry_hi,p.closed_ms,p.e,p.sl,p.tp1,
 (p.source->>'tp2')::numeric tp2,(p.source->>'tp3')::numeric tp3,
 array[p.source->>'tp1_allocation',p.source->>'tp2_allocation',p.source->>'tp3_allocation'] allocations,
 p.x,p.qty,p.remaining,p.gross,coalesce(p.entry_fee,0)+p.exit_fees fees,p.funding_usd,p.other_costs,p.pnl,p.net_r,p.book_review,
 (p.status='CLOSED' and p.data_status='OK' and p.pnl is not null and p.closed_ms is not null) as clear,
 (p.status in ('OPEN','CLOSED','EXPIRED') and p.data_status='OK' and p.entry_expires_at<=to_timestamp(cfg.cursor_ms/1000.0)
 and (p.model_entry_ms is not null or p.status='EXPIRED')) as eligible,
 p.source->>'estimated_net_rr' as estimated_net_rr
 from crypto_b5.paper_positions p join crypto_b5.paper_config cfg using(run_id)
 cross join lateral (select (p.source->>'total_score')::numeric s,(p.source#>>'{score_snapshot,adx_2h}')::numeric adx,
 100*(p.source#>>'{score_snapshot,atr_1h}')::numeric/nullif(p.e,0) atr) q
 cross join lateral (select count(*) n,
 max((z.ohlcv->>4)::numeric) filter(where z.open_time=p.boundary_ms-2592000000-7200000) start_price,
 max((z.ohlcv->>4)::numeric) filter(where z.open_time=p.boundary_ms-7200000) end_price
 from crypto_b4.raw_candles_data z where z.symbol='BTCUSDT' and z."interval"='2h'
 and z.open_time between p.boundary_ms-2592000000-7200000 and p.boundary_ms-7200000 and z.open_time%7200000=0) btc
 cross join lateral (select count(atr_pct) n,percentile_cont(array[0.2,0.8]) within group(order by atr_pct) bounds
 from observations o where o.symbol=p.symbol and o.t>=p.boundary_ms-7776000000 and o.t<p.boundary_ms) a
 where p.available_at is not null;

create view cash_events with(security_invoker=true) as
 select e.signal_id,e.event_key,e.at_ms,e.detail,
 coalesce((e.detail->>'gross')::numeric,0) gross,coalesce((e.detail->>'fee')::numeric,0) fees,
 case when e.event_key like 'FUNDING:%' then (e.detail->>'cash')::numeric else 0 end funding,
 case when e.event_key='OPENED' then -(e.detail->>'fee')::numeric
 when e.event_key in ('TP1','TP2','TP3','STOP','TIMEOUT') or e.event_key like 'FUNDING:%' then (e.detail->>'cash')::numeric else 0 end net
 from crypto_b5.paper_position_events e;

create function report(rid text,ver text,sym text,dir text,day1 date,day2 date,tz text,dim text,page int,detail_id text)
returns jsonb language plpgsql stable set search_path=crypto_b7,pg_catalog as $$
declare lo bigint;hi bigint;ans jsonb;
begin
 if rid is null or not exists(select from crypto_b5.paper_config where run_id=rid) then raise exception 'INVALID_RUN';end if;
 if tz not in ('UTC','Europe/Sofia') or tz is null or day1>day2 or page<0 or page>100000 or page is null
 or dim not in ('symbol','version','direction','tier','timeframe','band','regime','cycle','structure','volatility') or dim is null then raise exception 'BAD_FILTER';end if;
 lo:=coalesce(crypto_b5.ms(day1::timestamp at time zone tz),0);
 hi:=coalesce(crypto_b5.ms((day2+1)::timestamp at time zone tz),9223372036854775807);
 with filtered as materialized (
 select p.*,coalesce(to_jsonb(p)->>dim,'UNKNOWN') bucket,crypto_b5.ms(p.available_at)>=lo and crypto_b5.ms(p.available_at)<hi issued,
 (p.clear and p.closed_ms>=lo and p.closed_ms<hi) settled
 from paper_positions_v p where p.run_id=rid and (ver is null or p.version=ver)
 and (sym is null or p.symbol=sym) and (dir is null or p.direction=dir)
 ), stats as (
 select case when grouping(bucket)=1 then null else bucket end label,
 count(*) filter(where issued) signals,count(*) filter(where issued and eligible) qualified,
 count(*) filter(where issued and eligible is not true) excluded,
 count(*) filter(where issued and eligible and model_entry_ms is not null) activated,
 100.0*count(*) filter(where issued and eligible and model_entry_ms is not null)/nullif(count(*) filter(where issued and eligible),0) activation,
 count(*) filter(where issued and status in ('REJECTED','SKIPPED')) refusals,
 count(*) filter(where issued and data_status='DATA_GAP') gaps,
 count(*) filter(where settled) trades,
 count(*) filter(where settled and pnl>0.01) wins,count(*) filter(where settled and pnl< -0.01) losses,
 count(*) filter(where settled and abs(pnl)<=0.01) neutral,
 100.0*count(*) filter(where settled and pnl>0.01)/nullif(count(*) filter(where settled),0) win_rate,
 coalesce(sum(pnl) filter(where settled and pnl>0),0)/nullif(-sum(pnl) filter(where settled and pnl<0),0) pf,
 avg(pnl) filter(where settled) expectancy,avg(net_r) filter(where settled) expectancy_r,
 sum(net_r) filter(where settled) total_r,sum(pnl) filter(where settled) net,
 sum(gross) filter(where settled) gross,sum(fees) filter(where settled) fees,sum(funding_usd) filter(where settled) funding
 from filtered group by grouping sets((),(bucket))
 ), cash as (
 select (to_timestamp(e.at_ms/1000.0) at time zone tz)::date as day,sum(e.net) net,sum(e.fees) fees,sum(e.gross) gross,sum(e.funding) funding
 from cash_events e join filtered f using(signal_id) where e.at_ms>=lo and e.at_ms<hi
 and (e.event_key in ('OPENED','TP1','TP2','TP3','STOP','TIMEOUT') or e.event_key like 'FUNDING:%') group by 1
 ), closes as (
 select (to_timestamp(closed_ms/1000.0) at time zone tz)::date as day,sum(pnl) closed_net,count(*) trades from filtered where settled group by 1
 ), daily as (select day,net,fees,gross,funding,closed_net,trades from cash full join closes using(day)),
 durations as (
 select 'ENTRY' kind,(model_entry_ms-crypto_b5.ms(available_at))/1000.0 seconds,
 case when model_entry_ms<entry_hi then 'TRADE' else '1m' end resolution from filtered where issued and model_entry_ms is not null
 union all select e.event_key,greatest(0,e.at_ms-f.model_entry_ms)/1000.0,
 case when f.model_entry_ms=f.entry_hi or e.at_ms%60000 in (0,59999) then '1m' else 'TRADE' end
 from filtered f join cash_events e using(signal_id) where f.issued and f.model_entry_ms is not null and e.event_key in ('TP1','TP2','TP3','STOP')
 ), times as (
 select kind,resolution,count(*) n,avg(seconds) mean,percentile_cont(.5) within group(order by seconds) median from durations group by kind,resolution
 ), curve as (
 select e.as_of,e.balance,e.equity,100*(1-e.equity/greatest(c.initial_capital,max(e.equity) over(order by e.as_of))) dd
 from crypto_b5.paper_equity e join crypto_b5.paper_config c using(run_id) where e.run_id=rid
 ), visible as (select * from filtered where issued or settled)
 select jsonb_build_object(
 'run',rid,'stats',(select to_jsonb(s) from stats s where label is null),
 'groups',coalesce((select jsonb_agg(s order by label) from stats s where label is not null and (signals>0 or trades>0)),'[]'),
 'states',(select jsonb_object_agg(k,n) from (select k,count(f.status) n from unnest(array['QUEUED','PENDING','OPEN','CLOSED','EXPIRED','SKIPPED','REJECTED','AMBIGUOUS']) k left join filtered f on f.status=k and f.issued group by k) z),
 'daily',coalesce((select jsonb_agg(d order by day) from daily d),'[]'),
 'times',coalesce((select jsonb_agg(u order by kind,resolution) from times u),'[]'),
 'portfolio',(select to_jsonb(z) from crypto_b5.paper_portfolio_summary z where z.run_id=rid),
 'curve',coalesce((select jsonb_agg(c order by as_of) from curve c where as_of>=lo and as_of<hi),'[]'),
 'health',(select to_jsonb(z) from paper_health_v z where z.run_id=rid),
 'jobs',coalesce((select jsonb_agg(j) from (select * from schedule_log order by due desc limit 32) j where rid='b4'),'[]'),
 'runs',(select jsonb_agg(run_id order by run_id) from crypto_b5.paper_config),
 'versions',coalesce((select jsonb_agg(distinct version) from crypto_b5.paper_positions where run_id=rid and version is not null),'[]'),
 'symbols',coalesce((select jsonb_agg(distinct symbol) from crypto_b5.paper_positions where run_id=rid),'[]'),
 'count',(select count(*) from visible),
 'positions',coalesce((select jsonb_agg(z order by available_at desc,signal_id) from (select * from visible order by available_at desc,signal_id limit 50 offset page*50) z),'[]'),
 'detail',(select to_jsonb(z)||jsonb_build_object('events',coalesce((select jsonb_agg(e order by at_ms,event_key) from cash_events e where e.signal_id=detail_id),'[]')) from visible z where z.signal_id=detail_id)
 ) into ans;
 return ans;
end $$;
set local search_path=crypto_b7,pg_catalog;
create table reader(singleton boolean primary key default true check(singleton),user_id uuid not null unique references auth.users(id) on delete cascade);
alter table reader enable row level security;
create policy own_reader on reader for select to authenticated using (user_id=(select auth.uid()));
create function public.crypto_b7_report(p_run text default 'b4',p_version text default null,p_symbol text default null,p_direction text default null,p_from date default null,p_to date default null,p_tz text default 'Europe/Sofia',p_group text default 'symbol',p_page integer default 0,p_detail text default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null or not exists(select from crypto_b7.reader r join auth.users u on u.id=r.user_id where r.user_id=auth.uid() and u.email_confirmed_at is not null) then
 raise exception 'REPORT_DENIED' using errcode='42501';end if;
 return crypto_b7.report(p_run,p_version,p_symbol,p_direction,p_from,p_to,p_tz,p_group,p_page,p_detail);
end $$;
revoke all on crypto_b7.reader,crypto_b7.schedule_origin,crypto_b7.slot_leases,crypto_b7.observations,crypto_b7.paper_positions_v,crypto_b7.schedule_log,crypto_b7.paper_health_v,crypto_b7.cash_events from public,anon,authenticated;
revoke execute on function crypto_b7.claim(jsonb),crypto_b7.slots(date),crypto_b7.report(text,text,text,text,date,date,text,text,int,text) from public,anon,authenticated;
revoke execute on function public.crypto_b7_report(text,text,text,text,date,date,text,text,int,text) from public,anon;
grant execute on function public.crypto_b7_report(text,text,text,text,date,date,text,text,int,text) to authenticated;
notify pgrst,'reload schema';
commit;
