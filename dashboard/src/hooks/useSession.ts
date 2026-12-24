import { useCallback, useEffect, useState } from 'react';
import { ApiError, explain, readSession, SESSION_EXPIRED_EVENT } from '../lib/api';

export type SessionState =
  | { status: 'loading' }
  | { status: 'unavailable'; message: string }
  | { status: 'signed-out'; expired: boolean }
  | { status: 'signed-in'; username: string };

/** The cookie is not visible to scripts: only the API knows whether there is a session. */
export function useSession(): { session: SessionState; check: () => Promise<void>; signedOut: () => void } {
  const [session, setSession] = useState<SessionState>({ status: 'loading' });
  const check = useCallback(
    () =>
      readSession().then(
        ({ username }) => setSession({ status: 'signed-in', username }),
        (e: unknown) => setSession(e instanceof ApiError && e.status === 401 ? { status: 'signed-out', expired: false } : { status: 'unavailable', message: explain(e) }),
      ),
    [],
  );
  const signedOut = useCallback(() => setSession({ status: 'signed-out', expired: false }), []);
  useEffect(() => {
    void check();
    const onExpired = () => setSession({ status: 'signed-out', expired: true });
    window.addEventListener(SESSION_EXPIRED_EVENT, onExpired);
    return () => window.removeEventListener(SESSION_EXPIRED_EVENT, onExpired);
  }, [check]);
  return { session, check, signedOut };
}
