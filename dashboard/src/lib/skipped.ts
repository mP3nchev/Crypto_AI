export type Shadow = {
  id:string; symbol:string; side:number; time:string; status:string; original:string; reason:string|null;
  e:number; sl:number; tp1:number; tp2:number; tp3:number; hits:number; entered:number|null;
  pnl:number|null; gross:number; r:number|null; closed:number|null; cursor:number|null;
};
export function summarize(rows:Shadow[]) {
  const done=rows.filter(x=>x.status==='CLOSED' && x.pnl!=null && Number.isFinite(x.pnl));
  const wins=done.filter(x=>x.pnl!>0).length,losses=done.filter(x=>x.pnl!<0).length;
  const sum=done.reduce((s,x)=>s+x.pnl!,0);
  const count=(...states:string[])=>rows.filter(x=>states.includes(x.status)).length;
  return {total:rows.length,done:done.length,wins,losses,winRate:done.length?100*wins/done.length:null,
    net:done.length?sum:null,avg:done.length?sum/done.length:null,
    meanR:done.length&&done.every(x=>x.r!=null)?done.reduce((s,x)=>s+x.r!,0)/done.length:null,
    open:count('OPEN'),pending:count('PENDING','WAITING','QUEUED'),expired:count('EXPIRED'),
    unclear:count('AMBIGUOUS','DATA_GAP','ERROR')};
}
