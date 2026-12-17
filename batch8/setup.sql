-- Throwaway local PostgreSQL only. No Supabase connection or production data.
\set ON_ERROR_STOP on
do $$begin if current_database() !~ '^b8_test[0-9_]*$' or (inet_server_addr() not in ('127.0.0.1','::1') and not (inet_server_addr() <<= '172.16.0.0/12'::inet and inet_client_addr() <<= '172.16.0.0/12'::inet)) then raise exception 'LOCAL_B8_TEST_ONLY';end if;end$$;
create role anon;
create role authenticated;
create schema crypto_b2;
create function crypto_b2.dispatch(jsonb) returns jsonb language sql as $$select $1$$;
create function public.crypto_b2_control(jsonb) returns jsonb language sql as $$select $1$$;
\ir ../batch4/registry.sql
\ir ../batch4/replay.sql
\ir ../batch5/001_paper.sql
\ir ../batch5/002_isolate_probes.sql
\ir ../batch6/001_paper_outcomes.sql
\ir ../batch6/002_aggregate_windows.sql
create schema auth;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
create table auth.users(id uuid primary key,email_confirmed_at timestamptz);
create table crypto_b2.access_guard(expires timestamptz);
\ir ../batch7/001_reports.sql
\ir ../batch7/002_timeline.sql
