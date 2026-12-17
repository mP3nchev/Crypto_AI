\set ON_ERROR_STOP on
begin;
set local plpgsql.check_asserts=on;
-- Fixture clock only inside this rolled-back transaction. Keep live 45 minute guard unchanged.
do $$begin execute replace(pg_get_functiondef('crypto_b2.dispatch_b7(jsonb)'::regprocedure),'interval ''45 minutes''','interval ''121 minutes''');end$$;
do $$
declare t bigint:=crypto_b5.ms(date_trunc('hour',clock_timestamp(),'UTC'))/7200000*7200000;
 k text:='b4:USDM:2h:'||t; p jsonb:=jsonb_build_object('T',t,'scan_cycle_id',k,'b7_schedule',true,'b7_owner','test'); sel jsonb; a jsonb; bars jsonb; b jsonb; d jsonb; r jsonb;
begin
 -- Start from a claimed slot, independent of wall clock.
 insert into crypto_b7.slot_leases values(k,'test',now(),now());
 perform crypto_b4.control(p||'{"op":"start"}');
 insert into crypto_b7.calls values(k,'test','start',0,1,0,0);
 select jsonb_agg(jsonb_build_object('symbol',s,'rank_position',i,'is_active',true,'quote_volume',100)) into sel from unnest(array['BTCUSDT','ETHUSDT','SOLUSDT']) with ordinality q(s,i);
 sel:=crypto_b2.dispatch(p||jsonb_build_object('op','select','selection',sel))->'selection';
 select jsonb_agg(jsonb_build_array(t-i*7200000::bigint,100,100,100,100,1,t-(i-1)*7200000::bigint-1,100) order by i desc) into bars from generate_series(1,200)i;
 select jsonb_agg(jsonb_build_object('symbol',v->>'symbol','input',jsonb_build_object('row',v||p||'{"market":"USDM","sma_20":100}', 'series',bars,'short',jsonb_build_object('2h',jsonb_path_query_array(bars,'$[180 to 199]'))))) into a from jsonb_array_elements(sel)v;
 b:=p||jsonb_build_object('op','batch','batch_no',0,'items',a-2,'requests',12,'retries',0);
 perform crypto_b2.dispatch(b);perform crypto_b2.dispatch(b);
 perform crypto_b2.dispatch(p||jsonb_build_object('op','batch','batch_no',1,'items',jsonb_build_array(a->2),'requests',7,'retries',1));
 select jsonb_agg(jsonb_build_object('symbol',v->>'symbol','status','REJECTED')) into d from jsonb_array_elements(sel)v;
 r:=crypto_b2.dispatch(p||jsonb_build_object('op','confirm','signals','[]'::jsonb,'decisions',d,'market_calls',6,'metrics','{}'::jsonb));
 assert r->>'status'='NO_SIGNALS' and r->'metrics' @> '{"batches":2,"requests":28,"binance":24,"taapi":4,"retries":1,"profile":"TECH3"}',r::text;
 raise notice 'PASS TECH3, duplicate batch, retry and cost ledger %',r->'metrics';
end$$;
rollback;
