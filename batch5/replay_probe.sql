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
declare id0 text; id1 text;t bigint; resp jsonb;
begin
 assert (select count(*)=0 from paper_positions);
 id0:=pg_temp.signal5(32,'45 minutes',100,'LONG','B5TESTUSDT');
 id1:=pg_temp.signal5(33,'45 minutes 1 millisecond',100,'SHORT','B5TESTUSDT');
 assert (select reason='STALE_SIGNAL' from paper_positions where signal_id=id1);
 select first_ms into t from paper_positions where signal_id=id0;
 assert (select status='QUEUED' and qty is null from paper_positions where signal_id=id0);
 perform pg_temp.series5('B5TESTUSDT',t,1,101,103);
 resp:=advance_portfolio('b4',t+60000);
 assert (select status='PENDING' and qty is null from paper_positions where signal_id=id0),resp::text;
 perform pg_temp.series5('B5TESTUSDT',t+60000,1,99.9,100.1);
 resp:=advance_portfolio('b4',t+120000);
 assert (select status='OPEN' and risk<=2.5 and risk>2.49 and x=100.05 from paper_positions where signal_id=id0),resp::text;
end $$;
do $$
declare orig paper_monitor_runs; job0 uuid; f jsonb; a jsonb; r jsonb; lo0 bigint;hi0 bigint;
begin
 select * into strict orig from paper_monitor_runs where probe and status='PROBE_OK' order by started_at limit 1;
 insert into paper_monitor_runs(run_id,probe,until_ms,targets) values('b4',true,orig.until_ms,orig.targets) returning id into job0;
 for i in 0..5 loop
 f:=orig.targets->i;lo0:=(f->>'lo')::bigint;hi0:=(f->>'hi')::bigint;
 if f->>'kind'='funding' then
 select coalesce(jsonb_agg(jsonb_build_array(at_ms,rate,mark) order by at_ms),'[]') into a from paper_funding where feed='PROBE' and symbol=f->>'symbol' and at_ms>=lo0 and at_ms<hi0;
 else
 select jsonb_agg(jsonb_build_array(open_time,o,h,l,c,v,quote_volume) order by open_time) into a from paper_candles where feed='PROBE' and symbol=f->>'symbol' and kind=f->>'kind' and open_time>=lo0 and open_time<hi0;
 end if;
 r:=paper_ingest_candles(jsonb_build_object('job',job0,'seq',i,'rows',a));
 assert (r->>'added')::int=0 and r->>'problem' is null,r::text;
 end loop;
 r:=paper_evaluate_positions(job0);assert r->>'status'='PROBE_OK' and (r->>'added')::int=0,r::text;
end $$;
rollback;
select (select count(*) from crypto_b5.paper_positions) as after_rollback,(select count(*) from crypto_b5.paper_candles where feed='PROBE') as probe_rows,(select count(*) from crypto_b5.paper_candles where feed='MONITOR') as official_rows,(select count(*) from crypto_b4.issued) as issued,(select balance from crypto_b5.paper_config where run_id='b4') as balance;