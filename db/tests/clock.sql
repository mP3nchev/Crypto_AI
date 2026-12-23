-- Throwaway test databases only. Replaces the clock and random ids, after the fingerprint was checked, so that two databases can be
-- compared and any slot can be reached. The text of the functions is otherwise unchanged.
\set ON_ERROR_STOP on
create schema tclock;
create table tclock.t(ts timestamptz not null); insert into tclock.t values (clock_timestamp());
create sequence tclock.ids;
create function tclock.now() returns timestamptz language sql stable security definer set search_path='' as 'select ts from tclock.t';
create function tclock.uuid() returns uuid language sql volatile security definer set search_path='' as $$select ('00000000-0000-4000-8000-'||lpad(nextval('tclock.ids')::text,12,'0'))::uuid$$;
create function tclock.set(x timestamptz) returns void language sql as 'update tclock.t set ts=x';
grant usage on schema tclock to public; grant execute on function tclock.now(),tclock.uuid() to public;
do $$
declare r record; n int:=0; f text;
begin
 for r in select 'f' k,p.oid,pg_get_functiondef(p.oid) d from pg_proc p join pg_namespace s on s.oid=pronamespace where nspname ~ '^(crypto_|api$|ops$|public$)' and prokind='f' and prosrc ~ 'clock_timestamp\(\)|\mnow\(\)'
 union all select 'v',c.oid,format('create or replace view %s with (%s) as %s',c.oid::regclass,array_to_string(reloptions,','),pg_get_viewdef(c.oid)) from pg_class c join pg_namespace s on s.oid=relnamespace where relkind='v' and nspname ~ '^(crypto_|ops$)' and pg_get_viewdef(c.oid) ~ '\mnow\(\)'
 union all select 'd',a.oid,format('alter table %s alter %I set default %s',a.adrelid::regclass,t.attname,pg_get_expr(a.adbin,a.adrelid)) from pg_attrdef a join pg_attribute t on t.attrelid=a.adrelid and t.attnum=a.adnum join pg_class c on c.oid=a.adrelid join pg_namespace s on s.oid=relnamespace
 where nspname ~ '^crypto_' and pg_get_expr(a.adbin,a.adrelid) ~ 'clock_timestamp\(\)|\mnow\(\)|gen_random_uuid\(\)' loop
 f:=replace(regexp_replace(replace(r.d,'clock_timestamp()','@CLOCK@'),'\mnow\(\)','@CLOCK@','g'),'@CLOCK@','tclock.now()');
 f:=replace(f,'gen_random_uuid()','tclock.uuid()');
 execute f; n:=n+1;
 end loop;
 if n<20 or exists(select from pg_proc p join pg_namespace s on s.oid=pronamespace where nspname ~ '^(crypto_b|crypto_skip|api$)' and replace(prosrc,'tclock.now()','') ~ 'clock_timestamp|\mnow\(\)') then raise exception 'CLOCK_NOT_REPLACED %',n;end if;
end$$;
