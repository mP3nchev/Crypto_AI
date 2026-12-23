-- Synthetic stand-in for the old project: only schema public, with owners, RLS, policies and privileges.
\set ON_ERROR_STOP on
create schema auth; create function auth.uid() returns uuid language sql stable as 'select null::uuid';
create role legacy_owner;
create type public.side as enum ('LONG','SHORT');
create table public.signals(id bigint generated always as identity primary key,symbol text not null,side public.side,score numeric(10,4));
insert into public.signals(symbol,side,score) values ('BTCUSDT','LONG',81.2500),('ETHUSDT','SHORT',77.1);
alter table public.signals owner to legacy_owner; alter table public.signals enable row level security;
create policy own_rows on public.signals for select to authenticated using (auth.uid() is not null);
grant select on public.signals to anon; grant select,insert on public.signals to authenticated;
create view public.latest with (security_invoker=true) as select * from public.signals;
create function public.legacy_count() returns bigint language sql security definer set search_path='' as 'select count(*) from public.signals';
revoke all on function public.legacy_count() from public; grant execute on function public.legacy_count() to authenticated;
