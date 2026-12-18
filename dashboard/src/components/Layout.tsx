import { useContext } from 'react';
import { NavLink, Outlet, useLocation, useOutletContext, useSearchParams } from 'react-router-dom';
import { RefreshContext } from '../hooks/refresh';
import { useAsync } from '../hooks/useAsync';
import { report, reportParams } from '../lib/api';
import { stamp, type Report } from '../lib/reports';
import { supabase } from '../lib/supabase';
import { FilterBar } from './FilterBar';
import { PositionModal } from './PositionModal';
export const useReport = () => useOutletContext<Report>();
const links = [
  ['/', 'Преглед'],
  ['/positions', 'Позиции'],
  ['/calendar', 'Календар'],
  ['/analytics', 'Анализи'],
  ['/skipped', 'Пропуснати'],
];
export function Layout({ email }: { email: string | null }) {
  const skipped = useLocation().pathname.replace(/\/$/, '') === '/skipped';
  const { refresh } = useContext(RefreshContext),
    [sp, set] = useSearchParams();
  const { p_tz: tz } = reportParams(sp);
  const { data: d, error, loading } = useAsync(() => report(sp), [sp.toString()]);
  const q = new URLSearchParams(sp);
  q.delete('id');
  q.delete('page');
  const h = d?.health;
  return (
    <div className="b7">
      <header>
        <div className="shell top">
          <div className="brand">
            <i className="fa-solid fa-wave-square" /> Crypto AI <b>Симулация</b>
          </div>
          <div className="actions">
            <button onClick={refresh} aria-label="Обнови">
              <i className="fa-solid fa-rotate" />
            </button>
            <button onClick={() => void supabase?.auth.signOut({ scope: 'local' })} title={email || ''}>
              Изход
            </button>
          </div>
        </div>
        <nav className="shell">
          {links.map(([to, label]) => (
            <NavLink key={to} to={{ pathname: to, search: q.toString() }} end>
              {label}
            </NavLink>
          ))}
        </nav>
      </header>
      <main className="shell">
        {skipped ? <Outlet /> : <>
        <div className="labelrow">
          <strong>Портфейл · USDT</strong>
          <span>
            Обработено до {stamp(h?.last_processed ?? null, tz)} · {tz}
          </span>
        </div>
        <FilterBar data={d} />
        {error ? (
          <p role="alert" className="warn">
            Отчетът е недостъпен. Проверете разрешенията и филтрите.
          </p>
        ) : loading || !d || !h ? (
          <p role="status">Зареждане…</p>
        ) : (
          <>
            {(h.delayed || h.gaps > 0 || h.unresolved > 0 || h.paused || h.missed_31d > 0) && (
              <div className="warn" role="alert">
                {h.delayed ? 'Мониторът изостава. Новите сканирания са спрени. ' : ''}
                {h.paused || ''} Пропуски {h.gaps} · Неясни {h.unresolved} · Пропуснати стартирания за 31 дни{' '}
                {h.missed_31d}
              </div>
            )}
            <Outlet context={d} />
            {d.detail && (
              <PositionModal
                p={d.detail}
                tz={tz}
                close={() => {
                  const x = new URLSearchParams(sp);
                  x.delete('id');
                  set(x, { replace: true });
                }}
              />
            )}
          </>
        )}
        </>}
        <footer>Тестови средства · Само за четене · Без борсови поръчки</footer>
      </main>
    </div>
  );
}
