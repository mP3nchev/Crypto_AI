import { useRef, useEffect } from 'react';
import { fmt, stamp, type Report } from '../lib/reports';
export function PositionModal({
  p,
  tz,
  close,
}: {
  p: NonNullable<Report['detail']>;
  tz: string;
  close: () => void;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const el = ref.current!;
    el.showModal();
    return () => el.close();
  }, []);
  return (
    <dialog ref={ref} onCancel={close}>
      <div className="labelrow">
        <h2>
          {p.symbol} · {p.direction} · {p.timeframe}
        </h2>
        <button onClick={close}>Затвори</button>
      </div>
      <p>
        {p.version} · {p.regime} · {p.structure} · {p.cycle} · {p.volatility}
      </p>
      <p>
        Издаден {stamp(p.available_at, tz)} · Срок за вход {stamp(p.entry_expires_at, tz)}
      </p>
      <div className="states">
        {[
          ['Вход', p.e],
          ['Стоп', p.sl],
          ['TP1', p.tp1],
          ['TP2', p.tp2],
          ['TP3', p.tp3],
          ['Изпълнение', p.x],
          ['Бруто', p.gross],
          ['Нетно', p.pnl],
          ['Такси', p.fees],
          ['Funding', p.funding_usd],
        ].map(([k, v]) => (
          <div key={k}>
            {k}
            <b>{fmt(v as number | null, 6)}</b>
          </div>
        ))}
      </div>
      <p>
        Дялове {p.allocations.map((a) => a ?? 'N/A').join(' / ')}% · {p.status} · {p.data_status}{' '}
        {p.reason || ''} {p.book_review ? ' · Проверете ликвидността' : ''}
      </p>
      <h2>Хронология</h2>
      {p.events.map((e) => (
        <div className="labelrow" key={e.event_key}>
          <b>{e.event_key}</b>
          <span>{stamp(e.at_ms, tz)}</span>
          <span>
            {e.detail.reason}{' '}
            {e.detail.quantity != null
              ? fmt(e.detail.quantity, 6) + ' × ' + fmt(e.detail.price ?? e.detail.fill, 6)
              : ''}
          </span>
          <span>{fmt(e.net, 5)} USDT</span>
        </div>
      ))}
      {!p.events.length && <p>Няма записани събития.</p>}
    </dialog>
  );
}
