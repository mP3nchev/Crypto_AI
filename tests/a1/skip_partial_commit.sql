-- A1 F1-04. Why SKIPPED pages and evaluation must share one transaction: a page that is committed without
-- evaluation makes the next attempt fail when Binance has finalised the last minute in between.
\set ON_ERROR_STOP on
set plpgsql.check_asserts=on;
begin;
set local search_path=crypto_b5,pg_catalog;
create function pg_temp.signal5(i int,delay interval,price numeric default 100,st text default 'LONG',sym text default 'BTCUSDT') returns text language plpgsql as $$
declare t0 bigint:=1728000000000+7200000*i; k text:='b4:USDM:2h:'||t0; ts timestamptz:=to_timestamp(t0/1000); d int:=case st when 'SHORT' then -1 else 1 end;
begin
 insert into crypto_b4.scan_cycles(scan_cycle_id,t,selection,metrics,run_id) values(k,t0,jsonb_build_array(jsonb_build_object('symbol',sym,'stepSize','0.001','minQty','0.001','minNotional','5')),'{"confirmed":1}','b4');
 insert into crypto_b4.telegram_signals(scan_cycle_id,symbol,decision_at,payload) values(k,sym,ts,jsonb_build_object('symbol',sym,'scan_cycle_id',k,'cycle_timestamp',ts,'final_rank',1,'tier',1,'entry_price',price,'signal_direction',st,'stop_loss',100-d,'tp1',100+d*1.5,'tp2',100+d*2,'tp3',100+d*2.5)||'{"run_id":"b4","exchange":"binancefutures","market":"USDM","timeframe":"2h","strategy_version":"FIX","config_version":"B3.1","tp1_allocation":40,"tp2_allocation":40,"tp3_allocation":20}'::jsonb);
 assert (select qty is null and pnl is null and available_at is null and status in ('QUEUED','SKIPPED','REJECTED') from paper_positions where scan_cycle_id=k);
 update crypto_b4.scan_cycles set available_at=ts+delay,status='OK' where scan_cycle_id=k;
 return k||':'||sym;
end $$;
select pg_temp.signal5(1,'0 seconds') \gset
update paper_positions set status='SKIPPED',reason='BUSY_SYMBOL';
do $$
declare a jsonb; b jsonb; lo bigint; r jsonb; idx int; first0 jsonb;
begin
 a:=crypto_skip.plan();
 select o-1,(v->>'lo')::bigint into idx,lo from jsonb_array_elements(a->'targets') with ordinality q(v,o) where v->>'kind'='trade' order by o limit 1;
 first0:=jsonb_build_array(lo,100,100.5,99.8,100,5,500);
 r:=crypto_skip.paper_ingest_candles(jsonb_build_object('job',a->>'job','seq',idx,'rows',jsonb_build_array(first0,jsonb_build_array(lo+60000,100,100.1,99.9,100,1,100))));
 assert (r->>'added')::int=2,r::text;
 update crypto_skip.paper_monitor_runs set status='FAILED',finished_at=clock_timestamp(),errors=1;
 b:=crypto_skip.plan();
 assert b->'targets'->idx->'lo'=a->'targets'->idx->'lo','the cursor must not have moved';
 r:=crypto_skip.paper_ingest_candles(jsonb_build_object('job',b->>'job','seq',idx,'rows',jsonb_build_array(first0,jsonb_build_array(lo+60000,100,100.1,99.9,100,2,200))));
 assert r->>'problem'='CONFLICT',r::text;
 raise notice 'PASS A1 partial commit leads to CONFLICT';
end$$;
rollback;
