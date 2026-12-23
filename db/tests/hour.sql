-- One hour of the three schedules: Scanner at HH:02 of the 2 hour grid, Monitor at HH:05, SKIPPED at HH:10.
\set ON_ERROR_STOP on
create function t.hour(h timestamptz) returns void language plpgsql as $$
declare n int:=extract(epoch from h)::bigint/3600; hh int:=extract(hour from h at time zone 'UTC');
begin
 if hh between 8 and 22 and hh%2=0 and h>=timestamptz '2026-12-17 16:00Z' and h<timestamptz '2027-01-16 16:00Z' then perform tclock.set(h+interval '2 minutes 20 seconds');perform t.scan();end if;
 -- Every 17th hour the Monitor loses pages, every 23rd hour it does not run at all.
 if n%23<>0 then perform tclock.set(h+interval '5 minutes 8 seconds');perform t.monitor(n%17=0);if n%5=0 then perform t.monitor();end if;end if;
 perform tclock.set(h+interval '10 minutes 5 seconds');
 insert into t.log(at,step,r) values(h,'skip '||t.mode(n),rpc.skip_hour(t.mode(n))::text);
 if n%60=0 then perform t.reports();end if;
end$$;
