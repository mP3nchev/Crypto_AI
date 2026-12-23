import { useContext, useState } from 'react';
import { NavLink, Outlet, useLocation, useOutletContext, useSearchParams } from 'react-router-dom';
import { RefreshContext } from '../hooks/refresh';
import { useAsync } from '../hooks/useAsync';
import { choosePeriod, explain, isLive, logout, periods, report, reportParams, reportUrl, type ApiError } from '../lib/api';
import { stamp, type Report } from '../lib/reports';
import { FilterBar } from './FilterBar';
import { PositionModal } from './PositionModal';
export const useReport = () => useOutletContext<Report>();
/** The name of the chosen period, for the page that reads its own report. */
export const usePeriod = () => useOutletContext<string>();
const day = (t: string) => t.slice(0, 10).split('-').reverse().join('.');
const links = [
  ['/', 'Преглед'],
  ['/positions', 'Позиции'],
  ['/calendar', 'Календар'],
  ['/analytics', 'Анализи'],
  ['/skipped', 'Пропуснати'],
];
export function Layout({ username, signedOut }: { username: string; signedOut: () => void }) {
  const skipped = useLocation().pathname.replace(/\/$/, '') === '/skipped';
  const { refresh } = useContext(RefreshContext),
    [sp, set] = useSearchParams();
  const { p_tz: tz } = reportParams(sp);
  const all = useAsync(periods, 'periods');
  const period = all.data && choosePeriod(all.data, sp.get('period'));
  const { data: d, error, loading } = useAsync(
    () => report(period!.name, sp),
    period && !skipped ? reportUrl(period.name, sp) : null,
    period?.name ?? null,
  );
  const [leaving, setLeaving] = useState('');
  function leave() {
    setLeaving('');
    // Without an answer the session is still open, so the page does not say otherwise.
    logout().then(signedOut, (e: ApiError) => (e.status === 401 ? signedOut() : setLeaving(`Изходът не е завършен. ${explain(e)}`)));
  }
  function change(name: string) {
    // What was chosen inside one period means nothing in another one.
    const x = new URLSearchParams(sp);
    for (const k of ['run', 'v', 'asset', 'from', 'to', 'month', 'page', 'id']) x.delete(k);
    x.set('period', name);
    set(x);
  }
  const q = new URLSearchParams(sp);
  q.delete('id');
  q.delete('page');
  const h = d?.health,
    live = Boolean(period && isLive(period)); // an archive has no Monitor that could be late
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
            <button onClick={leave} title={username}>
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
        {leaving && <p role="alert" className="warn">{leaving}</p>}
        <div className="labelrow">
          <label className="period">
            Период
            <select value={period?.name ?? ''} onChange={(e) => change(e.target.value)} disabled={!all.data?.length}>
              {!period && <option value="">—</option>}
              {all.data?.map((p) => (
                <option key={p.name} value={p.name}>
                  {p.name} · {day(p.starts_at)} – {day(p.drain_end)}
                  {isLive(p) ? '' : ' · архив'}
                </option>
              ))}
            </select>
          </label>
          {period && !isLive(period) && <strong className="archived">Архивен период · данните не се променят</strong>}
        </div>
        {!all.data ? (
          all.error ? <p role="alert" className="warn">{explain(all.error)}</p> : <p role="status">Зареждане…</p>
        ) : !period ? (
          <p role="alert" className="warn">{all.data.length ? 'Избраният период не съществува. Изберете друг.' : 'Още няма периоди.'}</p>
        ) : skipped ? <Outlet key={period.name} context={period.name} /> : <>
        <div className="labelrow">
          <strong>Портфейл · USDT</strong>
          <span>
            Обработено до {stamp(h?.last_processed ?? null, tz)} · {tz}
          </span>
        </div>
        <FilterBar data={d} />
        {error ? (
          <p role="alert" className="warn">
            Отчетът е недостъпен. {explain(error)}
          </p>
        ) : loading || !d || !h ? (
          <p role="status">Зареждане…</p>
        ) : (
          <>
            {((live && (h.delayed || h.missed_31d > 0)) || h.gaps > 0 || h.unresolved > 0 || h.paused) && (
              <div className="warn" role="alert">
                {live && h.delayed ? 'Мониторът изостава. Новите сканирания са спрени. ' : ''}
                {h.paused || ''} Пропуски {h.gaps} · Неясни {h.unresolved}
                {live ? ` · Пропуснати стартирания за 31 дни ${h.missed_31d}` : ''}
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
