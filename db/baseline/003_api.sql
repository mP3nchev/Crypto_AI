-- The only entry points of the application. SECURITY DEFINER with an empty search_path: the caller needs no right on any table or engine function.
-- No trading logic here. Results and errors are those of the functions that the public RPC of the old system called.
create schema api;

-- Was public.crypto_b2_control(p). The header token is replaced by the bearer token of the API and by the database role.
create function api.control(body jsonb) returns jsonb language plpgsql security definer set search_path='' set timezone='UTC' as $$
begin
 return crypto_b2.dispatch(body->'p');
end$$;

-- Was public.crypto_b4_receipts(cycle_key).
create function api.receipts(cycle_key text) returns jsonb language sql stable security definer set search_path='' set timezone='UTC' as $$
 select crypto_b2.dispatch(jsonb_build_object('op','receipts','scan_cycle_id',cycle_key))
$$;

-- Was public.crypto_b7_report. The login check moves to the session of the API.
create function api.report(p_run text default 'b4',p_version text default null,p_symbol text default null,p_direction text default null,p_from date default null,p_to date default null,p_tz text default 'Europe/Sofia',p_group text default 'symbol',p_page integer default 0,p_detail text default null)
returns jsonb language plpgsql stable security definer set search_path='' set timezone='UTC' as $$
begin
 return crypto_b7.report(p_run,p_version,p_symbol,p_direction,p_from,p_to,p_tz,p_group,p_page,p_detail);
end$$;

-- Was public.crypto_skip_report. Same query.
create function api.skip_report() returns jsonb language plpgsql stable security definer set search_path='' set timezone='UTC' as $$
begin
 return jsonb_build_object('last',(select max(finished_at) from crypto_skip.paper_monitor_runs),'rows',coalesce((
 select jsonb_agg(jsonb_build_object('id',p.signal_id,'symbol',p.symbol,'side',p.side,'time',p.available_at,'original',p.reason,
 'status',case when cfg.paused is not null then 'ERROR' when s.data_status='DATA_GAP' then 'DATA_GAP' else coalesce(s.status,'WAITING') end,
 'reason',coalesce(cfg.paused,s.reason),'e',p.e,'sl',p.sl,'tp1',p.tp1,'tp2',p.source->'tp2','tp3',p.source->'tp3',
 'pnl',s.pnl,'gross',s.gross,'r',s.net_r,'entered',s.model_entry_ms,'closed',s.closed_ms,'cursor',s.cursor_ms,
 'hits', (select count(*) from crypto_skip.paper_position_events ev where ev.signal_id=p.signal_id and event_key in ('TP1','TP2','TP3')))
 order by p.available_at desc,p.symbol) from crypto_b5.paper_positions p left join crypto_skip.paper_positions s using(signal_id)
 left join crypto_skip.paper_config cfg on cfg.run_id=s.run_id where p.run_id='b4' and p.status='SKIPPED'),'[]'::jsonb));
end$$;

create function api.period() returns jsonb language plpgsql stable security definer set search_path='' set timezone='UTC' as $$
declare p ops.period; t timestamptz:=clock_timestamp();
begin
 select * into p from ops.period;
 if not found then raise exception 'PERIOD_MISSING';end if;
 return jsonb_build_object('name',p.name,'warmup_from',p.warmup_from,'starts_at',p.starts_at,'scan_end',p.scan_end,'drain_end',p.drain_end,'now',t,
 'scan_allowed',t>=p.starts_at and t<p.scan_end,'monitor_allowed',t>=p.warmup_from and t<p.drain_end);
end$$;

-- SKIPPED, first half: was crypto_skip.start_hour. Returns what to fetch; the caller fetches it outside any transaction.
create function api.skip_begin(slot timestamptz) returns jsonb language plpgsql security definer set search_path='' set timezone='UTC' as $$
declare t timestamptz:=clock_timestamp(); due timestamptz:=date_trunc('hour',t-interval '10 minutes','UTC')+interval '10 minutes'; j crypto_skip.paper_monitor_runs; req jsonb;
begin
 if slot is null or abs(extract(epoch from slot-due))>1 or t>=due+interval '15 minutes' then return '{"status":"OUTSIDE_SLOT"}';end if;
 if not pg_try_advisory_xact_lock(810,1) then return '{"status":"LOCKED"}';end if;
 select * into j from crypto_skip.paper_monitor_runs where finished_at is null and started_at>now()-interval '5 minutes' order by started_at limit 1;
 if found then return jsonb_build_object('status','IN_PROGRESS','job',j.id);end if;
 -- An abandoned job has written nothing: finishing is one transaction. The next plan starts from the same cursor.
 update crypto_skip.paper_monitor_runs set status='FAILED',finished_at=clock_timestamp(),errors=1 where finished_at is null;
 select * into j from crypto_skip.paper_monitor_runs where run_id='SKIPPED' and scheduled_for=due;
 if found then return jsonb_build_object('status','DUPLICATE_SLOT','job',j.id,'job_status',j.status);end if;
 req:=crypto_skip.plan();
 if exists(select from jsonb_array_elements(req->'targets') v where v->>'symbol' is null or v->>'symbol' not in ('BTCUSDT','ETHUSDT','SOLUSDT')) then raise exception 'SCOPE';end if;
 update crypto_skip.paper_monitor_runs set scheduled_for=due where id=(req->>'job')::uuid;
 return req||jsonb_build_object('status','PLANNED','scheduled_for',due);
end$$;

-- SKIPPED, second half: was crypto_skip.finish_hour. body = {"job":uuid,"pages":[{"seq":int,"status":int,"body":"raw text"}]}.
-- seq is the position in the targets of skip_begin. All pages and the evaluation are one transaction.
create function api.skip_finish(body jsonb) returns jsonb language plpgsql security definer set search_path='' set timezone='UTC' as $$
declare j crypto_skip.paper_monitor_runs; a record; raw jsonb; rows1 jsonb; kind0 text; payload jsonb; pages jsonb:=body->'pages';
begin
 if jsonb_typeof(pages) is distinct from 'array' or body->>'job' is null then raise exception 'BAD_REQUEST';end if;
 if not pg_try_advisory_xact_lock(810,1) then return '{"status":"LOCKED"}';end if;
 select * into j from crypto_skip.paper_monitor_runs where id=(body->>'job')::uuid for update;
 if not found then raise exception 'UNKNOWN_JOB';end if;
 -- A repeated call gets the recorded result. Its pages are not compared and nothing is written.
 if j.finished_at is not null then return coalesce(j.result,jsonb_build_object('job',j.id,'status',j.status));end if;
 -- A page that was never asked for is an error of the caller: nothing is written and the same call can be sent again.
 if exists(select from jsonb_array_elements(pages) v where (jsonb_typeof(v->'seq')='number' and v->>'seq' ~ '^[0-9]{1,6}$' and (v->>'seq')::int<jsonb_array_length(j.targets)) is not true) then raise exception 'INVALID_PAGE';end if;
 -- One row per target, in the order of the plan. Two different answers for one page cannot be told apart, so that page is invalid.
 for a in select s.seq,p.n,p.status_code,p.content from generate_series(0,jsonb_array_length(j.targets)-1) s(seq)
 left join lateral (select count(distinct v-'seq') n,min(v->>'status') status_code,min(case when jsonb_typeof(v->'body')='string' then v->>'body' end) content from jsonb_array_elements(pages) v where (v->>'seq')::int=s.seq) p on true order by s.seq loop
 kind0:=j.targets->a.seq->>'kind';
 payload:=jsonb_build_object('job',j.id,'seq',a.seq);
 begin
 if a.n<>1 or a.status_code is distinct from '200' or a.content is null then raise exception 'HTTP';end if;
 -- From here to the end of the loop: the text of finish_hour.
 raw:=a.content::jsonb;
 if jsonb_typeof(raw)<>'array' then raise exception 'BODY';end if;
 if kind0 in ('trade','mark') and exists(select from jsonb_array_elements(raw) v where (v->>6)::bigint is distinct from (v->>0)::bigint+59999 or (v->>3)::numeric<=0 or (v->>2)::numeric<greatest((v->>1)::numeric,(v->>4)::numeric) or (v->>3)::numeric>least((v->>1)::numeric,(v->>4)::numeric)) then raise exception 'KLINE';end if;
 if kind0='funding' and exists(select from jsonb_array_elements(raw) v where v->>'symbol' is distinct from j.targets->a.seq->>'symbol') then raise exception 'FUNDING';end if;
 select coalesce(jsonb_agg(case kind0 when 'agg' then jsonb_build_array(v->'T',v->'p',v->'q',v->'a',v->'f',v->'l')
 when 'funding' then jsonb_build_array(v->'fundingTime',v->'fundingRate',v->'markPrice')
 else jsonb_build_array(v->0,v->1,v->2,v->3,v->4,v->5,v->7) end order by i),'[]') into rows1 from jsonb_array_elements(raw) with ordinality u(v,i);
 perform crypto_skip.paper_ingest_candles(payload||jsonb_build_object('rows',rows1));
 exception when others then perform crypto_skip.paper_ingest_candles(payload||'{"problem":"INVALID_RESPONSE","rows":[]}');end;
 end loop;
 return crypto_skip.evaluate(j.id);
end$$;

revoke all on schema api from public;
revoke all on all functions in schema api from public;
grant usage on schema api to crypto_api,crypto_report;
grant execute on function api.control(jsonb),api.receipts(text),api.period(),api.skip_begin(timestamptz),api.skip_finish(jsonb) to crypto_api;
grant execute on function api.report(text,text,text,text,date,date,text,text,integer,text),api.skip_report(),api.period() to crypto_report;
do $$begin execute format('grant connect on database %I to crypto_api,crypto_report,crypto_backup',current_database());end$$;
