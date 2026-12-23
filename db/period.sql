-- Writes the dates of a period in its new database. One transaction. Variables: name, warmup_from, starts_at, scan_end, drain_end.
-- Repeating the same call changes nothing; other dates or a database with trading data are refused.
\set ON_ERROR_STOP on
begin;
set local role crypto_owner;
set local timezone='UTC';
select set_config('p.name',:'name',true),set_config('p.w',:'warmup_from',true),set_config('p.s',:'starts_at',true),set_config('p.e',:'scan_end',true),set_config('p.d',:'drain_end',true) \g /dev/null
do $$
declare s timestamptz:=current_setting('p.s'); e timestamptz:=current_setting('p.e'); w timestamptz:=current_setting('p.w'); d timestamptz:=current_setting('p.d'); p ops.period; n1 int; n2 int; m1 int; m2 int;
begin
 perform pg_advisory_xact_lock(72151,2);
 select * into p from ops.period;
 if found then
 if (p.name,p.warmup_from,p.starts_at,p.scan_end,p.drain_end,p.origin) is distinct from (current_setting('p.name'),w,s,e,d,'new') then raise exception 'OTHER_PERIOD_IN_DATABASE';end if;
 else
 if exists(select from crypto_b4.scan_cycles) or exists(select from crypto_b4.telegram_signals) or exists(select from crypto_b5.paper_positions) or exists(select from crypto_b5.paper_monitor_runs) or exists(select from crypto_b5.paper_candles)
 or exists(select from crypto_b5.paper_equity) or exists(select from crypto_b7.slot_leases) or exists(select from crypto_b7.schedule_origin) or exists(select from crypto_skip.paper_positions) or exists(select from crypto_skip.paper_monitor_runs) then raise exception 'PERIOD_NOT_EMPTY';end if;
 insert into ops.period(name,warmup_from,starts_at,scan_end,drain_end,origin) values(current_setting('p.name'),w,s,e,d,'new');
 insert into crypto_b7.schedule_origin(kind,since_at) values ('scan',s+interval '2 minutes'),('monitor',s+interval '5 minutes');
 end if;
 -- The plan is counted twice: from the slot view, and from the dates alone.
 select count(*) filter(where kind='scan'),count(*) filter(where kind='monitor') into n1,m1 from ops.slots;
 select count(*) filter(where extract(hour from h at time zone 'UTC') between 8 and 22 and extract(hour from h at time zone 'UTC')::int%2=0),count(*) into n2,m2 from generate_series(s,e-interval '1 hour',interval '1 hour') h;
 if n1<>n2 or m1<>m2 or n1=0 then raise exception 'BAD_GRID % % % %',n1,n2,m1,m2;end if;
end$$;
select 'OK slots scan='||count(*) filter(where kind='scan')||' monitor='||count(*) filter(where kind='monitor') from ops.slots;
commit;
