begin;
-- Single USD-M simulation run. Install once in a new private schema.
create schema crypto_b2;
revoke all on schema crypto_b2 from public,anon,authenticated;
set local search_path=crypto_b2,pg_catalog;
create table scan_cycles(scan_cycle_id varchar(50) primary key,t bigint unique not null check(t%7200000=0),run_id text not null check(run_id='b2'),
 status text not null default 'RUNNING',expected_symbols int,selection jsonb,candidates jsonb not null default '{}',started_at timestamptz default clock_timestamp(),finished_at timestamptz,metrics jsonb);
create table crypto_symbols(id int generated always as identity primary key,symbol varchar(20) unique not null,is_active boolean,rank_position int,quote_volume numeric,t bigint);
create table raw_candles_data(symbol_id int references crypto_symbols,symbol varchar(20),"interval" text,open_time bigint,ohlcv jsonb not null,primary key(symbol,"interval",open_time));
create table scan_results(id int generated always as identity primary key,symbol_id int not null references crypto_symbols,symbol varchar(20) not null,scan_cycle_id varchar(50) references scan_cycles,cycle_timestamp timestamptz not null,created_at timestamptz default clock_timestamp(),unique(symbol,cycle_timestamp),unique(symbol_id,scan_cycle_id));
alter table scan_results add column input_snapshot jsonb not null,add column decision_snapshot jsonb,add column input_hash text not null;
create table asset_tiers(symbol text,scan_cycle_id varchar(50) references scan_cycles,rank_position int not null check(rank_position between 1 and 5),tier int not null check(tier=1),primary key(symbol,scan_cycle_id));
create table conflicts(id bigint generated always as identity,scan_cycle_id text,symbol text,stage text,at_time timestamptz default clock_timestamp());
create table access_guard(digest text,expires timestamptz);
do $$ declare r record;begin for r in select tablename from pg_tables where schemaname='crypto_b2' loop execute format('alter table crypto_b2.%I enable row level security',r.tablename);end loop;end $$;
create function crypto_b2.get_scan_results_with_symbols(p_scan_cycle_id text)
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
language sql stable set search_path=crypto_b2,pg_catalog as $$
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
create function crypto_b2.dispatch(p jsonb) returns jsonb language plpgsql set search_path=crypto_b2,pg_catalog as $$
declare op text:=p->>'op'; key_id text:=p->>'scan_cycle_id'; boundary bigint:=(p->>'T')::bigint; c scan_cycles; x jsonb; y jsonb; z jsonb; k jsonb; sym text; tf text; sid int; r int; h text; v jsonb; old jsonb; rows_out jsonb; ts timestamptz; batches int;
begin
 if key_id is distinct from 'b2:USDM:2h:'||boundary or boundary is null or boundary<1 or boundary>extract(epoch from clock_timestamp())*1000 then raise exception 'BAD_CYCLE';end if;
 ts:=to_timestamp(boundary/1000);
 if op='start' then insert into scan_cycles(scan_cycle_id,t,run_id) values(key_id,boundary,'b2') on conflict do nothing;end if;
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
revoke all on all functions in schema crypto_b2 from public,anon,authenticated;
revoke all on all tables in schema crypto_b2 from public,anon,authenticated;
-- Scoped simulation only. Requires temporary authorization in private access_guard.
create function public.crypto_b2_control(p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare token text:=current_setting('request.headers',true)::jsonb->>'x-b2-token';
begin
 if length(token) is null or length(token)<32 or not exists(select from crypto_b2.access_guard where expires>clock_timestamp() and digest=encode(sha256(convert_to(token,'UTF8')),'hex')) then raise exception 'DENIED' using errcode='42501';end if;
 return crypto_b2.dispatch(p);
end $$;
revoke all on function public.crypto_b2_control(jsonb) from public,anon,authenticated;
notify pgrst,'reload schema';
commit;
