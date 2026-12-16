begin;
-- TASK-29. Replay of confirmed snapshots. The caller advances a UTC simulation clock.
-- Half-open entry window. No substitution of server time and no backdating.
create function crypto_b4.replay_at(virtual_clock timestamptz)
returns setof crypto_b4.issued
language sql stable strict security invoker set search_path='' as $$
 select i.* from crypto_b4.issued i
 where i.decision_at <= i.available_at
   and i.available_at <= virtual_clock and virtual_clock < i.entry_expires_at
 order by i.available_at,i.scan_cycle_id,i.symbol
$$;
revoke all on function crypto_b4.replay_at(timestamptz) from public,anon,authenticated;
commit;
