begin;
create schema crypto_b5;
revoke all on schema crypto_b5 from public,anon,authenticated;
set local search_path=crypto_b5,pg_catalog;
alter default privileges in schema crypto_b5 revoke execute on functions from public;

create table paper_config (
 run_id text primary key, enabled boolean not null default true,
 initial_capital numeric not null default 1000 check(initial_capital>0),balance numeric not null default 1000,
 fee numeric not null default .00055, slip numeric not null default .0005, leverage int not null default 1 check(leverage=1),
 per_trade numeric not null default .0025, portfolio_limit numeric not null default .01,
 side_limit numeric not null default .0075, max_open int not null default 10,
 version text not null default 'B5.1', cursor_ms bigint, paused text, since_at timestamptz not null default clock_timestamp()
);
insert into paper_config(run_id) values ('b4');
create table paper_positions(
 signal_id text primary key,run_id text not null references paper_config,scan_cycle_id text not null,symbol text not null,
 market text not null default 'USDM',exchange text default 'binancefutures',version text,config_version text,
 priority int, side int, e numeric,sl numeric,tp1 numeric, step_size numeric,min_qty numeric,min_notional numeric,
 source jsonb not null, boundary_ms bigint,available_at timestamptz, entry_expires_at timestamptz,first_ms bigint,cursor_ms bigint,
 status text not null check(status in ('QUEUED','PENDING','EXPIRED','AMBIGUOUS','OPEN','CLOSED','REJECTED','SKIPPED')),
 reason text,data_status text not null default 'OK' check(data_status in ('OK','DATA_GAP')),
 entry_lo bigint,entry_hi bigint,model_entry_ms bigint, x numeric,qty numeric,remaining numeric, risk numeric,margin numeric,entry_fee numeric,
 book_review boolean,pnl numeric, unique(run_id,scan_cycle_id,symbol),
 check(qty>0 and remaining>=0 and remaining<=qty)
);
create unique index live_symbol on paper_positions(run_id,market,symbol) where status in ('PENDING','OPEN');
create table paper_position_events(
 signal_id text references paper_positions,event_key text not null,at_ms bigint not null,detail jsonb not null default '{}',primary key(signal_id,event_key),
 check(event_key ~ '^(TP[123]|STOP|CLOSED|TIMEOUT|OPENED|PENDING|EXPIRED|SKIPPED|REJECTED|AMBIGUOUS|FUNDING:[0-9]+|DATA_GAP:[0-9]+)$'),
 check(split_part(event_key,':',1) not in ('FUNDING','DATA_GAP') or split_part(event_key,':',2)=at_ms::text)
);
create table paper_candles(
 market text default 'USDM',symbol text,kind text check(kind in ('trade','mark')),tf text default '1m',
 open_time bigint check(open_time%60000=0),o numeric,h numeric,l numeric,c numeric,v numeric,quote_volume numeric,
 source text not null,received_at timestamptz default clock_timestamp(), primary key(market,symbol,kind,tf,open_time),
 check(l>0 and l<=least(o,c) and greatest(o,c)<=h and v>=0 and quote_volume>=0)
);
create table paper_funding(market text default 'USDM',symbol text,at_ms bigint,rate numeric not null,mark numeric not null check(mark>0),
 source text not null,received_at timestamptz default clock_timestamp(),primary key(market,symbol,at_ms));
create table paper_monitor_runs(
 id uuid primary key default gen_random_uuid(),run_id text references paper_config,probe boolean not null,
 started_at timestamptz default clock_timestamp(),finished_at timestamptz,until_ms bigint not null,
 targets jsonb not null default '[]',status text not null default 'RUNNING',earliest_gap bigint,
 records int default 0,errors int default 0,result jsonb);
create table receipts(job uuid references paper_monitor_runs,seq int,signature text,added int,problem text,gap bigint,primary key(job,seq));
create function ms(ts timestamptz) returns bigint language sql immutable strict as $$select floor(extract(epoch from ts)*1000)::bigint$$;
create function queue_signal() returns trigger language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare p jsonb:=new.payload; k text:=new.scan_cycle_id||':'||new.symbol; m jsonb; boundary bigint; bad text;
 d int; a numeric; b numeric; c numeric; z numeric; e0 numeric; w1 numeric;w2 numeric;w3 numeric; st text; rank0 int;
begin
 begin
 select sc.t,f into strict boundary,m from crypto_b4.scan_cycles sc cross join lateral jsonb_array_elements(sc.selection) f
 where sc.scan_cycle_id=new.scan_cycle_id and f->>'symbol'=new.symbol;
 d:=case p->>'signal_direction' when 'LONG' then 1 when 'SHORT' then -1 end;
 e0:=(p->>'entry_price')::numeric;z:=(p->>'stop_loss')::numeric;
 a:=(p->>'tp1')::numeric;b:=(p->>'tp2')::numeric;c:=(p->>'tp3')::numeric;
 w1:=(p->>'tp1_allocation')::numeric;w2:=(p->>'tp2_allocation')::numeric;w3:=(p->>'tp3_allocation')::numeric;
 rank0:=(p->>'final_rank')::int;
 if (d is not null and z>0 and c>0 and d*(e0-z)>0 and d*(a-e0)>0 and d*(b-a)>0 and d*(c-b)>0
 and w1>0 and w2>0 and w3>0 and w1+w2+w3=100 and boundary>0 and boundary%7200000=0 and boundary=ms((p->>'cycle_timestamp')::timestamptz)
 and new.scan_cycle_id='b4:USDM:2h:'||boundary and new.symbol ~ '^[A-Z0-9]{1,16}USDT$' and p->>'strategy_version'='FIX'
 and p->>'config_version'='B3.1' and p->>'run_id'='b4' and p->>'market'='USDM' and p->>'timeframe'='2h' and p->>'exchange'='binancefutures'
 and rank0 between 1 and 5 and (m->>'stepSize')::numeric>0 and (m->>'minQty')::numeric>0 and (m->>'minNotional')::numeric>0
 and (p->'entry_price')::text ~ '^[0-9.]+$' and c<'Infinity'::numeric and z<'Infinity'::numeric) is not true then bad:='INVALID_STATIC';end if;
 if bad is not null then st:='REJECTED';
 elsif not (select enabled from paper_config where run_id='b4') then st:='SKIPPED';bad:='DISABLED';
 else st:='QUEUED';end if;
 insert into paper_positions(signal_id,run_id,scan_cycle_id,symbol,source,status,reason,boundary_ms,side,e,sl,tp1,step_size,min_qty,min_notional,version,config_version,priority)
 values(k,'b4',new.scan_cycle_id,new.symbol,p,st,bad,boundary,d,e0,z,a,(m->>'stepSize')::numeric,(m->>'minQty')::numeric,(m->>'minNotional')::numeric,p->>'strategy_version',p->>'config_version',rank0);
 exception when others then
 begin
 insert into paper_positions(signal_id,run_id,scan_cycle_id,symbol,source,status,reason) values(k,'b4',new.scan_cycle_id,new.symbol,p,'REJECTED','INGEST_'||sqlstate);
 exception when others then return new;end;
 end;
 return new;
end $$;
create trigger paper_on_signal_insert after insert on crypto_b4.telegram_signals for each row execute function queue_signal();

create function confirm_cycle() returns trigger language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare n int; first_tick bigint;
begin
 if new.status='PARTIAL' then update paper_config set paused='PARTIAL:'||new.scan_cycle_id where run_id='b4';return new;end if;
 if new.status<>'OK' or old.available_at is not null then return new;end if;
 select count(*) into n from crypto_b4.telegram_signals s join paper_positions p on p.scan_cycle_id=s.scan_cycle_id and p.symbol=s.symbol and p.run_id='b4' where s.scan_cycle_id=new.scan_cycle_id;
 if n is distinct from (new.metrics->>'confirmed')::int or n=0 or new.available_at is null then raise exception 'PAPER_COUNT';end if;
 first_tick:=ceil(extract(epoch from new.available_at)/60)::bigint*60000;
 update paper_positions set available_at=new.available_at,entry_expires_at=new.available_at+interval '2 hours',first_ms=first_tick,cursor_ms=first_tick
 where scan_cycle_id=new.scan_cycle_id and run_id='b4';
 if new.available_at not between to_timestamp(new.t/1000) and to_timestamp(new.t/1000)+interval '45 minutes' then
 update paper_positions set status='REJECTED',reason='STALE_SIGNAL' where scan_cycle_id=new.scan_cycle_id and status='QUEUED' and run_id='b4';
 end if;
 return new;
end $$;
create trigger paper_confirmation before update of status on crypto_b4.scan_cycles for each row execute function confirm_cycle();
create function paper_get_monitor_targets(probe_mode boolean default false) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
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
 update paper_monitor_runs set targets=tasks where id=jid;
 return jsonb_build_object('job',jid,'targets',tasks,'until_ms',finish,'probe',probe_mode);
end $$;

create function paper_ingest_candles(p jsonb) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare j paper_monitor_runs; idx int:=(p->>'seq')::int; f jsonb; k text; sym text; lo bigint;hi bigint; t bigint; ts bigint;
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
 f:=j.targets->idx;k:=f->>'kind';sym:=f->>'symbol';lo:=(f->>'lo')::bigint;hi:=(f->>'hi')::bigint;t:=lo;
 src:='/fapi/v1/'||case k when 'trade' then 'klines' when 'mark' then 'markPriceKlines' else 'fundingRate' end;
 begin
 if p->>'problem' is not null or jsonb_typeof(rows0) is distinct from 'array' or jsonb_array_length(rows0)>1000 then raise exception 'INVALID_BATCH';end if;
 for r in select value from jsonb_array_elements(rows0) loop
 ts:=(r->>0)::bigint;
 if ts is null or ts<lo or ts>=hi then raise exception 'INVALID_TIME';end if;
 if k='funding' then
 if (r->>1 is not null and abs((r->>1)::numeric)<1 and (r->>2)::numeric>0 and (r->>2)::numeric<'Infinity'::numeric and ts>=t) is not true then raise exception 'FUNDING_DATA';end if;
 insert into paper_funding(symbol,at_ms,rate,mark,source) values(sym,ts,(r->>1)::numeric,(r->>2)::numeric,src) on conflict do nothing;
 if found then n:=n+1;elsif not exists(select from paper_funding where market='USDM' and symbol=sym and at_ms=ts and rate=(r->>1)::numeric and mark=(r->>2)::numeric) then raise exception 'CONFLICT';end if;
 t:=ts+1;
 else
 if ts>t then bad:=t;err:='DATA_GAP';exit;end if;
 if ts<>t or jsonb_array_length(r)<>7 then raise exception 'BAD_GRID';end if;
 vals:=array(select value::numeric from jsonb_array_elements_text(r) with ordinality q(value,i) where i>1 order by i);
 if array_position(vals,null) is not null or not ('Infinity'::numeric>all(vals)) then raise exception 'NUMBER';end if;
 insert into paper_candles(symbol,kind,open_time,o,h,l,c,v,quote_volume,source) values(sym,k,t,vals[1],vals[2],vals[3],vals[4],vals[5],vals[6],src) on conflict do nothing;
 if found then n:=n+1;elsif not exists(select from paper_candles x where x.market='USDM' and x.tf='1m' and x.symbol=sym and x.kind=k and x.open_time=t and array[x.o,x.h,x.l,x.c,x.v,x.quote_volume]=vals) then raise exception 'CONFLICT';end if;
 t:=t+60000;
 end if;
 end loop;
 if k<>'funding' and t<hi then err:='DATA_GAP';bad:=t;
 elsif k='funding' and jsonb_array_length(rows0)=1000 and t<hi then err:='TRUNCATED_FUNDING';bad:=t;end if;
 exception when others then n:=0;err:=case when sqlerrm='CONFLICT' then 'CONFLICT' else 'INVALID_BATCH' end;bad:=lo;
 end;
 insert into receipts values(j.id,idx,h,n,err,bad);
 return jsonb_build_object('job',j.id,'seq',idx,'added',n,'problem',err,'gap',bad);
end $$;
create function paper_open_position(id0 text,at0 bigint) returns void language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare p paper_positions; cfg paper_config; k numeric; used numeric; same_side numeric; busy numeric; cnt int; budget numeric;
 fill numeric; stop0 numeric; loss numeric; q numeric; depth numeric; why text;
begin
 select * into strict p from paper_positions where signal_id=id0 and status='PENDING' for update;
 select * into strict cfg from paper_config where run_id=p.run_id for update;
 select count(*),coalesce(sum(a.margin),0),coalesce(sum(a.risk),0),coalesce(sum(a.risk) filter(where a.side=p.side),0),
 cfg.balance+coalesce(sum(a.side*a.remaining*(m.c-a.x)),0)
 into cnt,busy,used,same_side,k from paper_positions a
 left join paper_candles m on m.market=a.market and m.kind='mark' and m.tf='1m' and m.symbol=a.symbol and m.open_time=at0-60000
 where a.run_id=p.run_id and a.status='OPEN';
 budget:=least(.0+k*cfg.per_trade,k*cfg.portfolio_limit-used,k*cfg.side_limit-same_side);
 fill:=p.e*(1+p.side*cfg.slip);stop0:=p.sl*(1-p.side*cfg.slip);
 loss:=p.side*(fill-stop0)+cfg.fee*(fill+stop0);
 if cnt>=cfg.max_open then why:='OPEN_LIMIT';
 elsif budget<=0 then why:='RISK_LIMIT';
 elsif loss<=0 then why:='INVALID_LOSS';
 else
 q:=floor(least(budget/loss,greatest(0,k-busy)/(fill*(1+cfg.fee)))/p.step_size)*p.step_size;
 if q*loss>budget or q*fill*(1+cfg.fee)>k-busy then q:=q-p.step_size;end if;
 if q<p.min_qty or q*fill<p.min_notional or q<=0 then why:='BELOW_MINIMUM';end if;
 end if;
 if why is not null then
 update paper_positions set status='SKIPPED',reason=why where signal_id=id0;
 insert into paper_position_events values(id0,'SKIPPED',at0,jsonb_build_object('reason',why,'budget',budget));return;end if;
 depth:=(p.source->'score_snapshot'->'book'->>(case p.side when 1 then 'askQty' else 'bidQty' end))::numeric;
 update paper_positions set status='OPEN',x=fill,qty=q,remaining=q,risk=q*loss,margin=q*fill,entry_fee=q*fill*cfg.fee,
 entry_lo=at0,entry_hi=at0+60000,model_entry_ms=at0+60000,
 book_review=coalesce((source#>>'{score_snapshot,book,review}')::boolean,true) or depth is null or depth<q where signal_id=id0;
 update paper_config set balance=balance-q*fill*cfg.fee where run_id=p.run_id;
 insert into paper_position_events values(id0,'OPENED',at0+60000,jsonb_build_object('lo',at0,'hi',at0+60000,'equity',k,'budget',budget,'reserved',q*loss,'quantity',q,'fee',q*fill*cfg.fee,'fill',fill));
end $$;

create function advance_portfolio(rid text,finish bigint) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare p paper_positions; cfg paper_config; t0 bigint; t bigint; bar paper_candles; mark0 numeric; blocking text; issue text; gap bigint;
begin
 if not pg_try_advisory_xact_lock(hashtextextended('b5:'||rid,0)) then return '{"status":"SKIPPED_LOCKED"}';end if;
 select * into strict cfg from paper_config where run_id=rid for update;
 if cfg.paused is not null or not cfg.enabled then return jsonb_build_object('status','PAUSED','reason',coalesce(cfg.paused,'DISABLED'));end if;
 select min(cursor_ms) into t0 from paper_positions where run_id=rid and status in ('QUEUED','PENDING','OPEN','AMBIGUOUS') and available_at is not null;
 if t0 is null then return '{"status":"EMPTY"}';end if;
 if t0<cfg.cursor_ms then update paper_config set paused='REPLAY_REQUIRED' where run_id=rid;return '{"status":"REPLAY_REQUIRED"}';end if;
 t:=t0;
 <<timeline>>
 while t<finish loop
 -- Receive signals in actual time, even if a monitor was late.
 for p in select * from paper_positions where run_id=rid and status='QUEUED' and first_ms<=t order by available_at,priority,symbol loop
 if exists(select from paper_positions a where a.run_id=rid and a.market=p.market and a.symbol=p.symbol and a.status in ('PENDING','OPEN') and (a.status='OPEN' or a.entry_expires_at>p.available_at)) then
 update paper_positions set status='SKIPPED',reason='BUSY_SYMBOL' where signal_id=p.signal_id;
 insert into paper_position_events values(p.signal_id,'SKIPPED',ms(p.available_at),'{"reason":"BUSY_SYMBOL"}');
 else
 update paper_positions set status='PENDING' where signal_id=p.signal_id;
 insert into paper_position_events values(p.signal_id,'PENDING',ms(p.available_at),'{}');
 end if;
 end loop;
 -- Validate the complete minute across all symbols before allocating any risk.
 for p in select * from paper_positions where run_id=rid and status in ('PENDING','OPEN','AMBIGUOUS') order by priority,symbol,signal_id loop
 if p.status='AMBIGUOUS' then issue:='AMBIGUOUS';blocking:=p.signal_id;exit timeline;end if;
 select * into bar from paper_candles where market=p.market and symbol=p.symbol and tf='1m' and kind='trade' and open_time=t;
 select c into mark0 from paper_candles where market=p.market and symbol=p.symbol and tf='1m' and kind='mark' and open_time=t;
 if bar.o is null or mark0 is null or (p.status='OPEN' and not exists(select from paper_candles where market=p.market and symbol=p.symbol and tf='1m' and kind='mark' and open_time=t-60000)) then
 issue:='DATA_GAP';blocking:=p.signal_id;gap:=t;
 update paper_positions set data_status='DATA_GAP' where signal_id=p.signal_id;
 insert into paper_position_events values(p.signal_id,'DATA_GAP:'||t,t,'{}') on conflict do nothing;
 exit timeline;
 end if;
 if p.status='OPEN' and (case p.side when 1 then bar.l<=p.sl or bar.h>=p.tp1 else bar.h>=p.sl or bar.l<=p.tp1 end
 or t>=p.model_entry_ms+259200000 or exists(select from paper_funding where market=p.market and symbol=p.symbol and at_ms>=t and at_ms<t+60000)) then
 issue:='BATCH6_REQUIRED';blocking:=p.signal_id;exit timeline;
 end if;
 if p.status='PENDING' and p.e between bar.l and bar.h then
 if to_timestamp((t+60000)/1000)>p.entry_expires_at or
 (case p.side when 1 then bar.l<=p.sl or bar.h>=p.tp1 else bar.h>=p.sl or bar.l<=p.tp1 end) or exists(select from paper_funding where market=p.market and symbol=p.symbol and at_ms>=t and at_ms<t+60000) then
 issue:='AMBIGUOUS';blocking:=p.signal_id;
 update paper_positions set status='AMBIGUOUS',reason='ORDER_OR_BOUNDARY',data_status='OK' where signal_id=p.signal_id;
 insert into paper_position_events values(p.signal_id,'AMBIGUOUS',t,jsonb_build_object('end_ms',t+60000,'reason','ORDER_OR_BOUNDARY'));
 exit timeline;
 end if;
 end if;
 end loop;
 for p in select * from paper_positions where run_id=rid and status='PENDING' order by priority,symbol,signal_id loop
 if exists(select from paper_candles where market=p.market and symbol=p.symbol and kind='trade' and tf='1m' and open_time=t and p.e between l and h) then
 perform paper_open_position(p.signal_id,t);
 elsif to_timestamp((t+60000)/1000)>=p.entry_expires_at then
 update paper_positions set status='EXPIRED',reason='NO_TOUCH',cursor_ms=t+60000,data_status='OK' where signal_id=p.signal_id;
 insert into paper_position_events values(p.signal_id,'EXPIRED',ms(p.entry_expires_at),'{}');
 end if;
 end loop;
 t:=t+60000;
 update paper_positions set cursor_ms=t,data_status='OK' where run_id=rid and status in ('OPEN','PENDING');
 if not found then
 select min(first_ms) into t0 from paper_positions where run_id=rid and status='QUEUED' and first_ms is not null;
 if t0 is null or t0>=finish then exit;end if;t:=t0;
 end if;
 end loop;
 update paper_config set cursor_ms=greatest(cursor_ms,least(t,finish)) where run_id=rid;
 return jsonb_build_object('status',coalesce(issue,'OK'),'cursor',least(t,finish),'gap',gap,'blocked',blocking,
 'counts',(select jsonb_object_agg(status,n) from (select status,count(*) n from paper_positions where run_id=rid group by status) z));
end $$;
create function paper_evaluate_positions(jid uuid) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare j paper_monitor_runs; res jsonb; total int; problems int; bad bigint; cnt int;
begin
 select * into strict j from paper_monitor_runs where id=jid;
 if not pg_try_advisory_xact_lock(hashtextextended('b5:'||j.run_id,0)) then return '{"status":"SKIPPED_LOCKED"}';end if;
 select * into strict j from paper_monitor_runs where id=jid for update;
 if j.finished_at is not null then return j.result;end if;
 select count(*),coalesce(sum(added),0),count(problem),min(gap) into cnt,total,problems,bad from receipts where job=jid;
 if cnt<>jsonb_array_length(j.targets) then problems:=problems+jsonb_array_length(j.targets)-cnt; res:='{"status":"INCOMPLETE"}';
 elsif j.probe then res:=jsonb_build_object('status',case when problems=0 then 'PROBE_OK' else 'PROBE_FAILED' end);
 elsif exists(select from receipts where job=jid and problem in ('CONFLICT','TRUNCATED_FUNDING','INVALID_BATCH')) then res:='{"status":"DATA_GAP"}';
 else
 begin
 res:=advance_portfolio(j.run_id,j.until_ms);
 exception when others then res:=jsonb_build_object('status','FAILED','code',sqlstate);problems:=problems+1;
 end;
 end if;
 bad:=least(bad,(res->>'gap')::bigint);
 res:=res||jsonb_build_object('job',jid,'pages',cnt,'added',total,'errors',problems,'earliest_gap',bad,'until_ms',j.until_ms);
 update paper_monitor_runs set status=res->>'status',finished_at=clock_timestamp(),records=total,errors=problems,earliest_gap=bad,result=res where id=jid;
 return res;
end $$;

create or replace function crypto_b2.dispatch(p jsonb) returns jsonb language plpgsql set search_path='' as $$
declare r jsonb;
begin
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

do $$ declare t text;begin
 for t in select tablename from pg_tables where schemaname='crypto_b5' loop
 execute format('alter table crypto_b5.%I enable row level security',t);
 end loop;
end $$;
revoke all on all tables in schema crypto_b5 from public,anon,authenticated;
revoke all on all functions in schema crypto_b5 from public,anon,authenticated;
revoke all on function crypto_b2.dispatch(jsonb) from public,anon,authenticated;
commit;
