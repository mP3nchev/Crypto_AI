-- A1 F1-02. A clean period blocks the first scan until a real Monitor run has succeeded.
-- claim() is called with the schedule flag off, so the test does not depend on the time of day.
\set ON_ERROR_STOP on
set plpgsql.check_asserts=on;
begin;
do $$
declare t bigint:=crypto_b5.ms(date_trunc('minute',clock_timestamp())-interval '5 minutes'); p jsonb; r jsonb; m jsonb;
begin
 p:=jsonb_build_object('scan_cycle_id','b4:USDM:2h:'||t,'T',t,'b7_owner','test');
 assert crypto_b7.claim(p)='MONITOR_DELAYED','a clean period must block';
 perform crypto_b2.dispatch('{"op":"paper_get_monitor_targets","probe":true}');
 assert crypto_b7.claim(p)='MONITOR_DELAYED','a probe must not unblock';
 m:=crypto_b2.dispatch('{"op":"paper_get_monitor_targets","probe":false}');
 assert crypto_b7.claim(p)='MONITOR_DELAYED','an open job must not unblock';
 r:=crypto_b2.dispatch(jsonb_build_object('op','paper_evaluate_positions','job',m->>'job'));
 assert r->>'status'='EMPTY' and (r->>'errors')::int=0,r::text;
 assert (select not delayed from crypto_b7.paper_health_v where run_id='b4');
 assert crypto_b7.claim(p)='CLAIMED';
 assert not exists(select from crypto_b5.paper_positions) and (select balance=1000 and initial_capital=1000 from crypto_b5.paper_config where run_id='b4');
 raise notice 'PASS A1 first scan needs a successful monitor';
end$$;
rollback;
