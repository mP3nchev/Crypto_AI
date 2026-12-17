-- Apply once after B7. No orders, no portfolio reset.
do $$declare v text;begin
 foreach v in array array['latest_candles','latest_symbols','latest_scan_results','v_last_20_candles'] loop
 if to_regclass('public.'||v) is not null then
 execute format('alter view public.%I set (security_invoker=true)',v);
 execute format('revoke all on public.%I from public,anon,authenticated',v);
 end if;
 end loop;
 if (select count(*) from crypto_b2.access_guard where expires>now())<>1 then raise exception 'VERIFY_GUARD';end if;
 update crypto_b2.access_guard set expires=greatest(expires,now()+interval '45 days') where expires>now();
end$$;

alter table crypto_b5.paper_monitor_runs add column scheduled_for timestamptz;
create unique index monitor_hour on crypto_b5.paper_monitor_runs(run_id,scheduled_for) where scheduled_for is not null;
create table crypto_b7.calls(cycle text,owner_id text,step text,batch_no int,binance int not null check(binance>=0),taapi int not null check(taapi>=0),retries int not null check(retries>=0),primary key(cycle,owner_id,step,batch_no));
create table crypto_b7.evidence(job uuid,seq int,rows0 jsonb,issue text,primary key(job,seq));
alter table crypto_b7.calls enable row level security;
alter table crypto_b7.evidence enable row level security;
revoke all on crypto_b7.calls,crypto_b7.evidence from public,anon,authenticated;

alter function crypto_b2.dispatch(jsonb) rename to dispatch_b7;
create function crypto_b2.dispatch(p jsonb) returns jsonb language plpgsql set search_path='' as $$
declare op text:=p->>'op'; key0 text:=p->>'scan_cycle_id'; who text:=p->>'b7_owner';
 slot timestamptz; prev uuid; r jsonb; page jsonb; n int; a int; b int; retry int:=0; m jsonb;
begin
 if op='paper_get_monitor_targets' and p->>'b7_schedule'='true' then
 slot:=date_trunc('hour',clock_timestamp()-interval '5 minutes','UTC')+interval '5 minutes';
 if abs(extract(epoch from slot)-(p->>'slot_ms')::bigint/1000)>1 or p->>'slot_ms' is null or clock_timestamp()>=slot+interval '15 minutes' then raise exception 'OUTSIDE_MONITOR_SLOT';end if;
 perform pg_advisory_xact_lock(9152,1);
 select id into prev from crypto_b5.paper_monitor_runs where run_id='b4' and scheduled_for=slot;
 if found then return jsonb_build_object('skip',true,'job',prev,'status','DUPLICATE_SLOT');end if;
 r:=crypto_b2.dispatch_b7(p||'{"probe":false}'::jsonb);
 update crypto_b5.paper_monitor_runs set scheduled_for=slot where id=(r->>'job')::uuid;
 return r;
 end if;
 if op='paper_ingest_candles' then
 r:=crypto_b2.dispatch_b7(p);
 select targets->((p->>'seq')::int) into page from crypto_b5.paper_monitor_runs where id=(p->>'job')::uuid;
 if page->>'kind'='agg' then
 insert into crypto_b7.evidence values((p->>'job')::uuid,(p->>'seq')::int,p->'rows',r->>'problem') on conflict do nothing;
 end if;
 return r;
 end if;
 if op in ('paper_get_monitor_targets','paper_evaluate_positions','paper_probe_b6') then return crypto_b2.dispatch_b7(p);end if;
 if key0 is null or key0 not like 'b4:USDM:2h:%' then raise exception 'B4_ONLY';end if;
 if op in ('read','receipts') then return crypto_b2.dispatch_b7(p);end if;
 if coalesce(who,'')='' or p->>'b7_schedule' is distinct from 'true' then raise exception 'SCHEDULE_ONLY';end if;
 if op='start' and exists(select from crypto_b7.paper_health_v where run_id='b4' and (paused is not null or unresolved>0 or gaps>0)) then
 return '{"skip":true,"status":"MONITOR_BLOCKED"}'::jsonb;end if;
 if op<>'start' and not exists(select from crypto_b7.slot_leases where cycle=key0 and owner_id=who) then raise exception 'LEASE_REQUIRED';end if;
 if op='select' and (jsonb_array_length(p->'selection') is distinct from 3 or
 (select array_agg(v->>'symbol' order by v->>'symbol') from jsonb_array_elements(p->'selection') v) is distinct from array['BTCUSDT','ETHUSDT','SOLUSDT']) then raise exception 'TECH_UNIVERSE';end if;
 if op in ('start','select','batch','stage','confirm') then
 n:=coalesce((p->>'batch_no')::int,0);
 a:=0;b:=case op when 'start' then 1 when 'select' then 2 else 0 end;
 if op='batch' then
 b:=5*jsonb_array_length(p->'items');a:=(p->>'requests')::int-b;retry:=(p->>'retries')::int;
 elsif op in ('stage','confirm') and p ? 'market_calls' then
 b:=(p->>'market_calls')::int;
 end if;
 insert into crypto_b7.calls values(key0,who,case when op='stage' then 'confirm' else op end,n,b,a,retry) on conflict do nothing;
 if op in ('stage','confirm') then
 select jsonb_build_object('profile','TECH3','requests',sum(binance+taapi),'binance',sum(binance),'taapi',sum(taapi),'retries',sum(retries),'batches',count(*) filter(where step='batch')) into m from crypto_b7.calls where cycle=key0;
 p:=jsonb_set(p,'{metrics}',coalesce(p->'metrics','{}')||m);
 end if;
 end if;
 return crypto_b2.dispatch_b7(p);
end $$;
revoke all on function crypto_b2.dispatch(jsonb),crypto_b2.dispatch_b7(jsonb) from public,anon,authenticated;
create or replace view schedule_log with (security_invoker=true) as
 with grid as (select s.* from generate_series(0,30) i cross join lateral crypto_b7.slots((now() at time zone 'UTC')::date-i) s
 join crypto_b7.schedule_origin g on g.kind=s.kind and s.due>=g.since_at where s.due<=now())
 select g.kind,g.due,coalesce(c.status,m.status,case when now()>g.due+interval '10 minutes' then 'MISSED' else 'DUE' end) status,
 extract(epoch from coalesce(c.finished_at,m.finished_at)-coalesce(c.started_at,m.started_at)) seconds,
 (c.metrics->>'requests')::int requests,(c.metrics->>'retries')::int retries,m.errors
 from grid g left join crypto_b4.scan_cycles c on g.kind='scan' and c.t=crypto_b5.ms(g.due-interval '2 minutes')
 left join lateral (select * from crypto_b5.paper_monitor_runs r where g.kind='monitor' and not r.probe and r.run_id='b4' and r.scheduled_for=g.due order by r.started_at limit 1) m on true;

-- TECH3 is an explicitly scoped observation cohort, never an OOS input.
do $$declare body0 text;begin
 body0:=pg_get_functiondef('crypto_b4.base_run(jsonb)'::regprocedure);
 if position('expected_symbols<5 or exists' in body0)=0 then raise exception 'BASE_DRIFT';end if;
 execute replace(body0,'expected_symbols<5 or exists',
 'expected_symbols < (case when p#>>''{metrics,profile}''=''TECH3'' then 3 else 5 end) or exists');
end$$;
