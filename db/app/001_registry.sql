-- Database crypto_app: the register of periods. The row that is live tells the API which database to use; n8n never names a period.
-- Sessions of the Dashboard are added in phase 3.
alter default privileges for role crypto_owner revoke execute on functions from public;
do $$begin execute format('revoke all on database %I from public',current_database());revoke all on schema public from public;end$$;
create schema crypto_app;
create table crypto_app.periods(
 name text primary key check(name ~ '^[a-z][a-z0-9_]{2,40}$'),
 database text not null unique check(database='crypto_'||name),
 warmup_from timestamptz not null,starts_at timestamptz not null,scan_end timestamptz not null,drain_end timestamptz not null,
 status text not null default 'PLANNED' check(status in ('PLANNED','WARMUP','ACTIVE','DRAINING','CLOSED','ARCHIVED','DISCARDED')),
 origin text not null default 'new' check(origin in ('new','restored')),
 prepared_at timestamptz, -- set when the database passed every check; empty means that "create" has to be repeated
 git_sha text,strategy_version text,config_hash text,workflows jsonb not null default '{}',images jsonb not null default '{}',
 close_facts jsonb,owner_decision text,
 created_at timestamptz not null default clock_timestamp(),changed_at timestamptz not null default clock_timestamp(),
 -- The same rules as ops.period, so that wrong dates are refused before a database is created.
 check(extract(epoch from starts_at)::bigint%7200=0 and extract(epoch from scan_end)::bigint%7200=0 and starts_at<scan_end),
 check(extract(epoch from warmup_from)::bigint%3600=0 and warmup_from<=starts_at-interval '1 hour'),
 check(extract(epoch from drain_end)::bigint%3600=0 and drain_end>=scan_end+interval '74 hours'),
 check(status in ('PLANNED','DISCARDED') or prepared_at is not null),
 exclude using gist (tstzrange(warmup_from,drain_end) with &&) where (status<>'DISCARDED')
);
-- One live period at most. WARMUP counts as live: the preparatory Monitor already writes to that database.
create unique index one_live_period on crypto_app.periods((true)) where status in ('WARMUP','ACTIVE','DRAINING');
alter table crypto_app.periods enable row level security;
create table crypto_app.period_log(id bigint generated always as identity primary key,name text not null references crypto_app.periods,at timestamptz not null default clock_timestamp(),from_status text,to_status text not null,note text);
alter table crypto_app.period_log enable row level security;

-- The only way to change a status. One transaction, one row; repeating a finished step is harmless.
create function crypto_app.move(name0 text,from0 text,to0 text,note0 text default null) returns text language plpgsql set search_path='' as $$
declare p crypto_app.periods; t timestamptz:=clock_timestamp();
begin
 select * into p from crypto_app.periods where name=name0 for update;
 if not found then raise exception 'PERIOD_UNKNOWN';end if;
 if p.status=to0 then return 'ALREADY_'||to0;end if;
 if p.status<>from0 or (from0,to0) not in (('PLANNED','WARMUP'),('WARMUP','PLANNED'),('WARMUP','ACTIVE'),('ACTIVE','DRAINING'),('DRAINING','CLOSED'),('CLOSED','ARCHIVED'),('PLANNED','DISCARDED')) then raise exception 'BAD_TRANSITION % -> %',p.status,to0;end if;
 if to0='WARMUP' and (p.prepared_at is null or t<p.warmup_from or t>=p.starts_at) then raise exception 'OUTSIDE_WARMUP';end if;
 -- A first scan needs a few minutes; after the start the whole slot plan would no longer be complete.
 if to0='ACTIVE' and t>=p.starts_at+interval '2 minutes' then raise exception 'START_MISSED';end if;
 if to0='DRAINING' and t<p.scan_end then raise exception 'SCANS_NOT_FINISHED';end if;
 update crypto_app.periods set status=to0,changed_at=t where name=name0;
 insert into crypto_app.period_log(name,from_status,to_status,note) values(name0,from0,to0,note0);
 return to0;
end$$;
-- For the API: where to send internal requests, and whether the Scanner is approved. api.period() adds the limits by date.
create function crypto_app.live() returns jsonb language sql stable security definer set search_path='' set timezone='UTC' as $$
 select jsonb_build_object('name',name,'database',database,'status',status,'scanner_approved',status='ACTIVE') from crypto_app.periods where status in ('WARMUP','ACTIVE','DRAINING')
$$;
-- For the Dashboard: the live period and everything that was closed.
create function crypto_app.list() returns jsonb language sql stable security definer set search_path='' set timezone='UTC' as $$
 select coalesce(jsonb_agg(jsonb_build_object('name',name,'database',database,'status',status,'starts_at',starts_at,'scan_end',scan_end,'drain_end',drain_end,'owner_decision',owner_decision) order by starts_at desc),'[]')
 from crypto_app.periods where status not in ('PLANNED','DISCARDED')
$$;
revoke all on schema crypto_app from public;
revoke all on all functions in schema crypto_app from public;
do $$begin execute format('grant connect on database %I to crypto_api,crypto_report,crypto_backup',current_database());end$$;
grant usage on schema crypto_app to crypto_api,crypto_report;
grant execute on function crypto_app.live() to crypto_api;
grant execute on function crypto_app.live(),crypto_app.list() to crypto_report;
