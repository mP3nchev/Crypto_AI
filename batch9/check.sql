\set ON_ERROR_STOP on
begin;
set local plpgsql.check_asserts=on;
do $$
declare p jsonb; r jsonb;
begin
 p:=jsonb_build_object('op','paper_get_monitor_targets','b7_schedule',true,'slot_ms',crypto_b5.ms(date_trunc('hour',clock_timestamp()-interval '5 minutes','UTC')+interval '5 minutes'));
 r:=crypto_b2.dispatch(p);
 assert crypto_b2.dispatch(p)->>'status'='DUPLICATE_SLOT';
 assert (select count(*)=1 from crypto_b5.paper_monitor_runs where scheduled_for is not null);
 assert crypto_b2.dispatch('{"op":"paper_get_monitor_targets"}')->>'job'<>r->>'job';
 assert not has_function_privilege('anon','crypto_b2.dispatch(jsonb)','EXECUTE');
 begin perform public.crypto_b2_control('{}');raise exception 'UNAUTHORIZED';exception when insufficient_privilege then null;end;
 raise notice 'PASS unique monitor slot, manual isolation, anon denial';
end$$;
rollback;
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
create temp table market(x jsonb);
\copy market from 'batch9/minute.json'
do $$
declare id0 text; bar paper_candles; u jsonb; t bigint; r jsonb; z numeric;
begin
 select x into u from market;t:=(u->>'lo')::bigint;z:=(u->>'o')::numeric;
 id0:=pg_temp.signal5(1,'0 seconds');
 update paper_positions set e=z,sl=z-10,tp1=z+10,source=source||jsonb_build_object('tp1',z+10,'tp2',z+15,'tp3',z+20),
 first_ms=t,cursor_ms=t,available_at=to_timestamp(t/1000),entry_expires_at=to_timestamp(t/1000)+interval '2 hours' where signal_id=id0;
 insert into funding_windows values('MONITOR','BTCUSDT',t,t+60000);
 insert into paper_candles(symbol,kind,open_time,o,h,l,c,v,quote_volume,source)
 select 'BTCUSDT',k,t,z,(u->>'h')::numeric,(u->>'l')::numeric,(u->>'c')::numeric,(u->>'v')::numeric,(u->>'q')::numeric,'isolated' from unnest(array['trade','mark']) k;
 select * into strict bar from paper_candles where kind='trade';
 assert proved(bar,u->'rows0');assert not proved(bar,(u->'rows0')-2);
 r:=advance_portfolio('b4',t+60000);
 assert r->>'status'='AMBIGUOUS',r::text;
 assert (r->>'cursor')::bigint=t;
 insert into trade_proof(feed,symbol,lo,rows0) values('MONITOR','BTCUSDT',t,u->'rows0');
 r:=advance_portfolio('b4',t+60000);
 assert (select status='CLOSED' from paper_positions where signal_id=id0),r::text;
 perform advance_portfolio('b4',t+60000);
 assert not exists(select from unresolved);
 raise notice 'PASS replay % trades, input OHLCV, synthetic levels, missing row rejection, resolved %',jsonb_array_length(u->'rows0'),r;
end$$;
rollback;
