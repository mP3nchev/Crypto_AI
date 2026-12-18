-- Independent PAPER engine snapshot. No triggers or writes on the measured run.
create schema crypto_skip;
revoke all on schema crypto_skip from public,anon,authenticated;
do $$declare t text; src text;begin
 foreach t in array array['paper_config','paper_positions','paper_position_events','paper_equity','unresolved','paper_candles','funding_windows','paper_funding','trade_proof','proof_parts','paper_monitor_runs','receipts'] loop
 execute format('create table crypto_skip.%I (like crypto_b5.%I including all)',t,t);
 execute format('alter table crypto_skip.%I enable row level security',t);
 end loop;
 for src in select pg_get_functiondef(oid) from pg_proc where pronamespace='crypto_b5'::regnamespace and proname in ('ms','proved','cash_exit','funding_cash','price_step','take_equity','paper_open_position','settle_minute','advance_portfolio','paper_ingest_candles') loop
 execute replace(src,'crypto_b5','crypto_skip');
 end loop;
 if (select count(*) from pg_proc where pronamespace='crypto_skip'::regnamespace)<>10 then raise exception 'ENGINE_DRIFT';end if;
end$$;
create function crypto_skip.plan() returns jsonb language plpgsql set search_path=crypto_skip,pg_catalog as $$
declare t bigint:=ms(clock_timestamp())/60000*60000; j uuid; tasks jsonb; x record; a paper_positions; c paper_config;
begin
 perform pg_advisory_xact_lock(810,1);
 for x in select p.signal_id,o.initial_state from crypto_b5.paper_positions p join crypto_b5.run_origin o using(signal_id)
 where p.run_id='b4' and p.status='SKIPPED' and p.available_at is not null and not exists(select from paper_positions y where y.signal_id=p.signal_id) loop
 a:=jsonb_populate_record(null::paper_positions,x.initial_state);
 if a.signal_id is distinct from x.signal_id or a.status<>'QUEUED' or a.first_ms is null then raise exception 'INVALID_ORIGIN';end if;
 a.run_id:='skip:'||x.signal_id;
 select * into strict c from crypto_b5.paper_config where run_id='b4';
 c.run_id:=a.run_id;c.enabled:=true;c.balance:=c.initial_capital;c.cursor_ms:=null;c.paused:=null;c.since_at:=a.available_at;
 insert into paper_config select c.*;
 insert into paper_positions select a.*;
 end loop;
 with needs as (
 select symbol,min(cursor_ms) lo from paper_positions where status in ('QUEUED','OPEN','PENDING','AMBIGUOUS') group by symbol
 ), pages as (
 select symbol,k,st,least(st+60000000,t) en from needs cross join unnest(array['trade','mark','funding']) k cross join lateral generate_series(lo,least(t-1,lo+59999999),60000000::bigint) st
 union all
 select distinct p.symbol,'agg',u.lo+i*5000,u.lo+(i+1)*5000 from unresolved u join paper_positions p using(signal_id) cross join generate_series(0,11) i where u.reason='NEED_TRADES'
 )
 select coalesce(jsonb_agg(jsonb_build_object('symbol',symbol,'kind',k,'lo',st,'hi',en) order by symbol,k='agg',k,st),'[]') into tasks from pages;
 insert into paper_monitor_runs(run_id,until_ms,probe,targets) values('SKIPPED',t,false,tasks) returning id into j;
 return jsonb_build_object('job',j,'targets',tasks,'until_ms',t);
end$$;
create function crypto_skip.evaluate(j uuid) returns jsonb language plpgsql set search_path=crypto_skip,pg_catalog as $$
declare job0 paper_monitor_runs; r jsonb; x record; problems int; blocked int:=0; n int:=0;
begin
 perform pg_advisory_xact_lock(810,1);
 select * into strict job0 from paper_monitor_runs where id=j for update;
 if job0.finished_at is not null then return job0.result;end if;
 select jsonb_array_length(job0.targets)-count(*) filter(where problem is null) into problems from receipts where job=j;
 for x in select run_id,cursor_ms from paper_positions where status in ('QUEUED','PENDING','OPEN','AMBIGUOUS') order by cursor_ms loop
 begin
 r:=advance_portfolio(x.run_id,least(job0.until_ms,x.cursor_ms+60000000));
 if r->>'status' not in ('OK','EMPTY') then blocked:=blocked+1;end if;
 n:=n+1;
 exception when others then
 update paper_config set paused='ERROR:'||sqlstate where run_id=x.run_id;
 blocked:=blocked+1;
 end;
 end loop;
 r:=jsonb_build_object('job',j,'status',case when blocked+problems>0 then 'PARTIAL' else 'OK' end,'checked',n,'blocked',blocked,'errors',problems,'simulation',true);
 update paper_monitor_runs set result=r,finished_at=clock_timestamp(),status=r->>'status',errors=problems where id=j;
 return r;
end$$;
create table crypto_skip.requests(job uuid,seq int,request_id bigint unique,primary key(job,seq));
alter table crypto_skip.requests enable row level security;
create function crypto_skip.start_hour() returns void language plpgsql set search_path=crypto_skip,pg_catalog as $$
declare req jsonb; target jsonb; i int:=0; url text; rid bigint; jobid uuid;
begin
 if not pg_try_advisory_xact_lock(810,1) then return;end if;
 if exists(select from paper_monitor_runs where finished_at is null and started_at>now()-interval '5 minutes') then return;end if;
 update paper_monitor_runs set status='FAILED',finished_at=clock_timestamp(),errors=1 where finished_at is null;
 req:=plan();jobid:=(req->>'job')::uuid;
 for target in select value from jsonb_array_elements(req->'targets') loop
 if target->>'symbol' not in ('BTCUSDT','ETHUSDT','SOLUSDT') then raise exception 'SCOPE';end if;
 url:='https://fapi.binance.com/fapi/v1/'||case target->>'kind' when 'trade' then 'klines?interval=1m&' when 'mark' then 'markPriceKlines?interval=1m&' when 'agg' then 'aggTrades?' when 'funding' then 'fundingRate?' end||
 'symbol='||(target->>'symbol')||'&startTime='||(target->>'lo')||'&endTime='||((target->>'hi')::bigint-1)||'&limit=1000';
 select net.http_get(url,timeout_milliseconds:=15000) into rid;
 insert into requests values(jobid,i,rid);
 i:=i+1;
 end loop;
 if i=0 then perform evaluate(jobid);end if;
end$$;
create function crypto_skip.finish_hour() returns jsonb language plpgsql set search_path=crypto_skip,pg_catalog as $$
declare j paper_monitor_runs; a record; raw jsonb; rows1 jsonb; kind0 text; payload jsonb;
begin
 if not pg_try_advisory_xact_lock(810,1) then return '{"status":"LOCKED"}';end if;
 select * into j from paper_monitor_runs where finished_at is null order by started_at limit 1 for update;
 if not found then return '{"status":"IDLE"}';end if;
 if clock_timestamp()<j.started_at+interval '90 seconds' and exists(select from requests q left join net._http_response h on h.id=q.request_id where q.job=j.id and h.id is null) then return '{"status":"WAITING"}';end if;
 for a in select q.seq,h.status_code,h.content from requests q left join net._http_response h on h.id=q.request_id where q.job=j.id order by q.seq loop
 kind0:=j.targets->a.seq->>'kind';
 payload:=jsonb_build_object('job',j.id,'seq',a.seq);
 begin
 if a.status_code is distinct from 200 or a.content is null then raise exception 'HTTP';end if;
 raw:=a.content::jsonb;
 if jsonb_typeof(raw)<>'array' then raise exception 'BODY';end if;
 if kind0 in ('trade','mark') and exists(select from jsonb_array_elements(raw) v where (v->>6)::bigint is distinct from (v->>0)::bigint+59999 or (v->>3)::numeric<=0 or (v->>2)::numeric<greatest((v->>1)::numeric,(v->>4)::numeric) or (v->>3)::numeric>least((v->>1)::numeric,(v->>4)::numeric)) then raise exception 'KLINE';end if;
 if kind0='funding' and exists(select from jsonb_array_elements(raw) v where v->>'symbol' is distinct from j.targets->a.seq->>'symbol') then raise exception 'FUNDING';end if;
 select coalesce(jsonb_agg(case kind0 when 'agg' then jsonb_build_array(v->'T',v->'p',v->'q',v->'a',v->'f',v->'l')
 when 'funding' then jsonb_build_array(v->'fundingTime',v->'fundingRate',v->'markPrice')
 else jsonb_build_array(v->0,v->1,v->2,v->3,v->4,v->5,v->7) end order by i),'[]') into rows1 from jsonb_array_elements(raw) with ordinality u(v,i);
 perform paper_ingest_candles(payload||jsonb_build_object('rows',rows1));
 exception when others then perform paper_ingest_candles(payload||'{"problem":"INVALID_RESPONSE","rows":[]}');end;
 end loop;
 return evaluate(j.id);
end$$;
create function public.crypto_skip_report() returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not exists(select from crypto_b7.reader r join auth.users u on u.id=r.user_id where r.user_id=auth.uid() and u.email_confirmed_at is not null) then raise exception 'DENIED' using errcode='42501';end if;
 return jsonb_build_object('last',(select max(finished_at) from crypto_skip.paper_monitor_runs),'rows',coalesce((
 select jsonb_agg(jsonb_build_object('id',p.signal_id,'symbol',p.symbol,'side',p.side,'time',p.available_at,'original',p.reason,
 'status',case when cfg.paused is not null then 'ERROR' when s.data_status='DATA_GAP' then 'DATA_GAP' else coalesce(s.status,'WAITING') end,
 'reason',coalesce(cfg.paused,s.reason),'e',p.e,'sl',p.sl,'tp1',p.tp1,'tp2',p.source->'tp2','tp3',p.source->'tp3',
 'pnl',s.pnl,'gross',s.gross,'r',s.net_r,'entered',s.model_entry_ms,'closed',s.closed_ms,'cursor',s.cursor_ms,
 'hits', (select count(*) from crypto_skip.paper_position_events ev where ev.signal_id=p.signal_id and event_key in ('TP1','TP2','TP3')))
 order by p.available_at desc,p.symbol) from crypto_b5.paper_positions p left join crypto_skip.paper_positions s using(signal_id)
 left join crypto_skip.paper_config cfg on cfg.run_id=s.run_id where p.run_id='b4' and p.status='SKIPPED'),'[]'::jsonb));
end$$;
revoke all on all tables in schema crypto_skip from public,anon,authenticated;
revoke all on all functions in schema crypto_skip from public,anon,authenticated;
revoke all on function public.crypto_skip_report() from public,anon,authenticated;

grant execute on function public.crypto_skip_report() to authenticated;
notify pgrst,'reload schema';
