-- The period of this database, the slot plan and the privileges. Holds no trading logic.
-- Runs as crypto_owner, on a new database after 001_crypto.sql or on a restored portable archive.
alter default privileges for role crypto_owner revoke execute on functions from public;
alter default privileges for role crypto_owner revoke usage on types from public;
do $$declare s text;begin
 execute format('revoke all on database %I from public',current_database());
 revoke all on schema public from public;
 foreach s in array array['crypto_b2','crypto_b4','crypto_b5','crypto_b7','crypto_skip'] loop
 -- pg_dump --no-privileges drops the REVOKE statements of the batches, so EXECUTE would be left to everyone.
 execute format('revoke all on schema %I from public; revoke all on all tables in schema %1$I from public; revoke all on all sequences in schema %1$I from public; revoke all on all functions in schema %1$I from public',s);
 end loop;
end$$;
create table ops.period(
 singleton boolean primary key default true check(singleton),
 name text not null check(name ~ '^[a-z][a-z0-9_]{2,40}$'),
 warmup_from timestamptz not null,starts_at timestamptz not null,scan_end timestamptz not null,drain_end timestamptz not null,
 origin text not null check(origin in ('new','restored')),created_at timestamptz not null default clock_timestamp(),
 -- The scanner works on a 2 hour grid. At least one whole Monitor hour comes before the first scan.
 check(extract(epoch from starts_at)::bigint%7200=0 and extract(epoch from scan_end)::bigint%7200=0 and starts_at<scan_end),
 check(extract(epoch from warmup_from)::bigint%3600=0 and warmup_from<=starts_at-interval '1 hour'),
 -- The last signal has 2 hours to enter and 72 hours to stay open.
 check(extract(epoch from drain_end)::bigint%3600=0 and drain_end>=scan_end+interval '74 hours')
);
alter table ops.period enable row level security;
-- Every slot of the period, from its dates. The same rule as crypto_b7.tech3_slots, without fixed dates.
create view ops.slots with(security_invoker=true) as
with grid as (
 select s.kind,s.due from ops.period p cross join lateral generate_series((p.starts_at at time zone 'UTC')::date,(p.scan_end at time zone 'UTC')::date,interval '1 day') d cross join lateral crypto_b7.slots(d::date) s
 where s.due>=p.starts_at and s.due<p.scan_end
)
select g.kind,g.due,coalesce(c.status,m.status,case when now()>g.due+interval '10 minutes' then 'MISSED' when g.due>now() then 'FUTURE' else 'DUE' end) status,
 c.scan_cycle_id,c.metrics,m.id job,m.errors,m.until_ms
 from grid g left join crypto_b4.scan_cycles c on g.kind='scan' and c.t=crypto_b5.ms(g.due-interval '2 minutes')
 left join crypto_b5.paper_monitor_runs m on g.kind='monitor' and m.scheduled_for=g.due and m.run_id='b4' and not m.probe;
