-- Adapter to the old system: the public RPC with their token and login, and pg_net replaced by the test market.
\set ON_ERROR_STOP on
create schema rpc; create schema net;
create table net.sent(id bigint generated always as identity primary key,url text,timeout int);
create table net._http_response(id bigint primary key,status_code int,content text);
create function net.http_get(url text,timeout_milliseconds int) returns bigint language sql as 'insert into net.sent(url,timeout) values(url,timeout_milliseconds) returning id';
delete from crypto_b2.access_guard; insert into crypto_b2.access_guard values (encode(sha256(convert_to(repeat('t',40),'UTF8')),'hex'),'2100-01-01');
insert into auth.users values ('00000000-0000-0000-0000-000000000001',now()); insert into crypto_b7.reader(user_id) values ('00000000-0000-0000-0000-000000000001');
create function rpc.login() returns void language sql as $$select set_config('request.headers',jsonb_build_object('x-b2-token',repeat('t',40))::text,true),set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',true)$$;
create function rpc.control(p jsonb) returns jsonb language plpgsql as 'begin perform rpc.login();return public.crypto_b2_control(p);end';
create function rpc.receipts(k text) returns jsonb language plpgsql as 'begin perform rpc.login();return public.crypto_b4_receipts(k);end';
create function rpc.report(a jsonb) returns jsonb language plpgsql as $$begin perform rpc.login();return public.crypto_b7_report(a->>0,a->>1,a->>2,a->>3,(a->>4)::date,(a->>5)::date,a->>6,a->>7,(a->>8)::int,a->>9);end$$;
create function rpc.skip_report() returns jsonb language plpgsql as 'begin perform rpc.login();return public.crypto_skip_report();end';
create function rpc.skip_hour(mode text) returns jsonb language plpgsql as $$
declare j crypto_skip.paper_monitor_runs; r jsonb;
begin
 perform crypto_skip.start_hour();
 select * into j from crypto_skip.paper_monitor_runs order by id desc limit 1;
 if j.finished_at is not null then return jsonb_build_object('targets',j.targets,'result',j.result);end if;
 if mode='abandon' then return jsonb_build_object('targets',j.targets);end if;
 insert into net._http_response select q.request_id,(v->>'status')::int,v->>'body' from crypto_skip.requests q join jsonb_array_elements(t.pages(j.targets,mode)) v on (v->>'seq')::int=q.seq where q.job=j.id;
 update tclock.t set ts=ts+interval '100 seconds'; -- finish_hour waits 90 seconds for missing answers
 r:=crypto_skip.finish_hour();
 return jsonb_build_object('targets',j.targets,'result',r);
end$$;
