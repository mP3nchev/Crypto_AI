-- Loaded by replay.cjs. Only on the disposable local clone, in a rolled-back transaction.
set local search_path=crypto_b5,pg_catalog;
set local timezone='UTC';
do $$begin
 if current_database() !~ '^b8_test[0-9_]*$' or (inet_server_addr() not in ('127.0.0.1','::1') and not (inet_server_addr() <<= '172.16.0.0/12'::inet and inet_client_addr() <<= '172.16.0.0/12'::inet))
 or exists(select from paper_positions) or exists(select from paper_candles) or exists(select from paper_funding)
 or exists(select from funding_windows) or exists(select from trade_proof) then raise exception 'NONEMPTY_OR_REMOTE';end if;
end$$;
insert into paper_config(run_id,slip,version) select j->>'id',(j->>'slip')::numeric,'B6.1' from pg_temp.input;
insert into paper_candles(symbol,kind,open_time,o,h,l,c,v,quote_volume,source)
select x->>0,x->>1,(x->>2)::bigint,(x->>3)::numeric,(x->>4)::numeric,(x->>5)::numeric,(x->>6)::numeric,(x->>7)::numeric,(x->>8)::numeric,'B8'
from pg_temp.dataset where kind='bars';
insert into funding_windows select 'MONITOR',x->>0,(x->>1)::bigint,(x->>2)::bigint from pg_temp.dataset where kind='windows';
insert into paper_funding(symbol,at_ms,rate,mark,source)
select x->>0,(x->>1)::bigint,(x->>2)::numeric,(x->>3)::numeric,'B8' from pg_temp.dataset where kind='funding';
insert into trade_proof(feed,symbol,lo,rows0) select 'MONITOR',x->>0,(x->>1)::bigint,x->2 from pg_temp.dataset where kind='proofs';
-- The live FIX-only trigger stays intact. Initialise the B6 replay record for each isolated arm.
insert into paper_positions(signal_id,run_id,scan_cycle_id,symbol,source,status,reason,boundary_ms,side,e,sl,tp1,step_size,min_qty,min_notional,version,config_version,priority,available_at,entry_expires_at,first_ms,cursor_ms)
select rid||'/'||(p->>'scan_cycle_id')||':'||(p->>'symbol'),rid,p->>'scan_cycle_id',p->>'symbol',p,'QUEUED',null,(x->>'T')::bigint,
case p->>'signal_direction' when 'LONG' then 1 when 'SHORT' then -1 end,(p->>'entry_price')::numeric,(p->>'stop_loss')::numeric,(p->>'tp1')::numeric,
(x->>'step')::numeric,(x->>'min')::numeric,(x->>'notional')::numeric,arm,p->>'config_version',(p->>'final_rank')::int,
ts,ts+interval '2 hours',ceil(extract(epoch from ts)/60)::bigint*60000,ceil(extract(epoch from ts)/60)::bigint*60000
from (select j->>'id' rid,j->>'arm' arm,x,x->'p' p,to_timestamp((x->>'available')::numeric/1000) ts from pg_temp.input,pg_temp.dataset where kind='signals' and not (j->>'parity')::boolean) z;
-- A parity test routes the very same FIX packets via the live B4/B5 triggers.
do $$declare rec record;begin
 if (select (j->>'parity')::boolean from pg_temp.input) then
  for rec in select x#>>'{p,scan_cycle_id}' cycle,(x->>'T')::bigint t,min((x->>'available')::bigint) at_ms,
    jsonb_agg(jsonb_build_object('symbol',x->>'symbol','stepSize',x->'step','minQty',x->'min','minNotional',x->'notional')) selection,
    count(*) n from pg_temp.dataset where kind='signals' group by 1,2 order by 2 loop
   insert into crypto_b4.scan_cycles(scan_cycle_id,t,selection,metrics,run_id)
   values(rec.cycle,rec.t,rec.selection,jsonb_build_object('confirmed',rec.n),'b4');
   insert into crypto_b4.telegram_signals(scan_cycle_id,symbol,decision_at,payload)
   select rec.cycle,x->>'symbol',to_timestamp(rec.t/1000),x->'p' from pg_temp.dataset where kind='signals' and x#>>'{p,scan_cycle_id}'=rec.cycle;
   update crypto_b4.scan_cycles set available_at=to_timestamp(rec.at_ms::numeric/1000),status='OK' where scan_cycle_id=rec.cycle;
  end loop;
  update pg_temp.input set j=jsonb_set(j,'{id}',to_jsonb('b4'::text));
 end if;
end$$;
create index b8_active on paper_positions(run_id,status,first_ms) where status in ('QUEUED','OPEN','PENDING','AMBIGUOUS');
analyze paper_positions;
analyze paper_candles;
-- Jump across idle gaps via B6's own cursor. No alternate execution logic.
create function pg_temp.replay8(rid text,finish bigint) returns jsonb language plpgsql as $$
declare t bigint; prev bigint; a jsonb:='{"status":"EMPTY"}';
begin
 loop
 select min(cursor_ms) into t from paper_positions where run_id=rid and status in ('QUEUED','OPEN','PENDING','AMBIGUOUS');
 exit when t is null or t>=finish;
 if prev>=t then raise exception 'CURSOR_STALLED';end if;
 prev:=t;
 a:=advance_portfolio(rid,least(finish,t+300000));
 exit when a->>'status'<>'OK';
 end loop;
 return a;
end $$;
select pg_temp.replay8(j->>'id',(j->>'finish')::bigint) from pg_temp.input;
select jsonb_build_object('positions',coalesce((select jsonb_agg(jsonb_build_object('symbol',symbol,'T',boundary_ms,'side',side,'regime',source->>'market_condition','score',source->'total_score',
'status',status,'reason',reason,'entry',model_entry_ms,'qty',qty,'pnl',pnl,'R',net_r,'review',book_review,'closed',closed_ms,'fees',entry_fee+exit_fees,'funding',funding_usd) order by signal_id) from paper_positions),'[]'),
'events',coalesce((select jsonb_agg(jsonb_build_array(at_ms,event_key,symbol,detail) order by at_ms,event_key,symbol) from paper_position_events join paper_positions using(signal_id)),'[]'),
'equity',coalesce((select jsonb_agg(jsonb_build_array(as_of,equity) order by as_of) from paper_equity),'[]'));
rollback;
