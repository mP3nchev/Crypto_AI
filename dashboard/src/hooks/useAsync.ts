import { useCallback, useContext, useEffect, useState } from 'react';
import { RefreshContext } from './refresh';

export interface AsyncState<T> {
  data: T | undefined;
  error: Error | null;
  loading: boolean;
  reload: () => void;
}

/**
 * Runs `fn` when `key` changes and on every global refresh tick; no key means "not yet".
 * Within one `scope` (the period) the previous data stays while the next is loading. Data of another scope is never given out,
 * not even for one render, and a late answer to an earlier key is dropped.
 */
export function useAsync<T>(fn: () => Promise<T>, key: string | null, scope: string | null = key): AsyncState<T> {
  const { tick } = useContext(RefreshContext);
  const [local, setLocal] = useState(0);
  const [got, setGot] = useState<{ scope: string; data: T }>();
  const [end, setEnd] = useState<{ run: string; error: Error | null }>();
  const run = key === null ? null : JSON.stringify([key, scope, tick, local]);

  useEffect(() => {
    if (run === null || scope === null) return;
    let current = true;
    fn().then(
      (data) => { if (current) { setGot({ scope, data }); setEnd({ run, error: null }); } },
      (e: unknown) => { if (current) setEnd({ run, error: e instanceof Error ? e : new Error(String(e)) }); },
    );
    return () => { current = false; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [run]);

  const reload = useCallback(() => setLocal((n) => n + 1), []);
  const done = end?.run === run;
  return { data: got && got.scope === scope ? got.data : undefined, error: done ? end!.error : null, loading: !done, reload };
}
