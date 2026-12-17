-- Only while monitor is idle. No relaxation of OHLCV, sequence or page checks.
do $$
declare f regprocedure; src text; next0 text;
begin
 if exists(select from crypto_b5.paper_monitor_runs where finished_at is null and started_at>now()-interval '3 hours') then raise exception 'BUSY';end if;
 foreach f in array array['crypto_b5.proved(crypto_b5.paper_candles,jsonb)'::regprocedure,'crypto_b5.paper_get_monitor_targets(boolean)'::regprocedure,'crypto_b5.paper_ingest_candles(jsonb)'::regprocedure,'crypto_b2.dispatch_b7(jsonb)'::regprocedure] loop
 src:=pg_get_functiondef(f);
 next0:=replace(replace(replace(replace(replace(replace(replace(replace(src,'5994','11988'),'*10000,','*5000,'),'*10000)','*5000)'),'generate_series(0,5)','generate_series(0,11)'),'lo+10000','lo+5000'),'lo%10000','lo%5000'),'bucket+50000','bucket+55000'),'cnt0=6','cnt0=12');
 if next0=src or next0 like '%*10000,%' or next0 like '%*10000)%' then raise exception 'DRIFT %',f;end if;
 execute next0;
 end loop;
end$$;
