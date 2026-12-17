\set ON_ERROR_STOP on
begin;
create temp table m(x jsonb);
\copy m from 'batch9/minute.json'
do $$
declare u jsonb;req jsonb;target jsonb;rows1 jsonb;tm bigint;id0 uuid;ans jsonb;
begin
 select x into u from m;
 tm:=(u->>'lo')::bigint;
 req:=crypto_b2.dispatch('{"op":"paper_probe_b6"}');
 id0:=(req->>'job')::uuid;
 assert jsonb_array_length(req->'targets')=15;
 update crypto_b5.paper_monitor_runs set targets=(select jsonb_agg(v||jsonb_build_object('lo',(v->>'lo')::bigint+tm-until_ms+60000,'hi',(v->>'hi')::bigint+tm-until_ms+60000) order by i) from jsonb_array_elements(targets) with ordinality q(v,i)) where id=id0;
 insert into crypto_b5.paper_candles(feed,symbol,kind,open_time,o,h,l,c,v,quote_volume,source)
 values('PROBE','BTCUSDT','trade',tm,(u->>'o')::numeric,(u->>'h')::numeric,(u->>'l')::numeric,(u->>'c')::numeric,(u->>'v')::numeric,(u->>'q')::numeric,'test');
 for j in 0..11 loop
 select coalesce(jsonb_agg(x order by i),'[]') into rows1 from jsonb_array_elements(u->'rows0') with ordinality a(x,i) where (x->>0)::bigint between tm+j*5000 and tm+j*5000+4999;
 ans:=crypto_b2.dispatch(jsonb_build_object('op','paper_ingest_candles','job',id0,'seq',j+3,'rows',rows1));
 assert ans->>'problem' is null,ans::text;
 end loop;
 assert (select count(*)=12 from crypto_b7.evidence);
 assert (select rows0=u->'rows0' from crypto_b5.trade_proof where feed='PROBE' and lo=tm);
 raise notice 'PASS 12 pages and retained evidence';
end$$;
rollback;
