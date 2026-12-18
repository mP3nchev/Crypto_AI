import {useState} from 'react';
import {useSearchParams} from 'react-router-dom';
import {useAsync} from '../hooks/useAsync';
import {requireClient} from '../lib/supabase';
import {fmt,pct,tone,stamp} from '../lib/reports';
import {summarize,type Shadow} from '../lib/skipped';

export function SkippedPage(){
 const [sp]=useSearchParams(),tz=sp.get('tz')==='UTC'?'UTC':'Europe/Sofia';
 const [asset,setAsset]=useState(''),[side,setSide]=useState(''),[reason,setReason]=useState('');
 const {data,error,loading}=useAsync(async()=>{
   const r=await requireClient().rpc('crypto_skip_report');
   if(r.error)throw r.error;
   return r.data as {last:string|null;rows:Shadow[]};
 },[]);
 if(error)return <p role="alert" className="warn">Отчетът за пропуснатите сигнали е недостъпен.</p>;
 if(!data)return <p role="status">Зареждане…</p>;
 const rows=data.rows.filter(x=>(!asset||x.symbol===asset)&&(!side||String(x.side)===side)&&(!reason||x.original===reason));
 const s=summarize(rows);
 const cards=[['Пропуснати',s.total],['Приключили',s.done],['Печеливши',pct(s.winRate)],['Сбор нетно · USDT',fmt(s.net,4)],
 ['Отворени',s.open],['Чакащи',s.pending],['Изтекли',s.expired],['За проверка',s.unclear]];
 return <>
 <div className="labelrow"><strong>Пропуснати сигнали · b4</strong><span>{loading?'Обновяване…':stamp(data.last,tz)} · {tz}</span></div>
 <h2>Какво би станало при отделен вход?</h2>
 <p>Всеки SKIPPED сигнал се проверява самостоятелно с 1 000 USDT и първоначалните му нива. Резултатите не променят основния баланс. Сборът включва само затворените симулации и не показва доходност на общ портфейл.</p>
 <div style={{display:'flex',gap:12,flexWrap:'wrap'}}>
 <label>Договор<select value={asset} onChange={e=>setAsset(e.target.value)}><option value="">Всички</option>{[...new Set(data.rows.map(x=>x.symbol))].sort().map(v=><option key={v}>{v}</option>)}</select></label>
 <label>Посока<select value={side} onChange={e=>setSide(e.target.value)}><option value="">Всички</option><option value="1">LONG</option><option value="-1">SHORT</option></select></label>
 <label>Причина за пропуск<select value={reason} onChange={e=>setReason(e.target.value)}><option value="">Всички</option>{[...new Set(data.rows.map(x=>x.original))].map(v=><option key={v}>{v}</option>)}</select></label>
 </div>
 <div className="metrics">{cards.map(([k,v])=><section key={k}><small>{k}</small><strong>{v}</strong></section>)}</div>
 <p>Печалби {s.wins} · Загуби {s.losses} · Средно {fmt(s.avg,4)} USDT · Средно {fmt(s.meanR,3)} R</p>
 {s.unclear>0&&<p className="warn">Има сигнали с липсващи данни или неясен резултат. Те са изключени от приключилите.</p>}
 <section><h2>По сигнали</h2><p>BUSY_SYMBOL означава, че вече е имало позиция или чакащ вход за същия договор.</p>
 {rows.length===0?<p>Няма сигнали за този избор.</p>:<div className="scroll"><table>
 <thead><tr>{['Сигнал','Договор','Посока','Симулация','Изход / причина','TP','Нетно USDT','R','Вход','Стоп','Цели','Причина за пропуск','Време на вход','Затворена','Проверено до'].map(k=><th key={k}>{k}</th>)}</tr></thead>
 <tbody>{rows.map(x=><tr key={x.id}><td>{stamp(x.time,tz)}</td><td>{x.symbol}</td><td>{x.side===1?'LONG':'SHORT'}</td><td>{x.status}</td><td>{x.reason||'—'}</td><td>{x.hits}/3</td>
 <td className={tone(x.pnl)}>{x.status==='CLOSED'?fmt(x.pnl,4):'—'}</td><td>{x.status==='CLOSED'?fmt(x.r,3):'—'}</td>
 <td>{x.e}</td><td>{x.sl}</td><td>{[x.tp1,x.tp2,x.tp3].join(' / ')}</td><td>{x.original}</td>
 <td>{stamp(x.entered,tz)}</td><td>{stamp(x.closed,tz)}</td><td>{stamp(x.cursor,tz)}</td></tr>)}</tbody></table></div>}
 </section></>;
}
