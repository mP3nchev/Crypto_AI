-- What was recorded up to one moment: events, equity, and the positions that were closed by then.
-- Hours without a position get their equity only with the next signal, so equity is compared up to the cursor of the repetition (:eq).
select 'event '||to_jsonb(e)::text from crypto_b5.paper_position_events e where at_ms<=:hi and event_key not like 'DATA_GAP:%' and event_key<>'AMBIGUOUS' order by signal_id collate "C",event_key collate "C";
select 'equity '||to_jsonb(e)::text from crypto_b5.paper_equity e where as_of<=:eq order by run_id collate "C",as_of;
select 'position '||(to_jsonb(p)-'cursor_ms')::text from crypto_b5.paper_positions p where closed_ms<=:hi order by signal_id collate "C";
select 'skip_event '||to_jsonb(e)::text from crypto_skip.paper_position_events e where at_ms<=:hi and event_key not like 'DATA_GAP:%' and event_key<>'AMBIGUOUS' order by signal_id collate "C",event_key collate "C";
select 'skip_equity '||to_jsonb(e)::text from crypto_skip.paper_equity e where as_of<=:hi order by run_id collate "C",as_of;
select 'skip_position '||(to_jsonb(p)-'cursor_ms')::text from crypto_skip.paper_positions p where closed_ms<=:hi order by signal_id collate "C";
