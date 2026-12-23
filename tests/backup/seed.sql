-- Synthetic data for the archive tests. Throwaway database only.
\set ON_ERROR_STOP on
begin;
set local search_path=crypto_b5,pg_catalog;
create function pg_temp.signal5(i int,delay interval,price numeric default 100,st text default 'LONG',sym text default 'BTCUSDT') returns text language plpgsql as $$
declare t0 bigint:=1728000000000+7200000*i; k text:='b4:USDM:2h:'||t0; ts timestamptz:=to_timestamp(t0/1000); d int:=case st when 'SHORT' then -1 else 1 end;
begin
 insert into crypto_b4.scan_cycles(scan_cycle_id,t,selection,metrics,run_id) values(k,t0,jsonb_build_array(jsonb_build_object('symbol',sym,'stepSize','0.001','minQty','0.001','minNotional','5')),'{"confirmed":1}','b4');
 insert into crypto_b4.telegram_signals(scan_cycle_id,symbol,decision_at,payload) values(k,sym,ts,jsonb_build_object('symbol',sym,'scan_cycle_id',k,'cycle_timestamp',ts,'final_rank',1,'tier',1,'entry_price',price,'signal_direction',st,'stop_loss',100-d,'tp1',100+d*1.5,'tp2',100+d*2,'tp3',100+d*2.5)||'{"run_id":"b4","exchange":"binancefutures","market":"USDM","timeframe":"2h","strategy_version":"FIX","config_version":"B3.1","tp1_allocation":40,"tp2_allocation":40,"tp3_allocation":20}'::jsonb);
 assert (select qty is null and pnl is null and available_at is null and status in ('QUEUED','SKIPPED','REJECTED') from paper_positions where scan_cycle_id=k);
 update crypto_b4.scan_cycles set available_at=ts+delay,status='OK' where scan_cycle_id=k;
 return k||':'||sym;
end $$;
select pg_temp.signal5(1,'0 seconds') is not null \g /dev/null
select pg_temp.signal5(2,'0 seconds',100,'SHORT','ETHUSDT') is not null \g /dev/null
select pg_temp.signal5(3,'0 seconds',100,'LONG','SOLUSDT') is not null \g /dev/null
update paper_positions set status='SKIPPED',reason='BUSY_SYMBOL' where symbol='SOLUSDT';
update paper_positions set status='CLOSED',pnl=12.34567,gross=13.1,funding_usd=-0.1,net_r=1.2,closed_ms=boundary_ms+3600000 where symbol='ETHUSDT';
select crypto_skip.plan() is not null \g /dev/null
insert into crypto_b2.access_guard select encode(sha256('second dummy'),'hex'),now() where not exists(select from crypto_b2.access_guard);
insert into auth.users values ('00000000-0000-0000-0000-000000000001',now());
insert into crypto_b7.reader(user_id) values ('00000000-0000-0000-0000-000000000001');
commit;
-- Stand-ins for the Supabase objects that the source archive expects.
create schema supabase_migrations; create table supabase_migrations.schema_migrations(version text primary key,name text);
insert into supabase_migrations.schema_migrations values ('20260101000000','synthetic');
create schema cron; create table cron.job(jobid bigint primary key,schedule text,command text);
insert into cron.job values (1,'10 * * * *','select 1');
create schema net; create table net._http_response(id bigint,status_code int,content text,created timestamptz);
insert into net._http_response values (1,200,'[]',now());
create sequence crypto_b2.synthetic_seq start 41; select nextval('crypto_b2.synthetic_seq') \g /dev/null
-- Facts for the inventory: a setting with a secret value, a membership and default privileges.
alter role authenticated set app.token='synthetic-secret';
grant anon to authenticated;
alter default privileges in schema public grant select on tables to authenticated;
