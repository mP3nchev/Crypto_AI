'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {H,M,DAY,delay,A,L,hash,arms,diagnostics,universe,reconstruct,decisions,score,decode}=require('./engine.cjs');
const {limits,intervals,fingerprint,run}=require('./study.cjs');
const {trial}=require('./replay.cjs');
const T=Date.UTC(2025,0,1,8),start=T-8*H,end=start+4*DAY;
function fixture(T){
 const k=[],inputs={};let p=100;
 for(let i=0;i<1000;i++){
  const t=T-(1000-i)*2*H,v=100+Math.sin((i+920)*.27)*.9+Math.cos(i*.063)*.6+Math.max(0,i-919)*.18;
  const z=+v.toFixed(5);
  k.push([t,p,Math.max(z,p)+.16,Math.min(z,p)-.16,z,1000,t+2*H-1,1000*z]);p=z
 }
 const contracts=Array.from({length:7},(_,i)=>{
 const symbol='TEST'+i+'USDT',mult=7-i;
 const candles=k.map(b=>[...b.slice(0,5),b[5]*mult,b[6],b[7]*mult]);
 const short=(n,w)=>Array.from({length:n},(_,j)=>[T-(n-j)*w,p,p,p,p,10,T-(n-j-1)*w-1,10*p]);
 const fields={rsi_1h:58,stochrsi_k_1h:55,stochrsi_d_1h:50,macd_histogram_1h:.03,macd_value_1h:.06,macd_signal_1h:.03,ema_20_1h:p-1,ema_50_1h:p-2,atr_1h:1.25,bbw_1h:1.5,obv_1h:33,vwap_1h:p-.8,willr_15m:-30,rsi_15m:55};
 const indicators={};
 for(const [tf,spec] of Object.entries(A.SPEC)){
  const a=indicators[symbol+'_'+tf]={};
  for(const [name,map] of Object.entries(spec)){
   a[name]={timestamp:[T-(tf==='1h'?H:15*M)]};
   for(const [field,key] of map)a[name][key]=[fields[field]]
  }
 }
 inputs[symbol]={asOf:T,source:'TAAPI_V2',received_at:T+150000,indicators,
 klines:{'2h':candles,short:candles.slice(-20),'1h':short(12,H),'15m':short(1,15*M),'1m':short(1,M)},
 fresh:[0,1,2,3].map(j=>[T+j*M,p,p,p,T+Math.min(delay,(j+1)*M-1)]),
 book:{time:T+delay,bidPrice:p,askPrice:p+.001,bidQty:100,askQty:100,symbol}};
 return {symbol,contractType:'PERPETUAL',quoteAsset:'USDT',status:'TRADING',onboardDate:T-100*DAY,knownAt:T-H,
 delist:i===0?T:null,candles,filters:[{filterType:'PRICE_FILTER',tickSize:.00001},{filterType:'LOT_SIZE',stepSize:.001,minQty:.001},{filterType:'MIN_NOTIONAL',notional:5}]}
 });
 return {T,contracts,inputs,warmupStart:T-100*DAY,universeProof:'synthetic'}
}
function tapeFor(rows){
 const tape={bars:[],windows:[],funding:[],proofs:[]};
 for(const x of rows){
 const t=x.T+4*M,p=x.close_price;
 tape.windows.push([x.symbol,t,t+10*M]);
 for(let j=0;j<4;j++)for(const type of ['trade','mark']){
 const z=j>=2?p+6:p;
 tape.bars.push([x.symbol,type,t+j*M,z,z,z,z,1,z])
 }
 tape.funding.push([x.symbol,t+M,.0001,p])
 }
 return tape
}
function leanTest(rows,light){
 const same=a=>a.map(x=>{if(x.p)delete x.p.score_snapshot.source_hash;return x});
 for(const arm of arms)assert.deepEqual(same(decisions(rows,arm)),same(decisions(light,arm,'FULL','',true)));
 assert.equal(L.build(rows[0])[0].constructs.length,1);
 assert.equal(A.build(rows[0])[0].constructs.length,2);
}
const f=fixture(T),rows=reconstruct(f),tape=tapeFor(rows);
for(const t of [T,T+DAY,T+2*DAY]){
 const data=fixture(t);
 assert.deepEqual(universe(t,data.contracts).map(x=>x.symbol),[1,2,3,4,5].map(i=>'TEST'+i+'USDT'));
}
const later=structuredClone(f);
for(const c of later.contracts)c.candles.push([T,1,9999,1,1,0,T+2*H-1,1e15]);
assert.deepEqual(reconstruct(later),rows);
const gap=structuredClone(f);gap.contracts[1].candles.pop();
assert.throws(()=>reconstruct(gap),/SHORT_PAGE/);
const stale=structuredClone(f);stale.inputs.TEST1USDT.received_at=T+delay+1;
assert.throws(()=>reconstruct(stale),/UNVERIFIED_TAAPI/);
leanTest(rows,reconstruct(f,true));
if(process.env.B8_PROBES){
 const data=JSON.parse(fs.readFileSync(process.env.B8_PROBES));
 const probe=lean=>data.map(({r,i,input_hash})=>({...r,...decode(r,i,lean),input_hash,tier:1,fresh:[0,1,2,3].map(t=>[r.T+M*t,0,r.close_price,r.close_price,r.T+Math.min(delay,(t+1)*M-1)])}));
 leanTest(probe(false),probe(true));console.log('TASK55 masked local probe count',data.length)
}
assert.deepEqual(limits(0,100*DAY,'VALID'),[60*DAY,80*DAY]);
assert.deepEqual(limits(0,100*DAY,'OOS'),[80*DAY,100*DAY]);
assert.throws(()=>trial([],tape,start,end,'OOS','OBV'),/DEV_ONLY/);
const a={valid:true,clears:300,daily:Array.from({length:300},(_,i)=>i%5),positions:Array.from({length:300},(_,i)=>({status:'CLOSED',closed:i*DAY,R:i%7-2}))};
for(const n of [7,14]){
 const b={...a,daily:a.daily.map(()=>0)},r=intervals(a,b,0,n);
 assert.equal(r.status,'POSITIVE');assert.deepEqual(r,intervals(a,b,0,n));assert.equal(intervals(a,a,0,n).status,'INSUFFICIENT')
}
const frames=[{T,rows},{T:end-2*H,rows:[{T:end-2*H}]}];
const simulate=(name,mode='FULL',stress='',feed=tape)=>trial(frames,feed,start,end,'DEV',name,mode,stress);
const results={};
for(const mode of ['FULL','SELECTION'])for(const name of arms){
 const r=simulate(name,mode);
 assert.equal(r.valid,true,name+JSON.stringify(r.result));assert.equal(r.rows.length,5);assert.equal(r.daily.length,4);assert.deepEqual(r.daily.slice(1),[0,0,0]);
 results[mode+name]=r
}
for(const name of [...arms].reverse())assert.deepEqual(simulate(name),results['FULL'+name]);
assert.equal(results.FULLCASH.net,0);assert(results.FULLFIX.clears>0);assert(results.FULLCONTROL.clears>0);
const throughTrigger=simulate('FIX','FULL','TRIGGER');
for(const key of ['events','positions','daily','net'])assert.deepEqual(throughTrigger[key],results.FULLFIX[key],'SQL parity '+key);
const first=results.FULLFIX.positions.find(p=>p.status==='CLOSED');assert(first.funding!==0&&first.entry>=T+delay);
for(const name of diagnostics){
 const r=simulate(name);assert(r.valid,name+JSON.stringify(r.result));
 if(name==='2R')assert.deepEqual(r.positions.map(p=>[p.entry,p.qty]),results.FULLFIX.positions.map(p=>[p.entry,p.qty]));
}
assert(simulate('FIX','FULL','DOUBLE').net<results.FULLFIX.net);
assert.equal(simulate('FIX','FULL','LATE').rows[0].available,T+delay+M);
assert.equal(simulate('FIX','FULL','',{...tape,windows:[]}).valid,false);
assert.equal(simulate('FIX','FULL','',{...tape,bars:tape.bars.filter(x=>x[1]==='trade')}).daily,null);
const dir=fs.mkdtempSync(path.join(require('node:os').tmpdir(),'b8-'));
try{
 const write=(f,v)=>fs.writeFileSync(path.join(dir,f+'.json'),JSON.stringify(v));
 const manifest={start,end:start+20*DAY,id:'SYNTHETIC',inputs:{}};
 for(const part of ['DEV','VALID','OOS']){
 const [lo,hi]=limits(manifest.start,manifest.end,part);
 const data={frames:[],tape:{bars:[],windows:[],proofs:[],funding:[]}};
 for(let t=lo+8*H;t+delay+74*H+2*M<hi;t+=2*H)if(t%DAY>=8*H){
  const frame=fixture(t);
  if(t>lo+8*H && part==='DEV'){
    for(const c of frame.contracts)c.delist=t;
    frame.inputs={};for(const c of frame.contracts)c.candles=[]
  }
  data.frames.push(frame);const block=tapeFor(reconstruct(frame));for(const k in block)data.tape[k].push(...block[k])
 }
 manifest.inputs[part]=hash(data);write(part+'-input',data)
 }
 write('manifest',manifest);
 assert.throws(()=>run(dir,'OOS'),/ENOENT/);
 for(const part of ['DEV','VALID','LOCK','OOS'])run(dir,part,'FIX');
 assert.throws(()=>run(dir,'OOS'),/EEXIST/);
}finally{fs.rmSync(dir,{recursive:true,force:true})}
console.log('IT13 synthetic replay, diagnostics, arm order, splits, seed, one-use lock and TASK55 passed',fingerprint())
