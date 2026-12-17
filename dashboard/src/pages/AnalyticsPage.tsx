import { useReport } from '../components/Layout';
import { fmt, pct, stamp, tone } from '../lib/reports';
export function AnalyticsPage() {
  const d = useReport();
  return (
    <>
      <section>
        <h2>Резултати по избрания разрез</h2>
        <div className="scroll">
          <table>
            <thead>
              <tr>
                {[
                  'Група',
                  'Сигнали',
                  'Активирани',
                  'Активация',
                  'Откази',
                  'Сделки',
                  'Win Rate',
                  'PF',
                  'Нетно',
                  'Общо R',
                  'Средно R',
                ].map((h) => (
                  <th key={h}>{h}</th>
                ))}
              </tr>
            </thead>
            <tbody>
              {d.groups.map((s) => (
                <tr key={s.label}>
                  <td>{s.label}</td>
                  <td>{s.signals}</td>
                  <td>{s.activated}</td>
                  <td>{pct(s.activation)}</td>
                  <td>{s.refusals}</td>
                  <td>
                    {s.trades}
                    {s.trades < 20 ? ' *' : ''}
                  </td>
                  <td>{pct(s.win_rate)}</td>
                  <td>{fmt(s.pf)}</td>
                  <td className={tone(s.net)}>{fmt(s.net)}</td>
                  <td>{fmt(s.total_r, 3)}</td>
                  <td>{fmt(s.expectancy_r, 3)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p>
          {d.groups.length
            ? '* Под 20 затворени сделки. UNKNOWN означава непълна история.'
            : 'Няма наблюдения за разреза.'}
        </p>
      </section>
      <section>
        <h2>Време до изпълнение · секунди</h2>
        <p>До вход от издаването. До всяка цел и стоп от входа. Недостигнатите нива се изключват.</p>
        <div className="scroll">
          <table>
            <thead>
              <tr>
                <th>Събитие</th>
                <th>Резолюция</th>
                <th>Брой</th>
                <th>Средно</th>
                <th>Медиана</th>
              </tr>
            </thead>
            <tbody>
              {d.times.map((t) => (
                <tr key={t.kind + t.resolution}>
                  <td>{t.kind}</td>
                  <td>{t.resolution}</td>
                  <td>{t.n}</td>
                  <td>{fmt(t.mean)}</td>
                  <td>{fmt(t.median)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {!d.times.length && <p>N/A</p>}
      </section>
      <section>
        <h2>График · UTC</h2>
        <p>
          Последен успешен монитор {stamp(d.health.last_ok, 'UTC')} · Достъп до RPC до{' '}
          {stamp(d.health.credential_expires, 'UTC')}
        </p>
        {d.jobs.length ? (
          <div className="scroll">
            <table>
              <thead>
                <tr>
                  {['Процес', 'Планиран старт', 'Статус', 'Секунди', 'Заявки', 'Повторения', 'Грешки'].map(
                    (h) => (
                      <th key={h}>{h}</th>
                    ),
                  )}
                </tr>
              </thead>
              <tbody>
                {d.jobs.map((j) => (
                  <tr key={j.due + j.kind}>
                    <td>{j.kind}</td>
                    <td>{stamp(j.due, 'UTC')}</td>
                    <td>{j.status}</td>
                    <td>{fmt(j.seconds)}</td>
                    <td>{fmt(j.requests, 0)}</td>
                    <td>{fmt(j.retries, 0)}</td>
                    <td>{fmt(j.errors, 0)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <p>Няма регистрирани автоматични стартирания.</p>
        )}
      </section>
    </>
  );
}
