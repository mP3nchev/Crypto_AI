-- C, controlled scenarios for T3 and T4, with the engine of the main portfolio. Each runs in its own account and with its own symbols; prices are
-- steps around an entry of 100, stop 99, targets 101, 101.5 and 102, and the mirror of them for SHORT. db/baseline is not changed.
\set ON_ERROR_STOP on
create schema c;
create table c.want(rid text primary key,want text,pnl numeric);
create function c.t0() returns bigint language sql immutable as 'select 1797523380000::bigint'; -- 16:03 UTC, the first minute of the signals
-- One symbol: steps [[minute, open, high, low, close], ...]; between them the last close. `skip` minutes have no mark price.
create function c.market(sym text,side int,steps jsonb,minutes int,funding int[] default '{}',proof jsonb default '{}',skip int default -1,mark_high numeric default null) returns void language plpgsql as $$
declare m int; s jsonb; p numeric:=100; o numeric; h numeric; l numeric; k numeric; f int; z record; q numeric;
begin
 for m in -1..minutes loop
 select value into s from jsonb_array_elements(steps) where (value->>0)::int=m;
 if found then o:=(s->>1)::numeric;h:=(s->>2)::numeric;l:=(s->>3)::numeric;k:=(s->>4)::numeric;p:=k;else o:=p;h:=p;l:=p;k:=p;end if;
 if side<0 then o:=200-o;k:=200-k;q:=200-l;l:=200-h;h:=q;end if;
 q:=1;if proof ? m::text then select sum((v->>1)::numeric) into q from jsonb_array_elements(proof->m::text) v;end if;
 insert into crypto_b5.paper_candles(symbol,kind,open_time,o,h,l,c,v,quote_volume,source) values(sym,'trade',c.t0()+m*60000,o,h,l,k,q,k,'test');
 if m<>skip then insert into crypto_b5.paper_candles(symbol,kind,open_time,o,h,l,c,v,quote_volume,source) values(sym,'mark',c.t0()+m*60000,o,greatest(h,case when m=20 then mark_high end),l,k,0,0,'test');end if;
 end loop;
 insert into crypto_b5.funding_windows(feed,symbol,lo,hi) values('MONITOR',sym,c.t0()-60000,c.t0()+(minutes+1)*60000);
 foreach f in array funding loop insert into crypto_b5.paper_funding(symbol,at_ms,rate,mark,source) values(sym,c.t0()+f*60000+30000,0.0001,100,'test');end loop;
 for z in select key::int m0,value v from jsonb_each(proof) loop -- [second, quantity, price]
 insert into crypto_b5.trade_proof(feed,symbol,lo,rows0) select 'MONITOR',sym,c.t0()+z.m0*60000,jsonb_agg(jsonb_build_array(c.t0()+z.m0*60000+(x->>0)::int*1000,case side when 1 then (x->>2)::numeric else 200-(x->>2)::numeric end,(x->>1)::numeric,i,i,i) order by i) from jsonb_array_elements(z.v) with ordinality y(x,i);
 end loop;
end$$;
create function c.signal(rid text,sym text,side int,n int default 1,change jsonb default '{}') returns void language plpgsql as $$
declare p jsonb; r crypto_b5.paper_positions;
begin
 p:=jsonb_build_object('signal_id',rid||':'||sym||':'||n,'run_id',rid,'scan_cycle_id','test:'||n,'symbol',sym,'market','USDM','exchange','binancefutures','version','FIX','config_version','B3.1','priority',n,'side',side,'e',100,'sl',100-side,'tp1',100+side,'step_size',0.001,'min_qty',0.001,'min_notional',5,
 'source',jsonb_build_object('tp1',100+side,'tp2',100+side*1.5,'tp3',100+side*2,'tp1_allocation',40,'tp2_allocation',40,'tp3_allocation',20,'score_snapshot','{"book":{"askQty":50,"bidQty":50,"review":false}}'::jsonb),
 'boundary_ms',c.t0()-180000,'available_at',to_timestamp((c.t0()-10000)/1000.0),'entry_expires_at',to_timestamp((c.t0()-10000)/1000.0+7200),'first_ms',c.t0(),'cursor_ms',c.t0(),'status','QUEUED','data_status','OK','gross',0,'exit_fees',0,'funding_usd',0,'other_costs',0,'next_tp',1)||change;
 r:=jsonb_populate_record(null::crypto_b5.paper_positions,p); insert into crypto_b5.paper_positions select r.*;
end$$;
create function c.run(name text,side int,want text,steps jsonb,minutes int default 60,funding int[] default '{}',proof jsonb default '{}',skip int default -1,mark_high numeric default null,config jsonb default '{}',change jsonb default '{}',more int default 0,pnl numeric default null) returns void language plpgsql as $$
declare rid text:=name||case side when 1 then ' LONG' else ' SHORT' end; sym text:='C'||(select count(*) from c.want)||'USDT'; k crypto_b5.paper_config; i int;
begin
 select * into strict k from crypto_b5.paper_config where run_id='b4'; k.run_id:=rid;k.balance:=1000;k.initial_capital:=1000;k.cursor_ms:=null;k.paused:=null;k.enabled:=true; k:=jsonb_populate_record(k,config); insert into crypto_b5.paper_config select k.*;
 perform c.market(sym,side,steps,minutes,funding,proof,skip,mark_high); perform c.signal(rid,sym,side,1,change);
 for i in 1..more loop perform c.market('X'||i||sym,side,steps,minutes,funding); perform c.signal(rid,'X'||i||sym,side,i+1,change);end loop;
 if want='BUSY_SYMBOL' then perform c.signal(rid,sym,side,2);end if;
 insert into c.want values(rid,want,pnl); perform crypto_b5.advance_portfolio(rid,c.t0()+(minutes+1)*60000);
end$$;
select c.run('stop',s,'STOP','[[10,100,100,98.9,98.9]]',pnl=>case s when 1 then -2.498900218425 else -2.4996077676 end),
 c.run('stop at a gap',s,'STOP','[[10,98,98,97.5,98]]'),
 c.run('first target, then stop',s,'STOP','[[10,100,101.05,100,101],[20,101,101,98.9,98.9]]'),
 c.run('second target, then stop',s,'STOP','[[10,100,101.05,100,101],[15,101,101.6,101,101.5],[20,101,101,98.9,98.9]]'),
 c.run('all targets one by one',s,'TP3','[[10,100,101,100,101],[20,101,101.5,101,101.5],[30,101.5,102,101.5,102]]',pnl=>case s when 1 then 2.5614315675 end),
 c.run('all targets in one minute',s,'TP3','[[10,100,103,100,103]]'),
 c.run('72 hours',s,'TIMEOUT','[[5,100,100.2,100,100.2]]',4330),
 c.run('72 hours after the first target',s,'TIMEOUT','[[10,100,101.05,100,101],[11,100.5,100.5,100.5,100.5]]',4330),
 c.run('the entry is never touched',s,'NO_TOUCH','[[-1,100.5,100.5,100.5,100.5]]',125),
 c.run('funding while open',s,'STOP','[[40,100,100,98.9,98.9]]',60,'{20}'),
 c.run('stop and target in one minute',s,'NEED_TRADES','[[10,100,101.2,98.9,100]]'),
 c.run('the trades say stop first',s,'STOP','[[10,100,101.2,98.9,100]]',60,'{}','{"10":[[1,1,100],[10,1,98.9],[20,1,101.2],[50,1,100]]}'),
 c.run('the trades say target first',s,'STOP','[[10,100,101.2,98.9,100]]',60,'{}','{"10":[[1,1,100],[10,1,101.2],[20,1,98.9],[50,1,100]]}'),
 c.run('entry and stop in the first minute',s,'STOP','[[0,100.3,100.3,98.9,99.5]]',60,'{}','{"0":[[1,1,100.3],[10,1,100],[20,1,98.9],[50,1,99.5]]}'),
 c.run('a minute without mark price',s,'DATA_GAP','[]',60,skip=>30),
 c.run('a second signal for the same symbol',s,'BUSY_SYMBOL','[]'),
 c.run('under the minimum of the exchange',s,'BELOW_MINIMUM','[]',change=>'{"min_notional":1000000}'),
 c.run('no more places',s,'OPEN_LIMIT','[]',config=>'{"max_open":1}',more=>1),
 c.run('no more risk in one direction',s,'RISK_LIMIT','[]',config=>'{"side_limit":0.0025,"per_trade":0.0025}',change=>'{"step_size":0.0000000001,"min_qty":0.0000000001,"min_notional":0}',more=>1),
 c.run('a stop on the wrong side',s,'INVALID_LOSS','[]',change=>jsonb_build_object('sl',100+s)),
 c.run('four positions share the money',s,'STOP','[[10,100,100,98.9,98.9]]',more=>3)
from unnest(array[1,-1]) s;
select c.run('the mark price doubles',-1,'LIQUIDATION_UNVERIFIED','[]',mark_high=>250);
