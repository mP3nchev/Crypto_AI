-- R, the exact repetition for T3, T4 and T5: the recorded start of every position and the recorded market, through the engine of this database.
-- Afterwards the same tables are dumped as text, history and repetition with the same query.
\set ON_ERROR_STOP on
begin;
create temp table finish as select 'b4' rid,cursor_ms from crypto_b5.paper_config where run_id='b4' union all select run_id,cursor_ms from crypto_skip.paper_config;
create temp table born as select signal_id from crypto_b5.paper_positions where run_id='b4' and status<>'REJECTED';
create temp table skipped as select run_id,signal_id from crypto_skip.paper_positions;
set local session_replication_role=replica;
delete from crypto_b5.paper_positions; delete from crypto_b5.paper_position_events; delete from crypto_b5.paper_equity; delete from crypto_b5.unresolved;
delete from crypto_skip.paper_positions; delete from crypto_skip.paper_position_events; delete from crypto_skip.paper_equity; delete from crypto_skip.unresolved;
update crypto_b5.paper_config set balance=initial_capital,cursor_ms=null,paused=null,enabled=true where run_id='b4'; update crypto_skip.paper_config set balance=initial_capital,cursor_ms=null,paused=null;
insert into crypto_b5.paper_positions select r.* from crypto_b5.run_origin o join born using(signal_id) cross join lateral jsonb_populate_record(null::crypto_b5.paper_positions,o.initial_state) r;
insert into crypto_skip.paper_positions select r.* from crypto_b5.run_origin o join skipped s using(signal_id) cross join lateral jsonb_populate_record(null::crypto_skip.paper_positions,o.initial_state||jsonb_build_object('run_id',s.run_id)) r;
set local session_replication_role=origin;
do $$begin if (select count(*) from born)=0 or (select count(*) from born)<>(select count(*) from crypto_b5.paper_positions) or (select count(*) from skipped)<>(select count(*) from crypto_skip.paper_positions) then raise exception 'NOT_PROVEN a position has no recorded start';end if;end$$;
select 'main '||(crypto_b5.advance_portfolio('b4',cursor_ms)->>'status') from finish where rid='b4' and cursor_ms is not null;
select 'skip '||count(*) from finish f where rid<>'b4' and cursor_ms is not null and crypto_skip.advance_portfolio(rid,cursor_ms) is not null;
commit;
