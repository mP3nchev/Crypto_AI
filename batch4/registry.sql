begin;
-- Single USD-M simulation run. Install once in a new private schema.
create schema crypto_b4;
revoke all on schema crypto_b4 from public,anon,authenticated;
set local search_path=crypto_b4,pg_catalog;
create table scan_cycles(scan_cycle_id varchar(50) primary key,t bigint unique not null check(t%7200000=0),run_id text not null check(run_id='b4'),
 status text not null default 'RUNNING',expected_symbols int,selection jsonb,candidates jsonb not null default '{}',started_at timestamptz default clock_timestamp(),finished_at timestamptz,metrics jsonb);
create table crypto_symbols(id int generated always as identity primary key,symbol varchar(20) unique not null,is_active boolean,rank_position int,quote_volume numeric,t bigint);
create table raw_candles_data(symbol_id int references crypto_symbols,symbol varchar(20),"interval" text,open_time bigint,ohlcv jsonb not null,primary key(symbol,"interval",open_time));
create table scan_results(id int generated always as identity primary key,symbol_id int not null references crypto_symbols,symbol varchar(20) not null,scan_cycle_id varchar(50) references scan_cycles,cycle_timestamp timestamptz not null,created_at timestamptz default clock_timestamp(),unique(symbol,cycle_timestamp),unique(symbol_id,scan_cycle_id));
alter table scan_results add column input_snapshot jsonb not null,add column decision_snapshot jsonb,add column input_hash text not null;
create table asset_tiers(symbol text,scan_cycle_id varchar(50) references scan_cycles,rank_position int not null check(rank_position between 1 and 5),tier int not null check(tier=1),primary key(symbol,scan_cycle_id));
create table conflicts(id bigint generated always as identity,scan_cycle_id text,symbol text,stage text,at_time timestamptz default clock_timestamp());

do $$ declare r record;begin for r in select tablename from pg_tables where schemaname='crypto_b4' loop execute format('alter table crypto_b4.%I enable row level security',r.tablename);end loop;end $$;
create function crypto_b4.get_scan_results_with_symbols(p_scan_cycle_id text)
RETURNS TABLE (
  id                  integer,
  symbol_id           integer,
  symbol              character varying,
  scan_cycle_id       character varying,
  scan_time           timestamp with time zone,
  scan_date           date,
  cycle_timestamp     timestamp with time zone,
  rank_position       integer,
  cs_volume           numeric,   
  rsi_2h              numeric,
  macd_value_2h       numeric,
  macd_signal_2h      numeric,
  macd_histogram_2h   numeric,
  adx_2h              numeric,
  ema_200_2h          numeric,
  ema_20_2h           numeric,
  ema_50_2h           numeric,
  stochrsi_k_2h       numeric,
  stochrsi_d_2h       numeric,
  willr_2h            numeric,
  mfi_2h              numeric,
  rsi_1h              numeric,
  macd_value_1h       numeric,
  macd_signal_1h      numeric,
  macd_histogram_1h   numeric,
  vwap_1h             numeric,
  obv_1h              numeric,
  atr_1h              numeric,
  bbw_1h              numeric,
  ema_20_1h           numeric,
  ema_50_1h           numeric,
  stochrsi_k_1h       numeric,
  stochrsi_d_1h       numeric,
  willr_15m           numeric,
  rsi_15m             numeric,
  sma_20              numeric,
  open_price          numeric,   
  close_price         numeric,
  high_price          numeric,
  low_price           numeric,
  volume              numeric,   
  candle_volume       numeric,   
  created_at          timestamp with time zone
)
language sql stable set search_path=crypto_b4,pg_catalog as $$
 select s.id,
 s.symbol_id,
 s.symbol,
 s.scan_cycle_id,
 s.created_at,
 (s.cycle_timestamp at time zone 'UTC')::date,
 s.cycle_timestamp,
 (v->>'rank_position')::int,
 (v->>'cs_volume')::numeric,
 (v->>'rsi_2h')::numeric,
 (v->>'macd_value_2h')::numeric,
 (v->>'macd_signal_2h')::numeric,
 (v->>'macd_histogram_2h')::numeric,
 (v->>'adx_2h')::numeric,
 (v->>'ema_200_2h')::numeric,
 (v->>'ema_20_2h')::numeric,
 (v->>'ema_50_2h')::numeric,
 (v->>'stochrsi_k_2h')::numeric,
 (v->>'stochrsi_d_2h')::numeric,
 (v->>'willr_2h')::numeric,
 (v->>'mfi_2h')::numeric,
 (v->>'rsi_1h')::numeric,
 (v->>'macd_value_1h')::numeric,
 (v->>'macd_signal_1h')::numeric,
 (v->>'macd_histogram_1h')::numeric,
 (v->>'vwap_1h')::numeric,
 (v->>'obv_1h')::numeric,
 (v->>'atr_1h')::numeric,
 (v->>'bbw_1h')::numeric,
 (v->>'ema_20_1h')::numeric,
 (v->>'ema_50_1h')::numeric,
 (v->>'stochrsi_k_1h')::numeric,
 (v->>'stochrsi_d_1h')::numeric,
 (v->>'willr_15m')::numeric,
 (v->>'rsi_15m')::numeric,
 (v->>'sma_20')::numeric,
 (v->>'open_price')::numeric,
 (v->>'close_price')::numeric,
 (v->>'high_price')::numeric,
 (v->>'low_price')::numeric,
 (v->>'volume')::numeric,
 (v->>'candle_volume')::numeric,
 s.created_at
 from scan_results s cross join lateral (select s.input_snapshot->'row' v) q
 where s.scan_cycle_id=p_scan_cycle_id order by 8
$$;
create function crypto_b4.base_run(p jsonb) returns jsonb language plpgsql set search_path=crypto_b4,pg_catalog as $$
declare op text:=p->>'op'; key_id text:=p->>'scan_cycle_id'; boundary bigint:=(p->>'T')::bigint; c scan_cycles; x jsonb; y jsonb; z jsonb; k jsonb; sym text; tf text; sid int; r int; h text; v jsonb; old jsonb; rows_out jsonb; ts timestamptz; batches int;
begin
 if key_id is distinct from 'b4:USDM:2h:'||boundary or boundary is null or boundary<1 or boundary>extract(epoch from clock_timestamp())*1000 then raise exception 'BAD_CYCLE';end if;
 ts:=to_timestamp(boundary/1000);
 if op='start' then insert into scan_cycles(scan_cycle_id,t,run_id) values(key_id,boundary,'b4') on conflict do nothing;end if;
 select * into strict c from scan_cycles where scan_cycle_id=key_id for update;
 if op='start' then return jsonb_build_object('status',c.status,'selection',c.selection,'candidates',c.candidates,'T',boundary,'scan_cycle_id',key_id);end if;
 if op='select' then
 if jsonb_typeof(p->'selection') is distinct from 'array' or jsonb_array_length(p->'selection')>5 then raise exception 'BAD_SELECTION';end if;
 if c.selection is not null then
 if (select jsonb_agg(a-'symbol_id') from jsonb_array_elements(c.selection)a) is distinct from (select jsonb_agg(a-'symbol_id') from jsonb_array_elements(p->'selection')a) then insert into conflicts(scan_cycle_id,stage) values(key_id,'selection');return '{"status":"CONFLICT"}';end if;
 else
 c.selection:='[]';r:=0;
 if jsonb_array_length(p->'selection')>0 then update crypto_symbols set is_active=false where t<=boundary;end if;
 for x in select value from jsonb_array_elements(p->'selection') loop
 sym:=x->>'symbol';r:=r+1;
 if sym !~ '^[A-Z0-9]+USDT$' or c.candidates?sym or (x->>'rank_position')::int is distinct from r or coalesce((x->>'quote_volume')::numeric,0)<=0 or (x->>'is_active')::boolean is not true then raise exception 'BAD_RANK'; end if;
 insert into crypto_symbols(symbol,is_active,rank_position,quote_volume,t) values(sym,true,r,(x->>'quote_volume')::numeric,boundary) on conflict(symbol) do update set is_active=true,rank_position=excluded.rank_position,quote_volume=excluded.quote_volume,t=boundary where crypto_symbols.t<=boundary;
 select id into strict sid from crypto_symbols where symbol=sym;
 c.selection:=c.selection||jsonb_build_array(x||jsonb_build_object('symbol_id',sid));c.candidates:=c.candidates||jsonb_build_object(sym,jsonb_build_object('status','PENDING'));end loop;
 update scan_cycles set selection=c.selection,expected_symbols=r,candidates=c.candidates where scan_cycle_id=key_id;
 end if;
 return jsonb_build_object('selection',c.selection,'scan_cycle_id',key_id,'T',boundary);
 elsif op='batch' then
 if jsonb_typeof(p->'items') is distinct from 'array' or jsonb_array_length(p->'items')>2 then raise exception 'BATCH_LIMIT';end if;
 for x in select value from jsonb_array_elements(p->'items') loop
 sym:=x->>'symbol';select value into strict y from jsonb_array_elements(c.selection) where value->>'symbol'=sym;
 sid:=(y->>'symbol_id')::int;r:=(y->>'rank_position')::int;
 if x->>'status'='INVALID_DATA' then
 if c.candidates->sym->>'status'='PENDING' then c.candidates:=jsonb_set(c.candidates,array[sym],x);elsif c.candidates->sym is distinct from x then raise exception 'INVALID_RETRY';end if;continue;end if;
 z:=x->'input';v:=z->'row';
 if (v->>'rank_position')::int is distinct from r or (v->>'symbol_id')::int is distinct from sid or v->>'symbol' is distinct from sym or v->>'scan_cycle_id' is distinct from key_id or (v->>'T')::bigint is distinct from boundary or v->>'market' is distinct from 'USDM' then raise exception 'KEY_MISMATCH';end if;
 h:=encode(sha256(convert_to((z-'received_at'-'requests'-'retries'#-'{row,received_at}'#-'{row,started_at}'#-'{row,symbol_id}')::text,'UTF8')),'hex');
 begin
 if exists(select from scan_results where scan_cycle_id=key_id and symbol=sym and input_hash<>h) or c.candidates->sym->>'status'='INVALID_DATA' then raise exception 'CONFLICT_INPUT';end if;
 if coalesce(jsonb_array_length(z->'series'),0) not between 200 and 1000 or exists(select from jsonb_array_elements(z->'series') with ordinality as a(bar,j) where (bar->>0)::bigint is distinct from boundary-(jsonb_array_length(z->'series')-j+1)*7200000 or (bar->>6)::bigint is distinct from (bar->>0)::bigint+7199999) then raise exception 'HISTORY';end if;
 if (select count(*) from jsonb_each(z->'short') u cross join lateral jsonb_array_elements(u.value))>200 then raise exception 'CACHE_LIMIT';end if;
 for tf,k in select a.key,b.value from jsonb_each(z->'short') a cross join lateral jsonb_array_elements(a.value)b loop
 if tf not in ('1m','15m','1h','2h') or (k->>6)::bigint>=boundary then raise exception 'FUTURE';end if;
 insert into raw_candles_data values(sid,sym,tf,(k->>0)::bigint,k) on conflict do nothing;
 if not found and not exists(select from raw_candles_data where symbol=sym and "interval"=tf and open_time=(k->>0)::bigint and ohlcv=k and symbol_id=sid) then raise exception 'CONFLICT_CANDLE';end if;
 end loop;
 if (select count(*)<>20 or abs(avg((ohlcv->>4)::numeric)-(v->>'sma_20')::numeric)>0.00000001 from raw_candles_data where symbol=sym and "interval"='2h' and open_time>=boundary-144000000 and open_time<boundary) then raise exception 'CONFLICT_SMA'; end if;
 insert into scan_results(symbol_id,symbol,scan_cycle_id,cycle_timestamp,input_snapshot,input_hash) values(sid,sym,key_id,ts,z||jsonb_build_object('series_hash',encode(sha256(convert_to((z->'series')::text,'UTF8')),'hex')),h) on conflict(symbol_id,scan_cycle_id) do nothing;
 insert into asset_tiers values(sym,key_id,r,1) on conflict do nothing;
 if not exists(select from asset_tiers where symbol=sym and scan_cycle_id=key_id and rank_position=r and tier=1) then raise exception 'CONFLICT_TIER';end if;
 if c.candidates->sym->>'status'='PENDING' then c.candidates:=jsonb_set(c.candidates,array[sym],'{"status":"READY"}');end if;
 exception when raise_exception then
 insert into conflicts(scan_cycle_id,symbol,stage) values(key_id,sym,sqlerrm);
 if c.candidates->sym->>'status'='PENDING' then c.candidates:=jsonb_set(c.candidates,array[sym],jsonb_build_object('status','INVALID_DATA','stage','cache','reason',sqlerrm,'checks',null));end if;
 if c.status<>'RUNNING' or c.candidates->sym->>'status'='READY' then return jsonb_build_object('status','CONFLICT','symbol',sym,'reason',sqlerrm);end if;
 end;
 end loop;
 update scan_cycles set candidates=c.candidates where scan_cycle_id=key_id;
 return jsonb_build_object('scan_cycle_id',key_id,'T',boundary,'candidates',c.candidates,'processed',jsonb_array_length(p->'items'),'requests',p->'requests','retries',p->'retries');
 elsif op='done' then
 if exists(select from jsonb_each(c.candidates) where value->>'status'='PENDING') then raise exception 'INCOMPLETE';end if;
 select coalesce(jsonb_agg((s.input_snapshot->'row')||to_jsonb(a)||jsonb_build_object('tier',t.tier,'input_hash',s.input_hash) order by a.rank_position),'[]') into rows_out from get_scan_results_with_symbols(key_id) a join scan_results s on s.id=a.id join asset_tiers t on t.scan_cycle_id=a.scan_cycle_id and t.symbol=a.symbol and t.rank_position=a.rank_position;
 return jsonb_build_object('rows',rows_out,'candidates',c.candidates,'T',boundary,'scan_cycle_id',key_id);
 elsif op='finish' then
 if (select count(*)<>count(distinct a->>'symbol') from jsonb_array_elements(p->'decisions') a) then raise exception 'DUPLICATE_DECISION';end if;
 for x in select value from jsonb_array_elements(p->'decisions') loop
 sym:=x->>'symbol';
 if not (c.candidates?sym) or coalesce(x->>'status','') not in ('REJECTED','SELECTED','NOT_SELECTED','INVALID_DATA') then raise exception 'DECISION';end if;
 select decision_snapshot into strict old from scan_results where symbol=sym and scan_cycle_id=key_id;
 if old is not null and old<>x then insert into conflicts(scan_cycle_id,symbol,stage) values(key_id,sym,'decision');return '{"status":"CONFLICT"}';end if;
 end loop;
 for x in select value from jsonb_array_elements(p->'decisions') loop
 sym:=x->>'symbol';update scan_results set decision_snapshot=x where symbol=sym and scan_cycle_id=key_id and decision_snapshot is null;
 c.candidates:=jsonb_set(c.candidates,array[sym],x);
 end loop;
 if c.expected_symbols is null or (select count(*) from jsonb_each(c.candidates))<>c.expected_symbols or exists(select from jsonb_each(c.candidates) where value->>'status' in ('PENDING','READY')) then raise exception 'INCOMPLETE';end if;
 update scan_cycles set candidates=c.candidates,finished_at=clock_timestamp(),status=case when expected_symbols=0 then 'ERROR' when expected_symbols<5 or exists(select from jsonb_each(c.candidates) where value->>'status'='INVALID_DATA') then 'PARTIAL' else 'COMPLETE' end,metrics=(p->'metrics')||jsonb_build_object('duration_ms',round(extract(epoch from clock_timestamp()-started_at)*1000)) where scan_cycle_id=key_id and finished_at is null;
 return (select to_jsonb(sc)-'selection' from scan_cycles sc where scan_cycle_id=key_id);
 end if;
 raise exception 'UNKNOWN_OPERATION';
end $$;
revoke all on all functions in schema crypto_b4 from public,anon,authenticated;
revoke all on all tables in schema crypto_b4 from public,anon,authenticated;

-- Only the isolated simulation namespace owns these rows.
alter table crypto_b4.scan_cycles add column available_at timestamptz, add column pending jsonb;
create table crypto_b4.telegram_signals (
 scan_cycle_id varchar(50) references crypto_b4.scan_cycles not null,
 symbol text not null,decision_at timestamptz not null default clock_timestamp(), payload jsonb not null,
 run_id text generated always as (payload->>'run_id') stored,
 strategy_version text generated always as (payload->>'strategy_version') stored,
 config_version text generated always as (payload->>'config_version') stored,
 exchange text generated always as (payload->>'exchange') stored,
 market text generated always as (payload->>'market') stored,
 timeframe text generated always as (payload->>'timeframe') stored,
 score_snapshot jsonb generated always as (payload->'score_snapshot') stored,
 primary key(scan_cycle_id,symbol),
 check (payload->>'symbol'=symbol and payload->>'scan_cycle_id'=scan_cycle_id and (payload->>'tier')::integer=1));
alter table crypto_b4.telegram_signals enable row level security;
revoke all on crypto_b4.telegram_signals from public,anon,authenticated;
create view crypto_b4.issued with (security_invoker=true) as
 select s.*,c.available_at,c.available_at+interval '2 hours' as entry_expires_at
 from crypto_b4.telegram_signals s join crypto_b4.scan_cycles c using(scan_cycle_id)
 where c.status='OK' and c.available_at is not null;
revoke all on crypto_b4.issued from public,anon,authenticated;
create function crypto_b4.control(p jsonb) returns jsonb language plpgsql set search_path=crypto_b4,pg_catalog as $$
declare k text:=p->>'scan_cycle_id'; op text:=p->>'op';c scan_cycles; x jsonb; ans jsonb; saved jsonb; pack jsonb:=p->'signals'; n int; sel int; final text;
begin
 if k is null or k!~'^b4:USDM:2h:[0-9]{13}$' then raise exception 'BAD_ID';end if;
 if op='receipts' then
 return (select jsonb_build_object('signals',coalesce(jsonb_agg(payload order by symbol),'[]'::jsonb)) from telegram_signals where scan_cycle_id=k);
 end if;
 if k is distinct from 'b4:USDM:2h:'||(p->>'T') then raise exception 'BAD_TIME';end if;
 if op='start' then
 ans:=base_run(p);select * into strict c from scan_cycles where scan_cycle_id=k;
 return ans||jsonb_build_object('resume',c.pending,'closed',c.finished_at is not null,'report',case when c.finished_at is not null then to_jsonb(c)-'selection'-'pending' else null end);
 end if;
 select * into strict c from scan_cycles where scan_cycle_id=k for update;
 if c.finished_at is not null then
 if op in ('stage','confirm') and (p->'signals' is distinct from c.pending->'signals' or p->'decisions' is distinct from c.pending->'decisions') then return '{"status":"FAILED","reason":"CONFLICT"}';end if;
 return to_jsonb(c)-'selection'-'pending';
 end if;
 if op in ('select','batch','done') and c.pending is null then return base_run(p);end if;
 if op not in ('stage','confirm','fail') or op is null then raise exception 'BAD_OPERATION';end if;
 begin
 if op='fail' then raise exception 'VERIFY_FAILED';end if;
 if jsonb_typeof(pack) is distinct from 'array' or jsonb_typeof(p->'decisions') is distinct from 'array' then raise exception 'BAD_PAYLOAD';end if;
 n:=jsonb_array_length(pack);
 select count(*) into sel from jsonb_array_elements(p->'decisions') a where a->>'status'='SELECTED';
 if n<>sel or n>5 or n<>(select count(distinct a->>'symbol') from jsonb_array_elements(pack) a) then raise exception 'SIGNAL_COUNT';end if;
 if c.pending is not null and (pack is distinct from c.pending->'signals' or p->'decisions' is distinct from c.pending->'decisions') then raise exception 'CONFLICT';end if;
 if op='stage' then
 if n=0 then raise exception 'EMPTY_STAGE';end if;
 for x in select value from jsonb_array_elements(pack) loop
 if (x->>'run_id'='b4' and x->>'strategy_version'='FIX' and x->>'market'='USDM' and x->>'timeframe'='2h' and x->>'exchange'='binancefutures' and x->>'scan_cycle_id'=k and (x->>'tier')::int=1 and (x->>'estimated_net_rr')::numeric>=1.5 and (x->>'tp1_allocation')::numeric+(x->>'tp2_allocation')::numeric+(x->>'tp3_allocation')::numeric=100 and x->>'signal_direction' in ('LONG','SHORT')) is not true then raise exception 'INVALID_SIGNAL';end if;
 if not exists(select from scan_results s where s.scan_cycle_id=k and s.symbol=x->>'symbol' and s.input_hash=x#>>'{score_snapshot,source_hash}') or not exists(select from jsonb_array_elements(p->'decisions') a where a->>'symbol'=x->>'symbol' and a->>'status'='SELECTED' and a->'stop_loss'=x->'stop_loss' and a->'entry_price'=x->'entry_price' and a->'take_profit_1'=x->'tp1' and a->'take_profit_2'=x->'tp2' and a->'take_profit_3'=x->'tp3') then raise exception 'INPUT_CONFLICT';end if;
 insert into telegram_signals(scan_cycle_id,symbol,payload) values(k,x->>'symbol',x) on conflict do nothing;
 if not found and not exists(select from telegram_signals where scan_cycle_id=k and symbol=x->>'symbol' and payload=x) then raise exception 'CONFLICT';end if;
 end loop;
 update scan_cycles set pending=coalesce(pending,p-'op') where scan_cycle_id=k;
 return jsonb_build_object('status','STAGED','count',n);
 end if;
 if n>0 and (c.pending is null or (p->>'verified')::boolean is not true) then raise exception 'NOT_VERIFIED';end if;
 select coalesce(jsonb_agg(payload order by symbol),'[]') into saved from telegram_signals where scan_cycle_id=k;
 if jsonb_array_length(saved)<>n or not (saved @> pack and pack @> saved) then raise exception 'READBACK';end if;
 ans:=base_run(p||'{"op":"finish"}'::jsonb);
 if ans->>'status' not in ('COMPLETE','PARTIAL') then raise exception 'INCOMPLETE';end if;
 final:=case when ans->>'status'='PARTIAL' then 'PARTIAL' when n=0 then 'NO_SIGNALS' else 'OK' end;
 update scan_cycles set status=final,pending=coalesce(pending,p-'op'),available_at=case when final='OK' then clock_timestamp() end,metrics=metrics||jsonb_build_object('confirmed',n) where scan_cycle_id=k;
 exception when others then
 update scan_cycles set status='FAILED',finished_at=clock_timestamp(),metrics=jsonb_build_object('reason',sqlerrm,'confirmed',0) where scan_cycle_id=k;
 end;
 return (select to_jsonb(sc)-'selection'-'pending' from scan_cycles sc where scan_cycle_id=k);
end $$;
revoke all on all functions in schema crypto_b4 from public,anon,authenticated;
-- Preserve the existing guarded entry point and the previous run.
alter function crypto_b2.dispatch(jsonb) rename to dispatch_v2;
create function crypto_b2.dispatch(p jsonb) returns jsonb language plpgsql set search_path='' as $$
begin
 if p->>'scan_cycle_id' like 'b4:%' then return crypto_b4.control(p);end if;
 return crypto_b2.dispatch_v2(p);
end $$;
revoke all on function crypto_b2.dispatch(jsonb) from public,anon,authenticated;
-- Read-only GET. Invoker still needs EXECUTE on the pre-existing authenticated RPC.
create function public.crypto_b4_receipts(cycle_key text) returns jsonb language sql stable security invoker set search_path='' as $$
 select public.crypto_b2_control(jsonb_build_object('op','receipts','scan_cycle_id',cycle_key))
$$;
revoke all on function public.crypto_b4_receipts(text) from public,authenticated;
grant execute on function public.crypto_b4_receipts(text) to anon;
notify pgrst,'reload schema';
commit;
