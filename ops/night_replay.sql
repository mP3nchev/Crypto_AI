-- R part of T10: the recorded starts and the recorded market, first to the chosen moment, then in the steps of the Monitor through the night.
\set ON_ERROR_STOP on
set default_transaction_read_only=off;
begin;
create temp table steps as select until_ms from crypto_b5.paper_monitor_runs where not probe and finished_at is not null and until_ms>:lo and until_ms<=:hi union select :lo union select :hi;
create temp table born as select signal_id from crypto_b5.paper_positions where run_id='b4' and status<>'REJECTED' and first_ms<=:hi;
create temp table skipped as select run_id,signal_id from crypto_skip.paper_positions where first_ms<=:hi;
set local session_replication_role=replica;
delete from crypto_b5.paper_positions; delete from crypto_b5.paper_position_events; delete from crypto_b5.paper_equity; delete from crypto_b5.unresolved;
delete from crypto_skip.paper_positions; delete from crypto_skip.paper_position_events; delete from crypto_skip.paper_equity; delete from crypto_skip.unresolved;
update crypto_b5.paper_config set balance=initial_capital,cursor_ms=null,paused=null,enabled=true where run_id='b4'; update crypto_skip.paper_config set balance=initial_capital,cursor_ms=null,paused=null;
insert into crypto_b5.paper_positions select r.* from crypto_b5.run_origin o join born using(signal_id) cross join lateral jsonb_populate_record(null::crypto_b5.paper_positions,o.initial_state) r;
insert into crypto_skip.paper_positions select r.* from crypto_b5.run_origin o join skipped s using(signal_id) cross join lateral jsonb_populate_record(null::crypto_skip.paper_positions,o.initial_state||jsonb_build_object('run_id',s.run_id)) r;
set local session_replication_role=origin;
do $$declare s bigint; r record; x jsonb; begin
 if (select count(*) from born)=0 or (select count(*) from born)<>(select count(*) from crypto_b5.paper_positions) or (select count(*) from skipped)<>(select count(*) from crypto_skip.paper_positions) then raise exception 'NOT_PROVEN a position has no recorded start';end if;
 for s in select until_ms from steps order by 1 loop
 x:=crypto_b5.advance_portfolio('b4',s); if x->>'status' not in ('OK','EMPTY') then raise exception 'STEP % %',s,x;end if;
 for r in select run_id from crypto_skip.paper_config join skipped using(run_id) loop x:=crypto_skip.advance_portfolio(r.run_id,s); if x->>'status' not in ('OK','EMPTY') then raise exception 'SKIP STEP % %',s,x;end if;end loop;
 end loop;
end$$;
commit;
