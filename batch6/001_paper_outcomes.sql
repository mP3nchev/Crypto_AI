begin;
set local search_path=crypto_b5,pg_catalog;
do $$begin if exists(select from paper_positions) or exists(select from paper_monitor_runs where finished_at is null) then raise exception 'B5_NOT_IDLE';end if;end $$;
update paper_config set version='B6.1' where run_id='b4';
alter table paper_positions add column gross numeric default 0 not null,add column exit_fees numeric default 0 not null,add column funding_usd numeric default 0 not null,add column other_costs numeric default 0 not null,add column net_r numeric,add column closed_ms bigint,add column next_tp int default 1 not null;
create table paper_equity(run_id text references paper_config,as_of bigint,balance numeric not null,equity numeric not null,free numeric not null,margin numeric not null,primary key(run_id,as_of));
create table trade_proof(feed text,symbol text,lo bigint,rows0 jsonb not null,received_at timestamptz default clock_timestamp(),primary key(feed,symbol,lo));
create table funding_windows(feed text,symbol text,lo bigint,hi bigint,primary key(feed,symbol,lo,hi));
create table unresolved(run_id text primary key references paper_config,signal_id text references paper_positions,lo bigint,prior text,reason text,scenarios text[]);
create table run_origin(signal_id text primary key references paper_positions, initial_state jsonb not null);
create function remember_origin() returns trigger language plpgsql set search_path=crypto_b5,pg_catalog as $$
begin
 if new.available_at is not null and new.status='QUEUED' then insert into run_origin values(new.signal_id,to_jsonb(new)) on conflict do nothing;end if;
 return new;
end $$;
create trigger paper_origin after insert or update of available_at on paper_positions for each row execute function remember_origin();
create function take_equity(rid text,at0 bigint) returns void language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare b numeric; k numeric; used numeric; missing int;
begin
 select balance into strict b from paper_config where run_id=rid;
 select b+coalesce(sum(p.side*p.remaining*(m.c-p.x)),0),coalesce(sum(p.margin),0),count(*) filter(where m.c is null)
 into k,used,missing from paper_positions p left join paper_candles m on m.feed='MONITOR' and m.market=p.market and m.kind='mark' and m.tf='1m' and m.symbol=p.symbol and m.open_time=at0-60000
 where p.run_id=rid and p.status='OPEN';
 if missing<>0 then raise exception 'MARK_MISSING';end if;
 insert into paper_equity values(rid,at0,b,k,greatest(0,least(b,k)-used),used) on conflict do nothing;
end $$;
create view paper_portfolio_summary with (security_invoker=true) as
 with points as (select e.*,greatest(c.initial_capital,max(e.equity) over(partition by e.run_id order by e.as_of)) peak from paper_equity e join paper_config c using(run_id))
 select c.run_id,c.balance,c.cursor_ms,c.paused,z.as_of as last_hour,z.equity as hourly_equity,
 case when m.missing=0 then c.balance+m.delta end as equity,
 case when m.missing=0 then greatest(0,least(c.balance,c.balance+m.delta)-m.used) end as free,
 m.used as margin,coalesce(z.max_drawdown,0) max_drawdown
 from paper_config c cross join lateral (
 select count(*) filter(where mark.c is null) missing,coalesce(sum(a.side*a.remaining*(mark.c-a.x)),0) delta,coalesce(sum(a.margin),0) used
 from paper_positions a left join paper_candles mark on mark.feed='MONITOR' and mark.market=a.market and mark.symbol=a.symbol and mark.kind='mark' and mark.tf='1m' and mark.open_time=c.cursor_ms-60000
 where a.run_id=c.run_id and a.status in ('OPEN','AMBIGUOUS') and a.remaining>0) m
 left join lateral(select p.*,max(1-p.equity/p.peak) over() max_drawdown from points p where p.run_id=c.run_id order by as_of desc limit 1) z on true;

create or replace function paper_open_position(id0 text,at0 bigint) returns void language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare p paper_positions; cfg paper_config; k numeric; used numeric; same_side numeric; busy numeric; cnt int; budget numeric;
 fill numeric; stop0 numeric; loss numeric; q numeric; depth numeric; why text;
begin
 select * into strict p from paper_positions where signal_id=id0 and status='PENDING' for update;
 select * into strict cfg from paper_config where run_id=p.run_id for update;
 select count(*),coalesce(sum(a.margin),0),coalesce(sum(a.risk),0),coalesce(sum(a.risk) filter(where a.side=p.side),0),
 cfg.balance+coalesce(sum(case when a.entry_lo<at0 then a.side*a.remaining*(m.c-a.x) else 0 end),0)
 into cnt,busy,used,same_side,k from paper_positions a
 left join paper_candles m on m.feed='MONITOR' and m.market=a.market and m.kind='mark' and m.tf='1m' and m.symbol=a.symbol and m.open_time=at0-60000
 where a.run_id=p.run_id and a.status='OPEN';
 if exists(select from paper_positions a where a.run_id=p.run_id and a.status='OPEN' and a.entry_lo<at0 and not exists(select from paper_candles m where m.feed='MONITOR' and m.market=a.market and m.kind='mark' and m.tf='1m' and m.symbol=a.symbol and m.open_time=at0-60000)) then raise exception 'MARK_MISSING';end if;
 budget:=least(.0+k*cfg.per_trade,k*cfg.portfolio_limit-used,k*cfg.side_limit-same_side);
 fill:=p.e*(1+p.side*cfg.slip);stop0:=p.sl*(1-p.side*cfg.slip);
 loss:=p.side*(fill-stop0)+cfg.fee*(fill+stop0);
 if cnt>=cfg.max_open then why:='OPEN_LIMIT';
 elsif budget<=0 then why:='RISK_LIMIT';
 elsif loss<=0 then why:='INVALID_LOSS';
 else
 q:=floor(least(budget/loss,greatest(0,least(cfg.balance,k)-busy)/(fill*(1+cfg.fee)))/p.step_size)*p.step_size;
 if q*loss>budget or q*fill*(1+cfg.fee)>least(cfg.balance,k)-busy then q:=q-p.step_size;end if;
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

create function cash_exit(sid text,kind text,at0 bigint,price numeric) returns void language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare p paper_positions; f numeric; q numeric; g numeric; fee0 numeric; net numeric; rem numeric;
begin
 select * into strict p from paper_positions where signal_id=sid and status='OPEN' for update;
 select fee into f from paper_config where run_id=p.run_id;
 q:=case when kind in ('TP1','TP2') then p.qty*(p.source->>(lower(kind)||'_allocation'))::numeric/100 else p.remaining end;
 if q is null or q<=0 or q>p.remaining or price<=0 then raise exception 'BAD_EXIT';end if;
 g:=p.side*q*(price-p.x);fee0:=q*price*f;rem:=p.remaining-q;
 net:=p.gross+g-p.entry_fee-p.exit_fees-fee0+p.funding_usd-p.other_costs;
 insert into paper_position_events values(sid,kind,at0,jsonb_build_object('quantity',q,'price',price,'gross',g,'fee',fee0,'cash',g-fee0));
 update paper_config set balance=balance+g-fee0 where run_id=p.run_id;
 update paper_positions set remaining=rem,margin=rem*x,risk=risk*rem/p.remaining,
 gross=gross+g,exit_fees=exit_fees+fee0,next_tp=next_tp+(kind like 'TP%')::int,
 status=case when rem=0 then 'CLOSED' else 'OPEN' end,
 pnl=case when rem=0 then net end, net_r=case when rem=0 then net/(qty*abs(e-sl)) end,
 closed_ms=case when rem=0 then at0 end,reason=case when rem=0 then kind end
 where signal_id=sid;
 if rem=0 then insert into paper_position_events values(sid,'CLOSED',at0,jsonb_build_object('net',net));end if;
end $$;

create function funding_cash(sid text,at0 bigint) returns void language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare p paper_positions;flow numeric;
begin
 select * into strict p from paper_positions where signal_id=sid and status='OPEN' for update;
 select -p.side*p.remaining*f.mark*f.rate into strict flow from paper_funding f where feed='MONITOR' and market=p.market and symbol=p.symbol and at_ms=at0;
 insert into paper_position_events values(sid,'FUNDING:'||at0,at0,jsonb_build_object('cash',flow,'quantity',p.remaining)) on conflict do nothing;
 if found then
 update paper_positions set funding_usd=funding_usd+flow where signal_id=sid;
 update paper_config set balance=balance+flow where run_id=p.run_id;
 end if;
end $$;
create function price_step(sid text,at0 bigint,price numeric,gap_open boolean,timeout0 boolean default false) returns void language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare p paper_positions;slip0 numeric;target numeric;
begin
 select * into p from paper_positions where signal_id=sid and status='OPEN';
 if not found then return;end if;
 select slip into slip0 from paper_config where run_id=p.run_id;
 if timeout0 then perform cash_exit(sid,'TIMEOUT',at0,price*(1-p.side*slip0));return;end if;
 if p.side*(price-p.sl)<=0 then
 perform cash_exit(sid,'STOP',at0,(case when gap_open then price else p.sl end)*(1-p.side*slip0));return;
 end if;
 for i in p.next_tp..3 loop
 target:=(p.source->>('tp'||i))::numeric;
 exit when p.side*(price-target)<0;
 perform cash_exit(sid,'TP'||i,at0,target);
 end loop;
end $$;
-- Each aggregate is [time, price, quantity, aggId, firstTradeId, lastTradeId].
create function proved(bar paper_candles,rows0 jsonb) returns boolean language plpgsql immutable as $$
declare x jsonb; prev_t bigint; prev_id bigint;last_id bigint; price numeric; qty numeric:=0; hi numeric;lo numeric; first0 numeric;
begin
 if rows0 is null or jsonb_array_length(rows0) not between 1 and 999 then return false;end if;
 for x in select value from jsonb_array_elements(rows0) loop
 if ((x->>0)::bigint between bar.open_time and bar.open_time+59999 and (x->>1)::numeric>0 and (x->>2)::numeric>0 and (x->>3)::bigint>=0 and (x->>4)::bigint between 0 and (x->>5)::bigint) is not true then return false;end if;
 if prev_t is not null and ((x->>0)::bigint<prev_t or (x->>3)::bigint<>prev_id+1 or (x->>4)::bigint<>last_id+1) then return false;end if;
 prev_t:=(x->>0)::bigint;prev_id:=(x->>3)::bigint;last_id:=(x->>5)::bigint;price:=(x->>1)::numeric;qty:=qty+(x->>2)::numeric;
 first0:=coalesce(first0,price);hi:=greatest(hi,price);lo:=least(lo,price);
 end loop;
 return (row(first0,hi,lo,price,qty)=row(bar.o,bar.h,bar.l,bar.c,bar.v)) is true;
exception when others then return false;
end $$;

create function settle_minute(sid text,t bigint) returns void language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare p paper_positions; bar paper_candles; target numeric; adverse numeric; good numeric; deadline bigint; new0 boolean; hit boolean;
 need boolean; ticks jsonb; evt record; funded boolean; entry_at bigint; stop_hit boolean; tp_hit boolean; is_open boolean;
begin
 select * into strict p from paper_positions where signal_id=sid;
 select * into strict bar from paper_candles where feed='MONITOR' and market=p.market and symbol=p.symbol and tf='1m' and kind='trade' and open_time=t;
 new0:=p.entry_lo=t;deadline:=p.model_entry_ms+259200000;
 target:=(p.source->>('tp'||p.next_tp))::numeric;
 good:=case p.side when 1 then bar.h else bar.l end;adverse:=case p.side when 1 then bar.l else bar.h end;
 stop_hit:=p.side*(adverse-p.sl)<=0;tp_hit:=p.side*(good-target)>=0;
 select exists(select from paper_funding where feed='MONITOR' and symbol=p.symbol and market=p.market and at_ms>=t and at_ms<t+60000) into funded;
 need:=new0 and (stop_hit or tp_hit or to_timestamp((t+60000)/1000)>p.entry_expires_at or funded)
 or (deadline>t and deadline<t+60000)
 or (funded and (stop_hit or tp_hit or deadline<=t));
 if not new0 and not need then
 perform price_step(sid,t,bar.o,true,deadline<=t);
 select * into p from paper_positions where signal_id=sid;
 if p.status='CLOSED' then return;end if;
 target:=(p.source->>('tp'||p.next_tp))::numeric;
 tp_hit:=p.side*(good-target)>=0;
 need:=stop_hit and tp_hit;
 end if;
 if not need then
 if stop_hit then perform price_step(sid,t+59999,adverse,false);
 elsif tp_hit then perform price_step(sid,t+59999,good,false);end if;
 for evt in select at_ms from paper_funding where feed='MONITOR' and market=p.market and symbol=p.symbol and at_ms>=t and at_ms<t+60000 order by at_ms loop
 perform funding_cash(sid,evt.at_ms);
 end loop;
 return;
 end if;
 select rows0 into ticks from trade_proof where feed='MONITOR' and symbol=p.symbol and lo=t;
 if not proved(bar,ticks) then raise exception using errcode='P6001',message='NEED_TRADES';end if;
 is_open:=not new0;
 for evt in
 with stream as (select (x->>0)::bigint tm,(x->>1)::numeric price,i from jsonb_array_elements(ticks) with ordinality f(x,i)
 union all select at_ms,null::numeric,0 from paper_funding where feed='MONITOR' and symbol=p.symbol and market=p.market and at_ms>=t and at_ms<t+60000)
 select * from stream order by tm,i
 loop
 if evt.i=0 then
 if exists(select from jsonb_array_elements(ticks) x where (x->>0)::bigint=evt.tm) then raise exception using errcode='P6001',message='FUNDING_TIE';end if;
 if is_open then perform funding_cash(sid,evt.tm);end if;
 elsif not is_open then
 if evt.price=p.e and to_timestamp(evt.tm/1000.0)<p.entry_expires_at then
 is_open:=true;entry_at:=evt.tm;
 update paper_positions set model_entry_ms=entry_at where signal_id=sid;
 update paper_position_events set at_ms=entry_at,detail=detail||'{"exact":true}' where signal_id=sid and event_key='OPENED';
 end if;
 else
 perform price_step(sid,evt.tm,evt.price,evt.i=1,evt.tm>=deadline);
 exit when exists(select from paper_positions where signal_id=sid and status='CLOSED');
 end if;
 end loop;
 if not is_open then raise exception using errcode='P6001',message='NO_PROVEN_ENTRY';end if;
end $$;

create or replace function advance_portfolio(rid text,finish bigint) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare p paper_positions; cfg paper_config; t0 bigint; t bigint; bar paper_candles; mark0 numeric; blocking text; issue text; gap bigint; u unresolved; sid text; m numeric; why text; limit0 bigint;
begin
 if not pg_try_advisory_xact_lock(hashtextextended('b5:'||rid,0)) then return '{"status":"SKIPPED_LOCKED"}';end if;
 select * into strict cfg from paper_config where run_id=rid for update;
 if cfg.paused is not null or not cfg.enabled then return jsonb_build_object('status','PAUSED','reason',coalesce(cfg.paused,'DISABLED'));end if;
 select min(cursor_ms) into t0 from paper_positions where run_id=rid and status in ('QUEUED','PENDING','OPEN','AMBIGUOUS') and available_at is not null;
 if t0 is null then return '{"status":"EMPTY"}';end if;
 if t0<cfg.cursor_ms then update paper_config set paused='REPLAY_REQUIRED' where run_id=rid;return '{"status":"REPLAY_REQUIRED"}';end if;
 t:=t0;
 select * into u from unresolved where run_id=rid;
 if found then
 if u.reason<>'NEED_TRADES' or not exists(select from trade_proof where feed='MONITOR' and lo=u.lo and symbol=(select symbol from paper_positions where signal_id=u.signal_id)) then
 return jsonb_build_object('status','AMBIGUOUS','blocked',u.signal_id,'cursor',u.lo,'reason',u.reason);
 end if;
 update paper_positions set status=u.prior,reason=null where signal_id=u.signal_id;
 delete from unresolved where run_id=rid;
 end if;
 if t>=finish then return jsonb_build_object('status','OK','cursor',t);end if;
 if cfg.cursor_ms is null then perform take_equity(rid,t);
 else
 for limit0 in select generate_series((cfg.cursor_ms/3600000+1)*3600000,t,3600000::bigint) loop perform take_equity(rid,limit0);end loop;
 end if;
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
 begin
 for p in select * from paper_positions where run_id=rid and status in ('PENDING','OPEN') order by priority,symbol,signal_id loop
 sid:=p.signal_id;
 select * into bar from paper_candles where feed='MONITOR' and market=p.market and symbol=p.symbol and tf='1m' and kind='trade' and open_time=t;
 select c into m from paper_candles where feed='MONITOR' and market=p.market and symbol=p.symbol and tf='1m' and kind='mark' and open_time=t;
 if bar.o is null or m is null or not exists(select from funding_windows where feed='MONITOR' and symbol=p.symbol and lo<=t and hi>=t+60000)
 or (p.status='OPEN' and not exists(select from paper_candles where feed='MONITOR' and market=p.market and symbol=p.symbol and tf='1m' and kind='mark' and open_time=t-60000)) then
 raise exception using errcode='P6002',message='MARK_TRADE_OR_FUNDING_GAP';
 end if;
 if p.status='OPEN' and exists(select from paper_candles z where z.feed='MONITOR' and z.market=p.market and z.kind='mark' and z.tf='1m' and z.symbol=p.symbol and z.open_time=t and p.side*p.remaining*((case p.side when 1 then z.l else z.h end)-p.x)+p.margin<=0) then raise exception using errcode='P6001',message='LIQUIDATION_UNVERIFIED';end if;
 if p.status='PENDING' then
 if p.e between bar.l and bar.h then
 if to_timestamp((t+60000)/1000)>p.entry_expires_at and exists(select from trade_proof f where f.feed='MONITOR' and f.symbol=p.symbol and f.lo=t and proved(bar,f.rows0) and not exists(select from jsonb_array_elements(f.rows0) x where (x->>1)::numeric=p.e and to_timestamp((x->>0)::numeric/1000)<p.entry_expires_at)) then
 update paper_positions set status='EXPIRED',reason='NO_TOUCH',cursor_ms=t+60000,data_status='OK' where signal_id=sid;
 insert into paper_position_events values(sid,'EXPIRED',ms(p.entry_expires_at),'{}');
 else perform paper_open_position(sid,t);end if;
 elsif to_timestamp((t+60000)/1000)>=p.entry_expires_at then
 update paper_positions set status='EXPIRED',reason='NO_TOUCH',cursor_ms=t+60000,data_status='OK' where signal_id=sid;
 insert into paper_position_events values(sid,'EXPIRED',ms(p.entry_expires_at),'{}');
 end if;
 end if;
 end loop;
 -- No release of exposure or margin before all same-minute entries were sized.
 for p in select * from paper_positions where run_id=rid and status='OPEN' order by priority,symbol,signal_id loop
 sid:=p.signal_id;
 perform settle_minute(sid,t);
 end loop;
 update paper_positions set cursor_ms=t+60000,data_status='OK' where run_id=rid and status='CLOSED' and closed_ms>=t;
 if (t+60000)%3600000=0 then perform take_equity(rid,t+60000);end if;
 exception when sqlstate 'P6001' then
 issue:='AMBIGUOUS';blocking:=sid;why:=sqlerrm;
 insert into unresolved select rid,sid,t,status,why,array['ENTRY_OR_EXPIRY','STOP_FIRST','TARGET_FIRST','FUNDING_BEFORE_OR_AFTER'] from paper_positions where signal_id=sid;
 update paper_positions set status='AMBIGUOUS',reason=why where signal_id=sid;
 insert into paper_position_events values(sid,'AMBIGUOUS',t,jsonb_build_object('reason',why,'end_ms',t+60000)) on conflict do nothing;
 exit timeline;
 when sqlstate 'P6002' then
 issue:='DATA_GAP';blocking:=sid;gap:=t;why:=sqlerrm;
 update paper_positions set data_status='DATA_GAP' where signal_id=sid;
 insert into paper_position_events values(sid,'DATA_GAP:'||t,t,'{}') on conflict do nothing;
 exit timeline;
 end;
 t:=t+60000;
 end loop;
 update paper_positions set cursor_ms=t,data_status=case when signal_id=blocking and issue='DATA_GAP' then 'DATA_GAP' else 'OK' end where run_id=rid and status in ('PENDING','OPEN','AMBIGUOUS');
 update paper_config set cursor_ms=greatest(cursor_ms,t) where run_id=rid;
 return jsonb_build_object('status',coalesce(issue,'OK'),'cursor',t,'gap',gap,'blocked',blocking,'reason',why,
 'counts',(select jsonb_object_agg(status,n) from (select status,count(*) n from paper_positions where run_id=rid group by status) z));
end $$;
-- Owner-only replay into a new run, never overwrite the live history.
create function paper_recompute_position(src text,dst text,cut bigint,finish bigint) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
declare c paper_config; z paper_positions; ans jsonb; mismatch boolean;
begin
 if src=dst or dst !~ '^review_[a-z0-9_]{1,40}$' or cut>finish or finish%60000<>0 then raise exception 'REPLAY_PARAMETERS';end if;
 if not pg_try_advisory_xact_lock(hashtextextended('b5:'||src,0)) then return '{"status":"SKIPPED_LOCKED"}';end if;
 select * into strict c from paper_config where run_id=src for update;
 c.run_id:=dst;c.balance:=c.initial_capital;c.cursor_ms:=null;c.paused:=null;
 insert into paper_config select c.*;
 for z in select (jsonb_populate_record(null::paper_positions,o.initial_state)).* from run_origin o where initial_state->>'run_id'=src and (initial_state->>'first_ms')::bigint<finish
 loop
 z.run_id:=dst;z.signal_id:=dst||'/'||z.signal_id;
 insert into paper_positions select z.*;
 end loop;
 ans:=advance_portfolio(dst,finish);
 with ev as (
 select p.run_id,p.scan_cycle_id,p.symbol,e.event_key,e.at_ms,e.detail from paper_position_events e join paper_positions p using(signal_id)
 where p.run_id in(src,dst) and e.at_ms<cut and e.event_key not like 'DATA_GAP:%' and e.event_key<>'AMBIGUOUS'
 ), diffs as (select scan_cycle_id,symbol,event_key,at_ms,detail from ev group by 1,2,3,4,5 having count(distinct run_id)<>2)
 select exists(select from diffs) or exists(select from paper_equity where run_id in (src,dst) and as_of<cut group by as_of,balance,equity,margin,free having count(*)<>2) into mismatch;
 update paper_config set paused=case when mismatch then 'PREFIX_MISMATCH' else 'REVIEW_ONLY' end where run_id=dst;
 return ans||jsonb_build_object('run_id',dst,'prefix_matches',not mismatch);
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
 tasks:=tasks||coalesce((select jsonb_agg(jsonb_build_object('symbol',p.symbol,'kind','agg','lo',u.lo,'hi',u.lo+60000)) from unresolved u join paper_positions p using(signal_id) where u.run_id='b4' and u.reason='NEED_TRADES'),'[]');
 end if;
 update paper_monitor_runs set targets=tasks where id=jid;
 return jsonb_build_object('job',jid,'targets',tasks,'until_ms',finish,'probe',probe_mode);
end $$;

create or replace function paper_ingest_candles(p jsonb) returns jsonb language plpgsql set search_path=crypto_b5,pg_catalog as $$
<<page6>>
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
 if k='agg' then
 if not exists(select from paper_candles z where z.feed=scope0 and z.market='USDM' and z.kind='trade' and z.tf='1m' and z.symbol=sym and z.open_time=lo and proved(z,rows0)) then
 err:='UNPROVEN_TRADES';bad:=lo;
 else
 insert into trade_proof(feed,symbol,lo,rows0) values(scope0,sym,lo,rows0) on conflict do nothing;
 if found then n:=jsonb_array_length(rows0);elsif not exists(select from trade_proof z where z.feed=scope0 and z.symbol=sym and z.lo=page6.lo and z.rows0=page6.rows0) then raise exception 'CONFLICT';end if;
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
 select jsonb_agg(jsonb_build_object('symbol','BTCUSDT','kind',k,'lo',t,'hi',t+60000) order by i) into tasks from unnest(array['trade','mark','funding','agg']) with ordinality q(k,i);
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
