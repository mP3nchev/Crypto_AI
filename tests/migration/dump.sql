-- The financial result as text, one line per row, every column. Left out by name: the notes DATA_GAP and AMBIGUOUS of an hour whose data came
-- later (the product leaves them out as well, crypto_b5.paper_recompute_position), and `cursor_ms`, how far the Monitor had read.
select 'position '||(to_jsonb(p)-'cursor_ms')::text from crypto_b5.paper_positions p where status<>'REJECTED' order by signal_id collate "C";
select 'event '||(to_jsonb(e))::text from crypto_b5.paper_position_events e where event_key not like 'DATA_GAP:%' and event_key<>'AMBIGUOUS' order by signal_id collate "C",event_key collate "C";
select 'equity '||(to_jsonb(e))::text from crypto_b5.paper_equity e order by run_id collate "C",as_of;
select 'account '||jsonb_build_object('run',run_id,'balance',balance,'cursor',cursor_ms)::text from crypto_b5.paper_config order by run_id collate "C";
select 'skip position '||(to_jsonb(p)-'cursor_ms')::text from crypto_skip.paper_positions p order by signal_id collate "C";
select 'skip event '||(to_jsonb(e))::text from crypto_skip.paper_position_events e where event_key not like 'DATA_GAP:%' and event_key<>'AMBIGUOUS' order by signal_id collate "C",event_key collate "C";
select 'skip equity '||(to_jsonb(e))::text from crypto_skip.paper_equity e order by run_id collate "C",as_of;
select 'skip account '||jsonb_build_object('run',run_id,'balance',balance)::text from crypto_skip.paper_config order by run_id collate "C";
