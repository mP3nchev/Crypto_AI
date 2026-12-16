begin;
set local search_path=crypto_b5,pg_catalog;
lock table paper_monitor_runs,paper_candles,paper_funding in access exclusive mode;
do $$begin
 if exists(select from paper_monitor_runs where not probe and (records>0 or finished_at is null)) or exists(select from paper_positions) then raise exception 'NOT_PROBE_ONLY';end if;
end $$;
alter table paper_candles add column feed text not null default 'PROBE' check(feed in ('MONITOR','PROBE'));
alter table paper_candles alter column feed set default 'MONITOR', drop constraint paper_candles_pkey,add primary key(feed,market,symbol,kind,tf,open_time);
alter table paper_funding add column feed text not null default 'PROBE' check(feed in ('MONITOR','PROBE'));
alter table paper_funding alter column feed set default 'MONITOR',drop constraint paper_funding_pkey,add primary key(feed,market,symbol,at_ms);
create or replace function paper_ingest_candles(p jsonb) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare scope0 text;j paper_monitor_runs; idx int:=(p->>'seq')::int; f jsonb; k text; sym text; lo bigint;hi bigint; t bigint; ts bigint;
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
 exception when others then n:=0;err:=case when sqlerrm='CONFLICT' then 'CONFLICT' else 'INVALID_BATCH' end;bad:=case when err='CONFLICT' then ts else lo end;
 end;
 insert into receipts values(j.id,idx,h,n,err,bad);
 return jsonb_build_object('job',j.id,'seq',idx,'added',n,'problem',err,'gap',bad);
end $$;
create or replace function paper_open_position(id0 text,at0 bigint) returns void language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare p paper_positions; cfg paper_config; k numeric; used numeric; same_side numeric; busy numeric; cnt int; budget numeric;
 fill numeric; stop0 numeric; loss numeric; q numeric; depth numeric; why text;
begin
 select * into strict p from paper_positions where signal_id=id0 and status='PENDING' for update;
 select * into strict cfg from paper_config where run_id=p.run_id for update;
 select count(*),coalesce(sum(a.margin),0),coalesce(sum(a.risk),0),coalesce(sum(a.risk) filter(where a.side=p.side),0),
 cfg.balance+coalesce(sum(a.side*a.remaining*(m.c-a.x)),0)
 into cnt,busy,used,same_side,k from paper_positions a
 left join paper_candles m on m.feed='MONITOR' and m.market=a.market and m.kind='mark' and m.tf='1m' and m.symbol=a.symbol and m.open_time=at0-60000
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

create or replace function advance_portfolio(rid text,finish bigint) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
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
 select * into bar from paper_candles where feed='MONITOR' and market=p.market and symbol=p.symbol and tf='1m' and kind='trade' and open_time=t;
 select c into mark0 from paper_candles where feed='MONITOR' and market=p.market and symbol=p.symbol and tf='1m' and kind='mark' and open_time=t;
 if bar.o is null or mark0 is null or (p.status='OPEN' and not exists(select from paper_candles where feed='MONITOR' and market=p.market and symbol=p.symbol and tf='1m' and kind='mark' and open_time=t-60000)) then
 issue:='DATA_GAP';blocking:=p.signal_id;gap:=t;
 update paper_positions set data_status='DATA_GAP' where signal_id=p.signal_id;
 insert into paper_position_events values(p.signal_id,'DATA_GAP:'||t,t,'{}') on conflict do nothing;
 exit timeline;
 end if;
 if p.status='OPEN' and (case p.side when 1 then bar.l<=p.sl or bar.h>=p.tp1 else bar.h>=p.sl or bar.l<=p.tp1 end
 or t>=p.model_entry_ms+259200000 or exists(select from paper_funding where feed='MONITOR' and market=p.market and symbol=p.symbol and at_ms>=t and at_ms<t+60000)) then
 issue:='BATCH6_REQUIRED';blocking:=p.signal_id;exit timeline;
 end if;
 if p.status='PENDING' and p.e between bar.l and bar.h then
 if to_timestamp((t+60000)/1000)>p.entry_expires_at or
 (case p.side when 1 then bar.l<=p.sl or bar.h>=p.tp1 else bar.h>=p.sl or bar.l<=p.tp1 end) or exists(select from paper_funding where feed='MONITOR' and market=p.market and symbol=p.symbol and at_ms>=t and at_ms<t+60000) then
 issue:='AMBIGUOUS';blocking:=p.signal_id;
 update paper_positions set status='AMBIGUOUS',reason='ORDER_OR_BOUNDARY',data_status='OK' where signal_id=p.signal_id;
 insert into paper_position_events values(p.signal_id,'AMBIGUOUS',t,jsonb_build_object('end_ms',t+60000,'reason','ORDER_OR_BOUNDARY'));
 exit timeline;
 end if;
 end if;
 end loop;
 for p in select * from paper_positions where run_id=rid and status='PENDING' order by priority,symbol,signal_id loop
 if exists(select from paper_candles where feed='MONITOR' and market=p.market and symbol=p.symbol and kind='trade' and tf='1m' and open_time=t and p.e between l and h) then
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
create or replace function paper_evaluate_positions(jid uuid) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare j paper_monitor_runs; res jsonb; total int; problems int; bad bigint; cnt int;
begin
 select * into strict j from paper_monitor_runs where id=jid;
 if not pg_try_advisory_xact_lock(hashtextextended('b5:'||j.run_id,0)) then return '{"status":"SKIPPED_LOCKED"}';end if;
 select * into strict j from paper_monitor_runs where id=jid for update;
 if j.finished_at is not null then return j.result;end if;
 select count(*),coalesce(sum(added),0),count(problem),min(gap) into cnt,total,problems,bad from receipts where job=jid;
 if cnt<>jsonb_array_length(j.targets) then problems:=problems+jsonb_array_length(j.targets)-cnt; res:='{"status":"INCOMPLETE"}';
 elsif j.probe then res:=jsonb_build_object('status',case when problems=0 then 'PROBE_OK' else 'PROBE_FAILED' end);
 elsif exists(select from receipts where job=jid and problem='CONFLICT') then
 update paper_config set paused='CONFLICT:'||jid where run_id=j.run_id;
 res:='{"status":"CONFLICT"}';
 elsif exists(select from receipts where job=jid and problem in ('TRUNCATED_FUNDING','INVALID_BATCH')) then
 update paper_positions set data_status='DATA_GAP' where run_id=j.run_id and status in ('QUEUED','PENDING','OPEN') and symbol in (select j.targets->seq->>'symbol' from receipts where job=jid and problem is not null);
 res:='{"status":"DATA_GAP"}';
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


commit;
