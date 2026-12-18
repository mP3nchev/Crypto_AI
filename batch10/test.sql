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
select pg_temp.signal5(1,'0 seconds');
select pg_temp.signal5(2,'0 seconds');
update paper_positions set status='SKIPPED',reason='BUSY_SYMBOL';
select set_config('request.headers',jsonb_build_object('x-b2-token',repeat('t',40))::text,true);
do $$declare r jsonb; first0 bigint; initial0 jsonb;begin
 select jsonb_agg(p) into initial0 from paper_positions p;
 select min(first_ms) into first0 from paper_positions;
 r:=crypto_skip.plan();
 perform crypto_skip.plan();
 assert (select count(*)=2 from crypto_skip.paper_positions);
 insert into crypto_skip.paper_candles(symbol,kind,open_time,o,h,l,c,v,quote_volume,source)
 select 'BTCUSDT',k,t,100,100,case when t=first0 then 100 else 98 end,100,1,1,'test' from unnest(array['mark','trade']) k cross join unnest(array[first0,first0+60000]) t;
 insert into crypto_skip.funding_windows values('MONITOR','BTCUSDT',first0,first0+120000);
 perform crypto_skip.evaluate((r->>'job')::uuid);
 assert exists(select from crypto_skip.paper_positions where status='CLOSED' and pnl<0);
 assert exists(select from crypto_skip.paper_positions where data_status='DATA_GAP');
 assert (select jsonb_agg(p)=initial0 from paper_positions p);
 assert (select balance=initial_capital from paper_config where run_id='b4');
 assert not has_function_privilege('anon','public.crypto_skip_report()','EXECUTE');
 raise notice 'PASS isolation, overlapping asset, skip replay, gap, access';
end$$;
rollback;
