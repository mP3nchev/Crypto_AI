begin;
set local search_path=crypto_b5,pg_catalog;
set local plpgsql.check_asserts=on;
create function pg_temp.signal5(i int,delay interval,price numeric default 100,st text default 'LONG',sym text default 'BTCUSDT') returns text language plpgsql as $$
declare t0 bigint:=1728000000000+7200000*i; k text:='b4:USDM:2h:'||t0; ts timestamptz:=to_timestamp(t0/1000); d int:=case st when 'SHORT' then -1 else 1 end;
begin
 insert into crypto_b4.scan_cycles(scan_cycle_id,t,selection,metrics,run_id) values(k,t0,jsonb_build_array(jsonb_build_object('symbol',sym,'stepSize','0.001','minQty','0.001','minNotional','5')),'{"confirmed":1}','b4');
 insert into crypto_b4.telegram_signals(scan_cycle_id,symbol,decision_at,payload) values(k,sym,ts,jsonb_build_object('symbol',sym,'scan_cycle_id',k,'cycle_timestamp',ts,'final_rank',1,'tier',1,'entry_price',price,'signal_direction',st,'stop_loss',100-d,'tp1',100+d*1.5,'tp2',100+d*2,'tp3',100+d*2.5)||'{"run_id":"b4","exchange":"binancefutures","market":"USDM","timeframe":"2h","strategy_version":"FIX","config_version":"B3.1","tp1_allocation":40,"tp2_allocation":40,"tp3_allocation":20}'::jsonb);
 assert (select qty is null and pnl is null and available_at is null and status in ('QUEUED','SKIPPED','REJECTED') from paper_positions where scan_cycle_id=k);
 update crypto_b4.scan_cycles set available_at=ts+delay,status='OK' where scan_cycle_id=k;
 return k||':'||sym;
end $$;
create function pg_temp.series5(s text,base bigint,n int,lo numeric,hi numeric) returns void language sql as $$
 insert into paper_candles(symbol,kind,open_time,o,h,l,c,v,quote_volume,source)
 select s,kind,base+60000*i,lo,hi,lo,hi,1,1,'fixture' from generate_series(0,n-1)i cross join (values('mark'),('trade')) f(kind)
$$;
do $$
declare id0 text; id1 text;t bigint;r jsonb;w jsonb;y jsonb;rows1 jsonb; q numeric;j int; b bigint;
begin
 insert into funding_windows select 'MONITOR',s,1728000000000,1728100000000 from unnest(array['BTCUSDT','SOLUSDT'])s;
 id0:=pg_temp.signal5(1,'45 minutes');assert (select status='QUEUED' from paper_positions where signal_id=id0);
 id1:=pg_temp.signal5(2,'45 minutes 1 millisecond');assert (select reason='STALE_SIGNAL' from paper_positions where signal_id=id1);
 id1:=pg_temp.signal5(3,'1 minute',-1);assert (select status='REJECTED' from paper_positions where signal_id=id1);
 update paper_config set enabled=false where run_id='b4';id1:=pg_temp.signal5(4,'1 minute');assert (select status='SKIPPED' from paper_positions where signal_id=id1);
 update paper_config set enabled=true where run_id='b4';
 select first_ms into t from paper_positions where signal_id=id0;
 perform pg_temp.series5('BTCUSDT',t,120,101,103);
 r:=advance_portfolio('b4',t+7200000);assert (select status='EXPIRED' and pnl is null from paper_positions where signal_id=id0),r::text;
 id0:=pg_temp.signal5(5,'3 minutes 20 seconds');select first_ms into t from paper_positions where signal_id=id0;
 assert t=1728000000000+7200000*5+240000;
 perform pg_temp.series5('BTCUSDT',t-60000,1,99,102);
 perform pg_temp.series5('BTCUSDT',t,50,101,103);
 perform pg_temp.series5('BTCUSDT',t+51*60000,68,98,99);
 r:=advance_portfolio('b4',t+119*60000);
 assert r->>'status'='DATA_GAP' and (r->>'cursor')::bigint=t+50*60000,r::text;
 perform pg_temp.series5('BTCUSDT',t+50*60000,1,98,99);
 r:=advance_portfolio('b4',t+119*60000);assert (select status='PENDING' and qty is null and data_status='OK' from paper_positions where signal_id=id0),r::text;
 perform pg_temp.series5('BTCUSDT',t+119*60000,1,100,100);
 r:=advance_portfolio('b4',t+120*60000);assert r->>'status'='AMBIGUOUS',r::text;
 -- New independent fixture in this rollback only.
 delete from unresolved where run_id='b4';update paper_positions set status='SKIPPED' where signal_id=id0;
 id0:=pg_temp.signal5(7,'3 minutes');select first_ms into t from paper_positions where signal_id=id0;
 perform pg_temp.series5('BTCUSDT',t,2,99.9,100.1);
 r:=advance_portfolio('b4',t+120000);assert r->>'status'='OK',r::text;
 assert (select status='OPEN' and x=100.05 and risk<=2.50 and risk>2.49 and qty=remaining and entry_hi=t+60000 from paper_positions where signal_id=id0);
 assert (select (detail->>'budget')::numeric=2.50 from paper_position_events where signal_id=id0 and event_key='OPENED');
 r:=advance_portfolio('b4',t+120000);
 assert (select count(*)=1 from paper_position_events where signal_id=id0 and event_key='OPENED');
 insert into paper_position_events values(id0,'FUNDING:1',1,'{}'),(id0,'FUNDING:2',2,'{}'),(id0,'TP1',3,'{}');
 begin insert into paper_position_events values(id0,'TP1',4,'{}');raise exception 'duplicated';exception when unique_violation then null;end;
 insert into paper_config(run_id) values ('B');
 insert into paper_positions(signal_id,run_id,scan_cycle_id,symbol,status,source) values('B1','B','B','BTCUSDT','PENDING','{}');
 assert (select balance=1000 from paper_config where run_id='B');
 update paper_positions set risk=7.5 where signal_id=id0;
 insert into paper_positions(signal_id,run_id,scan_cycle_id,symbol,status,source,side,e,sl,step_size,min_qty,min_notional) values('test2','b4','X','ETHUSDT','PENDING','{}',1,100,99,.001,.001,5);
 perform paper_open_position('test2',t+120000);
 assert (select reason='RISK_LIMIT' from paper_positions where signal_id='test2');
 -- Open in an independent direction, with risk computed on previous mark only.
 update paper_positions set status='CLOSED' where signal_id=id0;
 id1:=pg_temp.signal5(8,'1 minute',100,'SHORT','SOLUSDT');select first_ms into t from paper_positions where signal_id=id1;
 perform pg_temp.series5('SOLUSDT',t,2,99.9,100.1);
 r:=advance_portfolio('b4',t+60000);
 assert (select status='OPEN' and x=99.95 and risk<2.5 from paper_positions where signal_id=id1),r::text;
 update paper_candles set h=102 where symbol='SOLUSDT' and kind='trade' and open_time=t+60000;
 r:=advance_portfolio('b4',t+120000);assert r->>'status'='OK',r::text;
 assert (select cursor_ms=t+120000 and pnl<0 and status='CLOSED' from paper_positions where signal_id=id1);
 for j in 1..2 loop
 w:=paper_get_monitor_targets(true);
 assert jsonb_array_length(w->'targets')=6;
 for i in 0..5 loop
 y:=w->'targets'->i;b:=(y->>'lo')::bigint;
 select jsonb_agg(jsonb_build_array(tm,100,101,99,100,1,1)) into rows1 from generate_series(b,(y->>'hi')::bigint-1,60000) tm;
 if y->>'kind'='funding' then rows1:='[]';end if;
 r:=paper_ingest_candles(jsonb_build_object('job',w->>'job','seq',i,'rows',rows1));assert r->>'problem' is null,r::text;
 end loop;
 r:=paper_evaluate_positions((w->>'job')::uuid);assert r->>'status'='PROBE_OK',r::text;
 assert r=paper_evaluate_positions((w->>'job')::uuid);
 end loop;
 assert (select count(*)=1001 from paper_candles where feed='PROBE' and symbol='BTCUSDT' and kind='trade' and open_time>=(w->>'until_ms')::bigint-60060000 and open_time<(w->>'until_ms')::bigint);
 assert not exists(select from paper_candles where feed='MONITOR' and open_time>=(w->>'until_ms')::bigint-60060000);
 w:=paper_get_monitor_targets(true);
 b:=(w->'targets'->3->>'lo')::bigint;
 r:=paper_ingest_candles(jsonb_build_object('job',w->>'job','seq',3,'rows',jsonb_build_array(jsonb_build_array(b,100,101,99,99,1,1))));
 assert r->>'problem'='CONFLICT',r::text;
 assert (select c=100 from paper_candles where feed='PROBE' and symbol='BTCUSDT' and kind='mark' and open_time=b);
 raise notice 'PASS age, disabled, malformed, gap at 51, expiry, partial interval, skip, risk, repeat, isolation, 1001, events';
end $$;
rollback;
begin;
set local search_path=crypto_b4,pg_catalog;
do $$
declare boundary_ms bigint; k text; ctx jsonb;arr jsonb;d jsonb;pack jsonb;r jsonb;a jsonb;h text;orig timestamptz;
begin
for j in 1..4 loop
boundary_ms:=1728000000000+7200000*j;k:='b4:USDM:2h:'||boundary_ms;ctx:=jsonb_build_object('T',boundary_ms,'scan_cycle_id',k);
perform control(ctx||'{"op":"start"}');
select jsonb_agg(jsonb_build_object('symbol','X'||i||'USDT','rank_position',i,'is_active',true,'quote_volume',100)) into arr from generate_series(1,5)i;
perform control(ctx||jsonb_build_object('op','select','selection',arr));
insert into scan_results(symbol_id,symbol,scan_cycle_id,cycle_timestamp,input_snapshot,input_hash) select id,symbol,k,to_timestamp(boundary_ms/1000),'{}','test' from crypto_symbols;
update scan_cycles set candidates=(select jsonb_object_agg(symbol,'{"status":"READY"}'::jsonb) from crypto_symbols) where scan_cycle_id=k;
select jsonb_agg(jsonb_build_object('symbol',symbol,'status',case when rank_position<=3 and j<>2 then 'SELECTED' else 'REJECTED' end,'entry_price',100,'stop_loss',98.5,'take_profit_1',102.25,'take_profit_2',103,'take_profit_3',103.75) order by symbol) into d from crypto_symbols;
select coalesce(jsonb_agg(jsonb_build_object('symbol',symbol,'scan_cycle_id',k)||'{"run_id":"b4","exchange":"binancefutures","market":"USDM","timeframe":"2h","strategy_version":"FIX","tier":1,"signal_direction":"LONG","tp1_allocation":40,"tp2_allocation":40,"tp3_allocation":20,"entry_price":100,"stop_loss":98.5,"tp1":102.25,"tp2":103,"tp3":103.75,"estimated_net_rr":1.6,"score_snapshot":{"source_hash":"test"}}'::jsonb order by symbol),'[]') into pack from crypto_symbols where rank_position<=3 and j<>2;
ctx:=ctx||jsonb_build_object('decisions',d,'signals',pack,'metrics','{}'::jsonb);
if j<>2 then
 perform control(ctx||'{"op":"stage"}');
 r:=control(ctx||'{"op":"stage"}');assert r->>'status'='STAGED',r::text;
 assert (select count(*)=0 from issued where scan_cycle_id=k);
 assert control(ctx||'{"op":"receipts"}')->'signals'=pack;
end if;
if j=3 then r:=control(jsonb_set(ctx,'{signals,0,stop_loss}','95')||'{"op":"stage"}');assert r->>'status'='FAILED'; continue;end if;
if j=4 then r:=control(ctx||'{"op":"fail"}');assert r->>'status'='FAILED';continue;end if;
r:=control(ctx||'{"op":"confirm","verified":true}');
assert r->>'status'=case when j=2 then 'NO_SIGNALS' else 'OK' end,r::text;
orig:=(r->>'available_at')::timestamptz;
a:=control(ctx||'{"op":"confirm","verified":true}');assert r=a;
if j=1 then assert (select count(*)=3 from issued where scan_cycle_id=k and entry_expires_at=orig+interval '2 hours' and decision_at<=orig);
assert control(jsonb_set(ctx,'{signals,0,tp1}','123')||'{"op":"stage"}')->>'status'='FAILED';end if;
end loop;
assert (select count(*)=3 from issued); assert (select count(*)=3 from crypto_b5.paper_positions where available_at is not null and qty is null);
raise notice 'PASS OK, timeout, replay, SL/TP conflict, NO_SIGNALS, verification failure, immutable expiry';
end $$;
-- Evaluate each cycle independently even when multiple windows overlap.
do $$
declare c record; n int; at_time timestamptz; delta interval;
begin
 for c in select scan_cycle_id,available_at,count(*) as expected from crypto_b4.issued group by 1,2 loop
   foreach delta in array array[interval '-1 microsecond',interval '0 seconds',interval '2 hours' - interval '1 microsecond',interval '2 hours'] loop
     at_time:=c.available_at+delta;
     select count(*) into n from crypto_b4.replay_at(at_time) r where r.scan_cycle_id=c.scan_cycle_id;
     if n <> (case when delta >= interval '0 seconds' and delta < interval '2 hours' then c.expected else 0 end) then raise exception 'REPLAY_TIME'; end if;
   end loop;
 end loop;
 if not found then raise exception 'No issued fixture to test'; end if;
end $$;
rollback;