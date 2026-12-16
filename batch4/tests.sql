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
assert (select count(*)=3 from issued);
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
