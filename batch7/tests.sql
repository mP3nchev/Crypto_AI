begin;
set local plpgsql.check_asserts=on;
set local search_path=crypto_b7,pg_catalog;
do $$
declare r jsonb; i int; sid text; m numeric; t bigint:=crypto_b5.ms('2026-03-28 21:59:00+00');k text; a jsonb; b jsonb;
begin
 assert (select count(*)=8 from slots('2026-03-29') where kind='scan');
 assert (select count(*)=24 from slots('2026-10-25') where kind='monitor');
 assert not exists(select from slots('2026-10-25') where kind='scan' and extract(hour from due at time zone 'UTC') not in(8,10,12,14,16,18,20,22));
 r:=report('b4',null,null,null,null,null,'UTC','symbol',0,null);
 assert r#>>'{stats,win_rate}' is null and r#>>'{stats,pf}' is null and r#>>'{stats,activation}' is null;
 insert into crypto_b5.paper_config(run_id,cursor_ms) values ('fixture7',t+10800000);
 for i in 1..4 loop
 sid:='series7_'||i;m:=(array[3,-2,0,null])[i];
 insert into crypto_b5.paper_positions(signal_id,run_id,scan_cycle_id,symbol,source,version,boundary_ms,available_at,entry_expires_at,model_entry_ms,entry_hi,status,pnl,net_r,closed_ms,gross,entry_fee,e,sl,tp1)
 values(sid,'fixture7',sid,'C'||i||'USDT','{"tier":1,"timeframe":"2h","signal_direction":"LONG","market_condition":"NEUTRAL","total_score":75,"score_snapshot":{"adx_2h":13,"atr_1h":5}}','FIX',t,to_timestamp(t/1000),to_timestamp(t/1000)+interval '2 hours',case when i<=3 then t+30000 end,t+30000,case when i=4 then 'EXPIRED' else 'CLOSED' end,m,m/2,case when i<=3 then t+120000 end,coalesce(m+.1,0),case when i<=3 then .1 end,100,99,102);
 if i<=3 then
 insert into crypto_b5.paper_position_events values(sid,'OPENED',t+30000,'{"fee":0.1}'),(sid,'TP1',t+120000,jsonb_build_object('gross',m+.1,'cash',m+.1,'fee',0));
 end if;
 end loop;
 r:=report('fixture7','FIX',null,'LONG',null,null,'Europe/Sofia','band',0,'series7_1');
 a:=r->'stats';
 assert round((a->>'win_rate')::numeric,2)=33.33 and (a->>'pf')::numeric=1.5 and round((a->>'expectancy')::numeric,4)=.3333 and (a->>'activation')::numeric=75,a::text;
 assert a->>'neutral'='1' and a->>'trades'='3' and a->>'signals'='4';
 assert jsonb_array_length(r->'groups')=1 and r#>>'{groups,0,label}'='[75,85)';
 assert r#>>'{detail,structure}'='RANGE' and r#>>'{detail,cycle}'='UNKNOWN' and r#>>'{detail,volatility}'='UNKNOWN';
 assert jsonb_array_length(r->'daily')=2 and (r#>>'{daily,0,net}')::numeric=-.3 and (r#>>'{daily,1,closed_net}')::numeric=1;
 assert (r#>>'{detail,events,0,event_key}'='OPENED' and (r#>>'{detail,events,1,net}')::numeric=3.1 and jsonb_typeof(r#>'{detail,events,0}')='object') is true;
 assert jsonb_array_length(r->'times')=2 and (r#>>'{times,0,n}')::int=3;
 b:=report('fixture7',null,null,null,'2026-03-28','2026-03-28','UTC','direction',0,null);
 assert jsonb_array_length(b->'daily')=1 and (b#>>'{daily,0,net}')::numeric=1;
 b:=report('fixture7',null,null,null,'2026-03-29','2026-03-29','Europe/Sofia','symbol',0,null);
 assert b#>>'{stats,signals}'='0' and b#>>'{stats,trades}'='3';
 assert (report('fixture7',null,'C1USDT',null,null,null,'UTC','tier',0,null)#>>'{stats,trades}')='1';
 assert (report('fixture7',null,null,'SHORT',null,null,'UTC','tier',0,null)#>>'{stats,signals}')='0';
 raise notice 'PASS IT12 P&L, WR, PF, activation, times, null, score 75, UTC and Sofia midnight, DST';
end $$;
do $$
declare p jsonb; ts bigint:=crypto_b5.ms(now())/7200000*7200000; k text:='b4:USDM:2h:'||ts;
begin
 p:=jsonb_build_object('T',ts,'scan_cycle_id','simulated','b7_owner','A');
 insert into crypto_b5.paper_monitor_runs(run_id,until_ms,probe,finished_at,status) values('b4',crypto_b5.ms(now()),false,now(),'OK');
 p:=p||jsonb_build_object('T',crypto_b5.ms(now())-60000);
 assert claim(p)='CLAIMED';
 assert claim(p||'{"b7_owner":"B"}')='SKIPPED_LOCKED';
 update slot_leases set heartbeat=now()-interval '13 minutes' where cycle='simulated';
 assert claim(p||'{"b7_owner":"B"}')='CLAIMED';
 assert claim(p||jsonb_build_object('T',ts-7200000))='MISSED';
 insert into schedule_origin values('scan',now()-interval '48 hours');
 assert exists(select from schedule_log where status='MISSED');
 assert not has_schema_privilege('authenticated','crypto_b5','USAGE');
 assert not has_function_privilege('authenticated','crypto_b5.paper_recompute_position(text,text,bigint,bigint)','execute');
 raise notice 'PASS lease, duplicate, resume, missed slots';
end $$;
insert into auth.users(id,email_confirmed_at) values('00000000-0000-4000-8000-000000000701',now()),('00000000-0000-4000-8000-000000000702',now());
insert into reader(user_id) values('00000000-0000-4000-8000-000000000701');
set local role anon;
do $$begin begin perform public.crypto_b7_report(); raise exception 'ANON'; exception when insufficient_privilege then null;end;end $$;
reset role;
set local role authenticated;
set local "request.jwt.claim.sub"='00000000-0000-4000-8000-000000000702';
do $$begin begin perform public.crypto_b7_report();raise exception 'OTHER_USER';exception when insufficient_privilege then null;end;end $$;
set local "request.jwt.claim.sub"='00000000-0000-4000-8000-000000000701';
do $$begin
 assert public.crypto_b7_report('fixture7')->'stats'->>'signals'='4';
 begin perform crypto_b5.paper_recompute_position('a','b',0,0); raise exception 'REPLAY';exception when insufficient_privilege then null;end;
 begin update crypto_b5.paper_positions set pnl=0 where false;raise exception 'WRITE';exception when insufficient_privilege then null;end;
 begin perform * from crypto_b5.paper_positions;raise exception 'RAW';exception when insufficient_privilege then null;end;
 raise notice 'PASS anonymous, wrong user, approved read, write and replay denied';
end $$;
reset role;
rollback;
