begin;
set local search_path=crypto_b5,pg_catalog;
create table proof_parts(job uuid references paper_monitor_runs,symbol text,start_ms bigint,part jsonb not null,primary key(job,symbol,start_ms));
alter table proof_parts enable row level security;
-- Each aggregate is [time, price, quantity, aggId, firstTradeId, lastTradeId].
create or replace function proved(bar paper_candles,rows0 jsonb) returns boolean language plpgsql immutable as $$
declare x jsonb; prev_t bigint; prev_id bigint;last_id bigint; price numeric; qty numeric:=0; hi numeric;lo numeric; first0 numeric;
begin
 if rows0 is null or jsonb_array_length(rows0) not between 1 and 5994 then return false;end if;
 for x in select value from jsonb_array_elements(rows0) loop
 if ((x->>0)::bigint between bar.open_time and bar.open_time+59999 and (x->>1)::numeric>0 and (x->>2)::numeric>0 and (x->>3)::bigint>=0 and (x->>4)::bigint between 0 and (x->>5)::bigint) is not true then return false;end if;
 if prev_t is not null and ((x->>0)::bigint<prev_t or (x->>3)::bigint<>prev_id+1 or (x->>4)::bigint<>last_id+1) then return false;end if;
 prev_t:=(x->>0)::bigint;prev_id:=(x->>3)::bigint;last_id:=(x->>5)::bigint;price:=(x->>1)::numeric;qty:=qty+(x->>2)::numeric;
 first0:=coalesce(first0,price);hi:=greatest(hi,price);lo:=least(lo,price);
 end loop;
 return (row(first0,hi,lo,price,qty)=row(bar.o,bar.h,bar.l,bar.c,bar.v)) is true;
exception when others then return false;
end $$;


create or replace function paper_get_monitor_targets(probe_mode boolean default false) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare finish bigint:=ms(clock_timestamp())/60000*60000; jid uuid; tasks jsonb;
begin
 insert into paper_monitor_runs(run_id,until_ms,probe) values('b4',finish,probe_mode) returning id into jid;
 with needed as (
 select symbol,min(cursor_ms) as t0 from paper_positions where run_id='b4' and not probe_mode and available_at is not null
 and (status in ('QUEUED','PENDING','OPEN','AMBIGUOUS') or data_status='DATA_GAP') group by symbol
 union all select 'BTCUSDT',finish-1001*60000 where probe_mode
 ), pages as (
 select symbol,k,st,least(st+60000000,finish) as en from needed cross join (values('trade'),('mark'),('funding')) f(k)
 cross join lateral generate_series(t0,finish-1,60000000::bigint) st
 )
 select coalesce(jsonb_agg(jsonb_build_object('symbol',symbol,'kind',k,'lo',st,'hi',en) order by symbol,k,st),'[]') into tasks from pages;
 if not probe_mode then
 tasks:=tasks||coalesce((select jsonb_agg(jsonb_build_object('symbol',p.symbol,'kind','agg','lo',u.lo+i*10000,'hi',u.lo+(i+1)*10000) order by i) from unresolved u join paper_positions p using(signal_id) cross join generate_series(0,5) i where u.run_id='b4' and u.reason='NEED_TRADES'),'[]');
 end if;
 update paper_monitor_runs set targets=tasks where id=jid;
 return jsonb_build_object('job',jid,'targets',tasks,'until_ms',finish,'probe',probe_mode);
end $$;

create or replace function paper_ingest_candles(p jsonb) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
<<page6>>
declare cnt0 int; merged jsonb; bucket bigint; scope0 text;j paper_monitor_runs; idx int:=(p->>'seq')::int; f jsonb; k text; sym text; lo bigint;hi bigint; t bigint; ts bigint;
 r jsonb; rows0 jsonb:=p->'rows'; h text:=md5(rows0::text); n int:=0;err text; bad bigint; vals numeric[]; src text; old receipts;
begin
 select * into strict j from paper_monitor_runs where id=(p->>'job')::uuid for update;
 if idx is null or idx<0 or idx>=jsonb_array_length(j.targets) then raise exception 'INVALID_PAGE';end if;
 select * into old from receipts where job=j.id and seq=idx;
 if found then
 if old.signature is distinct from h then raise exception 'DIFFERENT_RETRY';end if;
 return jsonb_build_object('job',j.id,'seq',idx,'added',old.added,'problem',old.problem);
 end if;
 if j.finished_at is not null then raise exception 'CLOSED_JOB';end if;
 scope0:=case when j.probe then 'PROBE' else 'MONITOR' end;
 f:=j.targets->idx;k:=f->>'kind';sym:=f->>'symbol';lo:=(f->>'lo')::bigint;hi:=(f->>'hi')::bigint;t:=lo;
 src:='/fapi/v1/'||case k when 'trade' then 'klines' when 'mark' then 'markPriceKlines' else 'fundingRate' end;
 begin
 if p->>'problem' is not null or jsonb_typeof(rows0) is distinct from 'array' or jsonb_array_length(rows0)>1000 then raise exception 'INVALID_BATCH';end if;
 if k='agg' then
 bucket:=lo/60000*60000;
 if hi<>lo+10000 or lo%10000<>0 or jsonb_array_length(rows0)>=1000 or exists(select from jsonb_array_elements(rows0) x where ((x->>0)::bigint between page6.lo and page6.hi-1) is not true) then
 err:='UNPROVEN_TRADES';bad:=lo;
 else
 insert into proof_parts values(j.id,sym,lo,rows0);
 select count(*) into cnt0 from proof_parts z where z.job=j.id and z.symbol=sym and z.start_ms between bucket and bucket+50000;
 if cnt0=6 then
 select jsonb_agg(x order by z.start_ms,i) into merged from proof_parts z cross join lateral jsonb_array_elements(z.part) with ordinality e(x,i)
 where z.job=j.id and z.symbol=sym and z.start_ms between bucket and bucket+50000;
 if not exists(select from paper_candles z where z.feed=scope0 and z.market='USDM' and z.kind='trade' and z.tf='1m' and z.symbol=sym and z.open_time=bucket and proved(z,merged)) then
 err:='UNPROVEN_TRADES';bad:=bucket;
 else
 insert into trade_proof(feed,symbol,lo,rows0) values(scope0,sym,bucket,merged) on conflict do nothing;
 if found then n:=jsonb_array_length(merged);elsif not exists(select from trade_proof z where z.feed=scope0 and z.symbol=sym and z.lo=bucket and z.rows0=merged) then raise exception 'CONFLICT';end if;
 end if;
 delete from proof_parts z where z.job=j.id and z.symbol=sym and z.start_ms between bucket and bucket+50000;
 end if;
 end if;
 else
 for r in select value from jsonb_array_elements(rows0) loop
 ts:=(r->>0)::bigint;
 if ts is null or ts<lo or ts>=hi then raise exception 'INVALID_TIME';end if;
 if k='funding' then
 if (r->>1 is not null and abs((r->>1)::numeric)<1 and (r->>2)::numeric>0 and (r->>2)::numeric<'Infinity'::numeric and ts>=t) is not true then raise exception 'FUNDING_DATA';end if;
 insert into paper_funding(feed,symbol,at_ms,rate,mark,source) values(scope0,sym,ts,(r->>1)::numeric,(r->>2)::numeric,src) on conflict do nothing;
 if found then n:=n+1;elsif not exists(select from paper_funding where feed=scope0 and market='USDM' and symbol=sym and at_ms=ts and rate=(r->>1)::numeric and mark=(r->>2)::numeric) then raise exception 'CONFLICT';end if;
 t:=ts+1;
 else
 if ts>t then bad:=t;err:='DATA_GAP';exit;end if;
 if ts<>t or jsonb_array_length(r)<>7 then raise exception 'BAD_GRID';end if;
 vals:=array(select value::numeric from jsonb_array_elements_text(r) with ordinality q(value,i) where i>1 order by i);
 if array_position(vals,null) is not null or not ('Infinity'::numeric>all(vals)) then raise exception 'NUMBER';end if;
 insert into paper_candles(feed,symbol,kind,open_time,o,h,l,c,v,quote_volume,source) values(scope0,sym,k,t,vals[1],vals[2],vals[3],vals[4],vals[5],vals[6],src) on conflict do nothing;
 if found then n:=n+1;elsif not exists(select from paper_candles x where x.feed=scope0 and x.market='USDM' and x.tf='1m' and x.symbol=sym and x.kind=k and x.open_time=t and array[x.o,x.h,x.l,x.c,x.v,x.quote_volume]=vals) then raise exception 'CONFLICT';end if;
 t:=t+60000;
 end if;
 end loop;
 if k<>'funding' and t<hi then err:='DATA_GAP';bad:=t;
 elsif k='funding' and jsonb_array_length(rows0)=1000 and t<hi then err:='TRUNCATED_FUNDING';bad:=t;end if;
 if k='funding' and err is null then
 insert into funding_windows values(scope0,sym,lo,hi) on conflict do nothing;
 end if;
 end if;
 exception when others then n:=0;err:=case when sqlerrm='CONFLICT' then 'CONFLICT' else 'INVALID_BATCH' end;bad:=case when err='CONFLICT' then ts else lo end;
 end;
 insert into receipts values(j.id,idx,h,n,err,bad);
 return jsonb_build_object('job',j.id,'seq',idx,'added',n,'problem',err,'gap',bad);
end $$;
create or replace function crypto_b2.dispatch(p jsonb) returns jsonb language plpgsql set search_path='' as $$
declare r jsonb; t bigint; j uuid; tasks jsonb;
begin
 if p->>'op'='paper_probe_b6' then
 t:=crypto_b5.ms(clock_timestamp())/60000*60000-600000;
 if p->>'recheck' is not null then
 select until_ms-60000 into strict t from crypto_b5.paper_monitor_runs where id=(p->>'recheck')::uuid and probe and targets->3->>'kind'='agg';
 end if;
 select jsonb_agg(jsonb_build_object('symbol','BTCUSDT','kind',k,'lo',t,'hi',t+60000) order by i) into tasks from unnest(array['trade','mark','funding']) with ordinality q(k,i);
 select tasks||jsonb_agg(jsonb_build_object('symbol','BTCUSDT','kind','agg','lo',t+i*10000,'hi',t+(i+1)*10000) order by i) into tasks from generate_series(0,5) i;
 insert into crypto_b5.paper_monitor_runs(run_id,until_ms,probe,targets) values('b4',t+60000,true,tasks) returning id into j;
 return jsonb_build_object('job',j,'targets',tasks,'until_ms',t+60000,'probe',true);
 end if;
 if p->>'op'='paper_get_monitor_targets' then return crypto_b5.paper_get_monitor_targets(coalesce((p->>'probe')::boolean,false));end if;
 if p->>'op'='paper_ingest_candles' then return crypto_b5.paper_ingest_candles(p);end if;
 if p->>'op'='paper_evaluate_positions' then return crypto_b5.paper_evaluate_positions((p->>'job')::uuid);end if;
 if p->>'scan_cycle_id' like 'b4:%' then
 r:=crypto_b4.control(p);
 if p->>'op'='confirm' then return r||jsonb_build_object('paper_positions',(select count(*) from crypto_b5.paper_positions where run_id='b4' and scan_cycle_id=p->>'scan_cycle_id'));end if;
 return r;
 end if;
 return crypto_b2.dispatch_v2(p);
end $$;
alter table paper_equity enable row level security;
alter table funding_windows enable row level security;
alter table unresolved enable row level security;
alter table trade_proof enable row level security;
alter table run_origin enable row level security;
revoke all on all tables in schema crypto_b5 from public,anon,authenticated;
revoke all on all functions in schema crypto_b5 from public,anon,authenticated;
revoke all on function crypto_b2.dispatch(jsonb) from public,anon,authenticated;
commit;
