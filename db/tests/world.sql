-- A deterministic market and the calls that n8n makes, on top of an adapter: rpc.control, rpc.receipts, rpc.skip_hour.
\set ON_ERROR_STOP on
create schema t;
create function t.price(s text,m bigint) returns numeric language sql immutable as $$
 select round((case s when 'BTCUSDT' then 100000 when 'ETHUSDT' then 4000 else 200 end*(1+0.011*sin(m/60000.0/173+length(s)+ascii(s))+0.006*sin(m/60000.0/41+ascii(s))+0.0022*sin(m/60000.0/7.3)))::numeric,case s when 'SOLUSDT' then 3 else 2 end)$$;
-- Raw Binance answers.
create function t.kline(s text,k text,m bigint) returns jsonb language sql immutable as $$
 select jsonb_build_array(m,(o*f)::text,(greatest(o,c)*1.0004*f)::text,(least(o,c)*0.9996*f)::text,(c*f)::text,case k when 'trade' then '8.40' else '0' end,m+59999,case k when 'trade' then (8.4*c)::text else '0' end,4,'0','0','0')
 from (select t.price(s,m-60000) o,t.price(s,m) c,case k when 'mark' then 1.0001 else 1 end f) x$$;
create function t.trades(s text,m bigint) returns table(tm bigint,p text,q text,a bigint) language sql immutable as $$
 select m+d,z,'2.10',m/60000*4+i from (select t.kline(s,'trade',m) b) x cross join lateral (values (0,1000,b->>1),(1,21000,case when (m/60000)%2=0 then b->>2 else b->>3 end),(2,41000,case when (m/60000)%2=0 then b->>3 else b->>2 end),(3,59000,b->>4)) v(i,d,z)$$;
create function t.http(g jsonb) returns text language sql stable as $$
 select coalesce(case g->>'kind'
 when 'agg' then (select jsonb_agg(jsonb_build_object('a',a,'p',p,'q',q,'f',a,'l',a,'T',tm,'m',true) order by a) from t.trades(g->>'symbol',(g->>'lo')::bigint/60000*60000) where tm>=(g->>'lo')::bigint and tm<(g->>'hi')::bigint)
 when 'funding' then (select jsonb_agg(jsonb_build_object('symbol',g->>'symbol','fundingTime',x,'fundingRate','0.00010000','markPrice',(t.price(g->>'symbol',x)*1.0001)::text) order by x) from generate_series(((g->>'lo')::bigint+28799999)/28800000*28800000,(g->>'hi')::bigint-1,28800000::bigint) x)
 else (select jsonb_agg(t.kline(g->>'symbol',g->>'kind',x) order by x) from (select x from generate_series((g->>'lo')::bigint,(g->>'hi')::bigint-1,60000::bigint) x limit 1000) z) end,'[]')::text$$;
-- What the Monitor nodes send to the database.
create function t.rows0(g jsonb) returns jsonb language sql stable as $$
 select coalesce(jsonb_agg(case g->>'kind' when 'agg' then jsonb_build_array(v->'T',v->'p',v->'q',v->'a',v->'f',v->'l') when 'funding' then jsonb_build_array(v->'fundingTime',v->'fundingRate',v->'markPrice') else jsonb_build_array(v->0,v->1,v->2,v->3,v->4,v->5,v->7) end order by i),'[]') from jsonb_array_elements(t.http(g)::jsonb) with ordinality u(v,i)$$;
-- What the network answers for the targets of one SKIPPED job. Only the named mode is broken; every other page is good.
create function t.pages(targets jsonb,mode text) returns jsonb language sql stable as $$
 select coalesce(jsonb_agg(jsonb_build_object('seq',i,'status',case when mode='http' and bad then 503 else 200 end,'body',case when not bad then b
 when mode='text' then '<html>' when mode='object' then '{"code":-1121}' when mode='empty' then '[]'
 when mode='ohlc' then case when k in ('trade','mark') then jsonb_set(b::jsonb,'{0,2}','"1"')::text else b end
 when mode='close' then case when k in ('trade','mark') then jsonb_set(b::jsonb,'{0,6}','0')::text else b end
 when mode='symbol' then case k when 'funding' then '[{"symbol":"XRPUSDT","fundingTime":1,"fundingRate":"0.1","markPrice":"1"}]' else b end else b end) order by i),'[]')
 from (select o-1 i,v->>'kind' k,t.http(v) b,(o%2=1 or mode='symbol') bad from jsonb_array_elements(targets) with ordinality q(v,o)) z where not (mode='missing' and bad)$$;
create function t.mode(n int) returns text language sql immutable as $$
 select coalesce((array['missing','http','text','object','empty','ohlc','close','symbol','abandon'])[nullif(n%31,0)/3+case when n%31%3=0 then 0 else 100 end],'good')$$;
create table t.log(n bigint generated always as identity,at timestamptz,step text,r text);
-- Every answer is logged as text: a different number of decimals is a difference.
create function t.call(step text,p jsonb) returns jsonb language plpgsql as $$
declare r jsonb;
begin
 begin r:=rpc.control(p);exception when others then r:=jsonb_build_object('error',sqlstate,'message',sqlerrm);end;
 insert into t.log(at,step,r) values(tclock.now(),step,coalesce(r::text,'NULL'));return r;
end$$;
create function t.monitor(broken boolean default false) returns jsonb language plpgsql as $$
declare g jsonb; m jsonb; i int; e jsonb; p jsonb:=jsonb_build_object('op','paper_get_monitor_targets','b7_schedule',true,'slot_ms',crypto_b5.ms(date_trunc('hour',tclock.now()-interval '5 minutes','UTC')+interval '5 minutes'));
begin
 g:=t.call('monitor',p);
 if g->>'skip'='true' or g ? 'error' then return g;end if;
 for m,i in select v,o-1 from jsonb_array_elements(g->'targets') with ordinality q(v,o) loop
 continue when broken and i%2=1;
 p:=jsonb_build_object('op','paper_ingest_candles','job',g->>'job','seq',i,'rows',t.rows0(m));
 perform t.call('ingest',p); if i=0 then perform t.call('ingest again',p);end if;
 end loop;
 e:=t.call('evaluate',jsonb_build_object('op','paper_evaluate_positions','job',g->>'job'));
 perform t.call('evaluate again',jsonb_build_object('op','paper_evaluate_positions','job',g->>'job'));
 return e;
end$$;
create function t.scan() returns jsonb language plpgsql as $$
declare b bigint:=crypto_b5.ms(date_trunc('hour',tclock.now(),'UTC')); k text; ctx jsonb; r jsonb; sel jsonb; bars jsonb; items jsonb; d jsonb; s jsonb; x jsonb; e numeric; way int; pick boolean; u numeric; again int;
begin
 k:='b4:USDM:2h:'||b; ctx:=jsonb_build_object('T',b,'scan_cycle_id',k,'b7_schedule',true,'b7_owner','exec-'||b);
 r:=t.call('start',ctx||'{"op":"start"}'); perform t.call('start again',ctx||'{"op":"start"}'); perform t.call('start by another',ctx||'{"op":"start","b7_owner":"other"}');
 if r->>'skip'='true' or r ? 'error' then return r;end if;
 select jsonb_agg(jsonb_build_object('symbol',v,'rank_position',i,'is_active',true,'quote_volume',1000-i,'stepSize','0.001','minQty','0.001','minNotional','5') order by i) into sel from unnest(array['BTCUSDT','ETHUSDT','SOLUSDT']) with ordinality q(v,i);
 perform t.call('select wrong',ctx||jsonb_build_object('op','select','selection',sel-2));
 sel:=t.call('select',ctx||jsonb_build_object('op','select','selection',sel))->'selection';
 select jsonb_agg(jsonb_build_array(b-i*7200000::bigint,'100','100','100','100','1',b-(i-1)*7200000::bigint-1,'100') order by i desc) into bars from generate_series(1,200) i;
 select jsonb_agg(jsonb_build_object('symbol',v->>'symbol','input',jsonb_build_object('row',v||ctx||jsonb_build_object('market','USDM','sma_20',100,'close_price',t.price(v->>'symbol',b),'atr_1h',t.price(v->>'symbol',b)/90,'data_status','VALID'),'series',bars,'short',jsonb_build_object('2h',jsonb_path_query_array(bars,'$[180 to 199]')))) order by i) into items from jsonb_array_elements(sel) with ordinality z(v,i);
 x:=ctx||jsonb_build_object('op','batch','batch_no',0,'items',items-2,'requests',12,'retries',0); perform t.call('batch 0',x); perform t.call('batch 0 again',x);
 perform t.call('batch 1',ctx||jsonb_build_object('op','batch','batch_no',1,'items',jsonb_build_array(items->2),'requests',7,'retries',1));
 r:=t.call('done',ctx||'{"op":"done"}');
 d:='[]';s:='[]';
 for x in select value from jsonb_array_elements(r->'rows') loop
 e:=t.price(x->>'symbol',crypto_b5.ms(tclock.now())/60000*60000); way:=case when (b/7200000+ascii(x->>'symbol'))%2=0 then 1 else -1 end; pick:=(b/7200000+length(x->>'symbol')+ascii(x->>'symbol'))%3<>0; u:=round(e*0.007,2);
 d:=d||jsonb_build_array(jsonb_build_object('symbol',x->>'symbol','status',case when pick then 'SELECTED' else 'REJECTED' end)||case when pick then jsonb_build_object('entry_price',e,'stop_loss',e-way*u,'take_profit_1',e+way*u,'take_profit_2',e+way*u*1.5,'take_profit_3',e+way*u*2) else '{"reason":"SCORE"}' end);
 if pick then s:=s||jsonb_build_array(jsonb_build_object('symbol',x->>'symbol','scan_cycle_id',k,'cycle_timestamp',to_timestamp(b/1000),'final_rank',jsonb_array_length(s)+1,'signal_direction',case way when 1 then 'LONG' else 'SHORT' end,'entry_price',e,'stop_loss',e-way*u,'tp1',e+way*u,'tp2',e+way*u*1.5,'tp3',e+way*u*2,'total_score',70+(b/7200000)%30,'market_condition','TREND',
 'score_snapshot',jsonb_build_object('source_hash',x->>'input_hash','adx_2h',22.5,'atr_1h',e/90,'book',jsonb_build_object('askQty',50,'bidQty',50,'review',false)))||'{"run_id":"b4","exchange":"binancefutures","market":"USDM","timeframe":"2h","strategy_version":"FIX","config_version":"B3.1","tier":1,"tp1_allocation":40,"tp2_allocation":40,"tp3_allocation":20,"estimated_net_rr":1.62}'::jsonb);end if;
 end loop;
 x:=ctx||jsonb_build_object('signals',s,'decisions',d,'metrics','{}'::jsonb,'market_calls',6);
 if jsonb_array_length(s)>0 then perform t.call('stage',x||'{"op":"stage"}'); perform t.call('stage again',x||'{"op":"stage"}');
 insert into t.log(at,step,r) values(tclock.now(),'receipts',rpc.receipts(k)::text);end if;
 r:=t.call('confirm',x||'{"op":"confirm","verified":true}'); perform t.call('confirm again',x||'{"op":"confirm","verified":true}'); perform t.call('confirm changed',x||'{"op":"confirm","verified":true,"decisions":[]}'); perform t.call('start after end',ctx||'{"op":"start"}');
 return r;
end$$;
create function t.reports() returns void language plpgsql as $$
declare a jsonb; id0 text; d1 text:=(tclock.now()-interval '3 days')::date::text; d2 text:=(tclock.now())::date::text;
begin
 select max(signal_id) into id0 from crypto_b5.paper_positions where status='CLOSED';
 for a in select * from (values
 (jsonb_build_array('b4',null,null,null,null,null,'Europe/Sofia','symbol',0,null)),(jsonb_build_array('b4','FIX','BTCUSDT','LONG',d1,d2,'UTC','cycle',0,id0)),
 (jsonb_build_array('b4',null,null,'SHORT',d1,null,'Europe/Sofia','structure',1,id0)),(jsonb_build_array('b4',null,null,null,null,d2,'UTC','band',0,null)),
 (jsonb_build_array('b4',null,null,null,null,null,'UTC','volatility',2,null)),(jsonb_build_array('b4',null,null,null,null,null,'UTC','wrong',0,null)),
 (jsonb_build_array('none',null,null,null,null,null,'UTC','symbol',0,null)),(jsonb_build_array('b4',null,null,null,d2,d1,'UTC','symbol',0,null))) v(j) loop
 begin insert into t.log(at,step,r) values(tclock.now(),'report '||a::text,coalesce(rpc.report(a)::text,'NULL'));
 exception when others then insert into t.log(at,step,r) values(tclock.now(),'report '||a::text,sqlstate||' '||sqlerrm);end;
 end loop;
 insert into t.log(at,step,r) values(tclock.now(),'skip_report',rpc.skip_report()::text);
end$$;
-- One line per table: rows and a hash of all of them. Differences that the specification allows are named here and nowhere else.
create function t.state() returns setof text language plpgsql as $$
declare r record; o text; allowed text;
begin
 for r in select nspname::text s,relname::text n,c.oid from pg_class c join pg_namespace x on x.oid=relnamespace where relkind='r' and nspname ~ '^crypto_(b2|b4|b5|b7|skip)$'
 and nspname||'.'||relname not in ('crypto_b2.access_guard','crypto_b7.reader','crypto_skip.requests') order by nspname::text collate "C",relname::text collate "C" loop
 allowed:=case when r.s='crypto_skip' and r.n='paper_monitor_runs' then '-''scheduled_for''' else '' end;
 execute format('select count(*)||'' ''||md5(coalesce(string_agg((to_jsonb(q)%s)::text,E''\n'' order by (to_jsonb(q)%1$s)::text collate "C"),'''')) from %s q',allowed,r.oid::regclass) into o;
 return next r.s||'.'||r.n||' '||o;
 end loop;
end$$;
