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
-- Each scenario runs in a rollback-only database transaction.
create function pg_temp.seed6(i int,d int default 1) returns text language plpgsql as $$
declare k text; tm bigint; sym text:='TEST'||i||'USDT';
begin
 k:=pg_temp.signal5(i,'0 seconds',100,case d when 1 then 'LONG' else 'SHORT' end,sym);
 select first_ms into tm from paper_positions where signal_id=k;
 insert into funding_windows values('MONITOR',sym,tm,tm+300000000);
 perform pg_temp.series5(sym,tm,1,100,100);
 return k;
end $$;
create function pg_temp.bar6(sid text,idx int,o0 numeric,h0 numeric,l0 numeric,c0 numeric,v0 numeric default 1) returns void language plpgsql as $$
begin
 insert into paper_candles(symbol,kind,open_time,o,h,l,c,v,quote_volume,source)
 select symbol,k,first_ms+idx*60000,o0,h0,l0,c0,v0,1,'fixture' from paper_positions cross join (values('mark'),('trade')) f(k) where signal_id=sid;
end $$;
do $$
declare k text;t bigint;r jsonb;p paper_positions; want numeric[]:=array[-1.209,-0.190,1.029,1.739];seen numeric[]; sym text; q numeric;j jsonb; a jsonb;
begin
 for i in 1..4 loop
 k:=pg_temp.seed6(i);
 select first_ms into t from paper_positions where signal_id=k;
 if i<4 then
 if i>1 then perform pg_temp.bar6(k,1,100,case i when 2 then 101.5 else 102 end,100,101);end if;
 perform pg_temp.bar6(k,case i when 1 then 1 else 2 end,100,100,98,99);
 else perform pg_temp.bar6(k,1,100,103,100,102);end if;
 r:=advance_portfolio('b4',t+case i when 2 then 180000 when 3 then 180000 else 120000 end);
 select * into p from paper_positions where signal_id=k;
 assert p.status='CLOSED' and p.remaining=0 and p.x=100.05 and round(p.net_r,3)=want[i],concat(r,' ',p.net_r,' ',i);
 seen:=array_append(seen,round(p.net_r,3));
 assert p.pnl=(select sum(coalesce((detail->>'cash')::numeric,0)) from paper_position_events where signal_id=k)-p.entry_fee;
 assert p.pnl=p.gross-p.exit_fees-p.entry_fee;
 end loop;
 raise notice 'IT09 net R %',seen;
 k:=pg_temp.seed6(5,-1);select first_ms,symbol into t,sym from paper_positions where signal_id=k;
 perform pg_temp.bar6(k,1,100,100,98.5,99);perform pg_temp.bar6(k,2,99,100,99,100);perform pg_temp.bar6(k,3,102,103,101,102);
 insert into paper_funding(symbol,at_ms,rate,mark,source) values(sym,t+120100,.001,100,'test'),(sym,t+121100,.001,100,'test');
 r:=advance_portfolio('b4',t+180000);
 select qty into q from paper_positions where signal_id=k;
 assert (select remaining=.6*q and funding_usd=.12*q from paper_positions where signal_id=k),r::text;
 r:=advance_portfolio('b4',t+240000);r:=advance_portfolio('b4',t+240000);
 assert (select count(*)=2 from paper_position_events where signal_id=k and event_key like 'FUNDING:%');
 assert (select (detail->>'price')::numeric=102.051 and (detail->>'quantity')::numeric=.6*q from paper_position_events where signal_id=k and event_key='STOP');
 k:=pg_temp.seed6(6);select first_ms,symbol into t,sym from paper_positions where signal_id=k;
 perform pg_temp.bar6(k,1,98,99,97,98);r:=advance_portfolio('b4',t+120000);
 assert (select (detail->>'price')::numeric=97.951 from paper_position_events where signal_id=k and event_key='STOP');
 k:=pg_temp.seed6(7);select first_ms,symbol into t,sym from paper_positions where signal_id=k;
 perform pg_temp.bar6(k,1,100,102,98,100,4);
 r:=advance_portfolio('b4',t+120000);
 assert r->>'status'='AMBIGUOUS' and (r->>'cursor')::bigint=t+60000 and (select pnl is null from paper_positions where signal_id=k),r::text;
 j:=paper_get_monitor_targets(false);
 assert j->'targets' @> '[{"kind":"agg"}]';
 a:=paper_ingest_candles(jsonb_build_object('job',j->>'job','seq',jsonb_array_length(j->'targets')-6,'rows',jsonb_build_array(
 jsonb_build_array(t+60001,100,1,1,1,1),jsonb_build_array(t+60002,102,1,2,2,2),jsonb_build_array(t+60003,98,1,3,3,3),jsonb_build_array(t+60004,100,1,4,4,4))));
 assert a->>'problem' is null,a::text;
 for page in reverse 5..1 loop
 a:=paper_ingest_candles(jsonb_build_object('job',j->>'job','seq',jsonb_array_length(j->'targets')-page,'rows','[]'::jsonb));
 assert a->>'problem' is null,a::text;
 end loop;
 r:=advance_portfolio('b4',t+120000);
 assert (select status='CLOSED' and round(net_r,3)=1.029 from paper_positions where signal_id=k),r::text;
 r:=paper_recompute_position('b4','review_it10',t+60000,t+120000);
 assert (r->>'prefix_matches')::boolean and r->>'status'='OK',r::text;
 assert (select count(distinct balance)=1 from paper_config where run_id in ('b4','review_it10'));
 raise notice 'IT10 gap, both directions, ambiguity, aggregate proof, replay prefix passed';
 k:=pg_temp.seed6(8);select first_ms,symbol into t,sym from paper_positions where signal_id=k;
 r:=advance_portfolio('b4',t+120000);assert r->>'status'='DATA_GAP' and (r->>'cursor')::bigint=t+60000,r::text;
 perform pg_temp.bar6(k,1,100,101.5,100,101);
 perform pg_temp.series5(sym,t+120000,4319,100,100);
 perform pg_temp.bar6(k,4321,100,100,100,100);
 r:=advance_portfolio('b4',t+4322*60000);
 assert (select status='CLOSED' and reason='TIMEOUT' and closed_ms=t+4321*60000 from paper_positions where signal_id=k),r::text;
 assert (select (detail->>'quantity')::numeric=.6*qty from paper_position_events join paper_positions using(signal_id) where signal_id=k and event_key='TIMEOUT');
 perform take_equity('b4',t+4322*60000);
 assert (select balance=equity from paper_portfolio_summary where run_id='b4');
 assert (select count(*)>=72 from paper_equity where run_id='b4');
 insert into paper_config(run_id) values('draw');
 insert into paper_equity values('draw',0,1000,1000,1000,0),('draw',1,1100,1100,1100,0),('draw',2,990,990,990,0);
 assert (select max_drawdown=.1 from paper_portfolio_summary where run_id='draw');
 raise notice 'PASS timeout partial remainder, gap repair, hourly marks and drawdown';
end $$;
do $$
declare id0 text;id1 text;t bigint;r jsonb; k text; v numeric; i int; p paper_positions;
begin
 -- Competition for one slot, independent of input order.
 id0:=pg_temp.seed6(52);select first_ms into t from paper_positions where signal_id=id0;
 select * into p from paper_positions where signal_id=id0;
 p.signal_id:='other';p.symbol:='AAAUSDT';p.priority:=2;
 insert into paper_positions select p.*;
 perform pg_temp.series5('AAAUSDT',t,1,100,100);
 insert into funding_windows values('MONITOR','AAAUSDT',t,t+60000);
 update paper_config set max_open=1 where run_id='b4';
 r:=advance_portfolio('b4',t+60000);
 assert (select status='OPEN' from paper_positions where signal_id=id0);
 assert (select status='SKIPPED' and reason='OPEN_LIMIT' from paper_positions where signal_id='other'),r::text;
 perform pg_temp.bar6(id0,1,103,103,98,100);
 r:=advance_portfolio('b4',t+120000);
 assert (select status='CLOSED' and reason='TP3' from paper_positions where signal_id=id0);
 -- Input coverage guard, same-minute activation with unknown ordering.
 id0:=pg_temp.seed6(53);select first_ms into t from paper_positions where signal_id=id0;
 delete from funding_windows where symbol='TEST53USDT';
 r:=advance_portfolio('b4',t+60000);assert r->>'status'='DATA_GAP';
 insert into funding_windows values('MONITOR','TEST53USDT',t,t+60000);
 update paper_candles set h=102 where symbol='TEST53USDT' and kind='trade';
 r:=advance_portfolio('b4',t+60000);assert r->>'status'='AMBIGUOUS';
 assert (select qty is null and pnl is null from paper_positions where signal_id=id0);
 assert not exists(select from paper_position_events where signal_id=id0 and event_key='OPENED');
 for i in 1..2 loop
 k:='sign'||i;
 insert into paper_config(run_id) values(k);
 insert into paper_positions(signal_id,run_id,scan_cycle_id,symbol,status,source,qty,remaining,side) values(k,k,k,k,'OPEN','{}',2,2,case i when 1 then 1 else -1 end);
 insert into paper_funding(symbol,at_ms,rate,mark,source) values(k,t,.001,100,'test'),(k,t+2000,.001,100,'test');
 perform funding_cash(k,t);perform funding_cash(k,t);
 v:=case i when 1 then -.2 else .2 end;
 assert (select funding_usd=v from paper_positions where signal_id=k);
 update paper_positions set remaining=1 where signal_id=k;
 perform funding_cash(k,t+2000);
 assert (select funding_usd=v*1.5 from paper_positions where signal_id=k);
 end loop;
 raise notice 'IT11 PASS one slot, gap through targets, coverage, ambiguous entry, signed funding at q=2 and q=1';
end $$;
rollback;