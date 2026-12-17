'use strict';
const fs=require('node:fs'),{execFileSync}=require('node:child_process');
const {hash,check,DAY,H,M,delay,decisions,arms,diagnostics}=require('./engine.cjs');
const source=fs.readFileSync(__dirname+'/replay.sql','utf8');
function replay(id,arm,rows,tape,finish,stress=''){
 check(/^b8_test[0-9_]*$/.test(process.env.PGDATABASE)&&['127.0.0.1','localhost','::1'].includes(process.env.PGHOST),'USE_LOCAL_TEST_DB');
 const signals=rows.filter(x=>x.p);
 for(const x of signals)check([x.step,x.min,x.notional].every(v=>+v>0)&&x.available>x.T&&x.available<=x.T+45*M,'BAD_CONTRACT');
 const j={id,arm,finish,parity:stress==='TRIGGER',slip:stress==='DOUBLE'?.001:.0005};
 let input="begin; create temp table input(j jsonb); insert into input values (convert_from(decode('"+Buffer.from(JSON.stringify(j)).toString('hex')+"','hex'),'UTF8')::jsonb);\ncreate temp table dataset(kind text,x jsonb);\ncopy dataset from stdin;\n";
 for(const k of ['bars','windows','proofs','funding','signals'])for(const x of (k==='signals'?signals:tape[k]||[])){
  input+=k+'\t'+JSON.stringify(x).replaceAll('\\','\\\\')+'\n'
 }
 input+='\\.\n'+source;
 const [result,data]=execFileSync('psql',['-XAtq','-v','ON_ERROR_STOP=1'],{input,encoding:'utf8',maxBuffer:128*1024*1024}).trim().split('\n').map(l=>JSON.parse(l));
 check(data.positions.length===signals.length,'INGEST_COUNT');
 return {id,result,...data}
}
function report(run,start,end){
 const daily=Array(Math.ceil((end-start)/DAY)).fill(0);
 for(const [t,k,s,d] of run.events){
 const v=k==='OPENED'?-Number(d.fee??d.entry_fee):Number(d.cash??0);
 if(!v)continue;
 check(t>=start&&t<end,'CASH_OUTSIDE_WINDOW');daily[Math.floor((t-start)/DAY)]+=v
 }
 const done=run.positions.filter(x=>x.status==='CLOSED'),pending=run.positions.filter(x=>!['CLOSED','EXPIRED','SKIPPED','REJECTED'].includes(x.status));
 const total=a=>a.reduce((s,x)=>s+x,0),pnl=done.map(x=>+x.pnl),loss=-total(pnl.filter(x=>x<0));
 const valid=['EMPTY','OK'].includes(run.result.status)&&!pending.length;
 if(valid)check(Math.abs(total(daily)-total(pnl))<.000001,'LEDGER_MISMATCH');
 let peak=1000,dd=0;for(const [,v] of run.equity){peak=Math.max(peak,v);dd=Math.max(dd,1-v/peak)}
 const buckets={};for(const p of done){
 const k=[p.side,p.regime,Math.floor(p.score/10)*10].join('/');
 const b=buckets[k]??={n:0,net:0};b.n++;b.net+=p.pnl
 }
 return {...run,valid,daily:valid?daily:null,buckets,clears:done.length,net:valid?total(pnl):null,meanR:valid&&done.length?total(done.map(p=>p.R))/done.length:null,dd:valid?dd:null,pf:valid&&loss>0?total(pnl.filter(x=>x>0))/loss:null}
}
function trial(frames,tape,start,end,part,arm,mode='FULL',stress='',omit=''){
 check(arms.includes(arm)||part.endsWith('DEV')&&diagnostics.includes(arm),'DEV_ONLY');
 const rows=frames.filter(f=>f.T>=start&&f.T+delay+74*H+2*M<end)
 .flatMap(f=>decisions(f.rows.filter(x=>x.symbol!==omit),arm,mode,stress));
 const id=[part,mode,arm,stress||'NORMAL',hash([start,end,omit]).slice(0,12)].join('_');
 const r=report(replay(id,arm,rows,tape,end,stress),start,end);
 return {...r,rows}
}
module.exports={replay,report,trial};
