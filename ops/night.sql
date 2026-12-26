-- The financial result as text with the time of each row, so that rows after the common cursor can be told apart.
select 'position '||(to_jsonb(p)-'cursor_ms')::text from crypto_b5.paper_positions p order by signal_id collate "C";
select 'event '||to_jsonb(e)::text from crypto_b5.paper_position_events e order by signal_id collate "C",event_key collate "C";
select 'equity '||to_jsonb(e)::text from crypto_b5.paper_equity e order by run_id collate "C",as_of;
select 'account '||jsonb_build_object('run_id',run_id,'balance',balance,'cursor_ms',cursor_ms,'paused',paused)::text from crypto_b5.paper_config order by run_id collate "C";
select 'skip_position '||(to_jsonb(p)-'cursor_ms')::text from crypto_skip.paper_positions p order by signal_id collate "C";
select 'skip_event '||to_jsonb(e)::text from crypto_skip.paper_position_events e order by signal_id collate "C",event_key collate "C";
select 'skip_equity '||to_jsonb(e)::text from crypto_skip.paper_equity e order by run_id collate "C",as_of;
select 'skip_account '||jsonb_build_object('run_id',run_id,'balance',balance,'cursor_ms',cursor_ms,'paused',paused)::text from crypto_skip.paper_config order by run_id collate "C";
