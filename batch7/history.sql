-- Isolated local fixture for the two historical labels, no future values.
begin;
set local plpgsql.check_asserts=on;
set local search_path=crypto_b7,pg_catalog;
do $$
declare t bigint:=1728000000000+8*3600000; sid int; z record;
begin
 insert into crypto_b4.crypto_symbols(symbol) values ('TEST7USDT') returning id into sid;
 insert into crypto_b4.raw_candles_data(symbol,"interval",open_time,ohlcv)
 select 'BTCUSDT','2h',t-i*7200000::bigint,jsonb_build_array(t-i*7200000::bigint,100,130,80,case when i=1 then 115 when i=0 then 20 else 100 end)
 from generate_series(0,361) i;
 insert into crypto_b4.scan_cycles(scan_cycle_id,t,run_id)
 select 't:'||s,s,'b4' from generate_series(t-7776000000,t,7200000::bigint) s where (s/3600000)%24 between 8 and 22;
 insert into crypto_b4.scan_results(symbol_id,symbol,scan_cycle_id,cycle_timestamp,input_snapshot,input_hash)
 select sid,'TEST7USDT',c.scan_cycle_id,to_timestamp(c.t/1000),jsonb_build_object('row',jsonb_build_object('data_status','VALID','atr_1h',case when c.t=1728028800000 then 30 else 1 end,'close_price',100)),'demo'
 from crypto_b4.scan_cycles c where c.scan_cycle_id like 't:%';
 insert into crypto_b5.paper_positions(signal_id,run_id,scan_cycle_id,symbol,source,status,e,available_at,boundary_ms)
 values('ctx','b4','ctx','TEST7USDT','{"score_snapshot":{"adx_2h":14,"atr_1h":3}}','EXPIRED',100,to_timestamp(t/1000),t);
 select * into strict z from paper_positions_v where signal_id='ctx';
 assert z.cycle='BULL' and z.volatility='HIGH' and z.structure='RANGE';
 update crypto_b4.raw_candles_data set ohlcv=jsonb_set(ohlcv,'{4}','90') where open_time=t-7200000 and symbol='BTCUSDT';
 assert (select cycle='INTERMEDIATE' from paper_positions_v where signal_id='ctx');
 update crypto_b4.raw_candles_data set ohlcv=jsonb_set(ohlcv,'{4}','89') where open_time=t-7200000 and symbol='BTCUSDT';
 assert (select cycle='BEAR' from paper_positions_v where signal_id='ctx');
 raise notice 'PASS bull/bear, strict bounds, range, ATR history and future exclusion';
end $$;
rollback;
