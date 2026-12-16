begin;
set local search_path=crypto_b2,pg_catalog;
do $test$
declare base jsonb; sel jsonb; item jsonb; input jsonb; rec jsonb; res jsonb; xx bigint:=1728000000000; t bigint; sym text:='BTCUSDT'; saved jsonb; a record;
begin
for i in 0..1 loop
 t:=xx+7200000*i;
 base:=jsonb_build_object('T',t,'scan_cycle_id','b2:USDM:2h:'||t);
 perform dispatch(base||'{"op":"start"}');
 sel:=jsonb_build_array(jsonb_build_object('symbol',sym,'quote_volume',100+i,'rank_position',1,'is_active',true));
 res:=dispatch(base||jsonb_build_object('op','select','selection',sel));
 rec:=base||jsonb_build_object('symbol_id',1,'symbol',sym,'rank_position',1,'market','USDM','cs_volume',100+i,'close_price',50+i,'sma_20',40.5+i);
 input:=jsonb_build_object('row',rec,'series',(select jsonb_agg(jsonb_build_array(t-j*7200000::bigint,1,1,1,1,1,t-(j-1)*7200000::bigint-1,1) order by j desc) from generate_series(1,200)j),'short',jsonb_build_object('2h',(select jsonb_agg(jsonb_build_array(t-j*7200000::bigint,1,60,1,51+i-j,1,t-(j-1)*7200000::bigint-1,1) order by j desc) from generate_series(1,20)j)));
 item:=base||jsonb_build_object('op','batch','items',jsonb_build_array(jsonb_build_object('symbol',sym,'input',input)));
 for j in 1..3 loop res:=dispatch(item);assert res->'candidates'->sym->>'status'='READY';end loop;
 res:=dispatch(base||'{"op":"done"}');assert jsonb_array_length(res->'rows')=1;
 for j in 1..2 loop res:=dispatch(base||'{"op":"finish","decisions":[{"symbol":"BTCUSDT","status":"REJECTED"}],"metrics":{}}');end loop;
 assert res->>'status'='PARTIAL';
 res:=dispatch(jsonb_set(item,'{items,0,input,row,close_price}','444'));assert res->>'status'='CONFLICT';
end loop;
select * into strict a from get_scan_results_with_symbols('b2:USDM:2h:'||xx);
assert a.cs_volume=100 and a.close_price=50;
assert (select count(*)=21 from raw_candles_data);
assert (select count(*)=2 from asset_tiers);
assert (select count(*)=2 from scan_results where decision_snapshot is not null);
raise notice 'PASS X/Y, 21 candles, restore, conflict, repeated decisions';
end $test$;
rollback;
