'use strict';
const fs=require('node:fs'),path=require('node:path');
const {DAY,H,M,check,delay,hash,arms,diagnostics,reconstruct}=require('./engine.cjs');
const {trial}=require('./replay.cjs');
const plan={primary:'mean net R',versus:'MACD',seed:20261217,iterations:5000,blocks:[7,14],minBlocks:10,delay,
stress:['DOUBLE','LATE','EXCLUDE'],arms,diagnostics,version:'B8.1',noOrders:true};
function intervals(r,b,start,n,seed=plan.seed){
 const missing={days:n,status:'INSUFFICIENT'};
 if(!r.valid||!b.valid||r.daily.length!==b.daily.length)return missing;
 const size=r.daily.length;
 if(Math.floor(size/n)<plan.minBlocks||!r.clears)return missing;
 let state=seed>>>0;
 const rand=()=>((state=(Math.imul(state,1664525)+1013904223)>>>0)/4294967296);
 const daily=r.daily.map((x,i)=>[0,0,x-b.daily[i]]);
 for(const z of r.positions.filter(x=>x.status==='CLOSED')){
  const ix=Math.floor((z.closed-start)/DAY);check(daily[ix]&&Number.isFinite(z.R),'BAD_CLOSE');
  daily[ix][0]+=z.R;daily[ix][1]++
 }
 const rs=[],ds=[];
 for(let i=0;i<plan.iterations;i++){
  let sum=0,count=0,d=0;
  for(let j=0;j<size;j+=n){
   const off=Math.floor(rand()*size);
   for(let k=0;k<n&&j+k<size;k++){
    const [v,c,a]=daily[(off+k)%size];sum+=v;count+=c;d+=a
   }
  }
  if(!count)return missing;
  rs.push(sum/count);ds.push(d/size);
 }
 function ci(a){a.sort((x,y)=>x-y);return [a[Math.floor(.025*a.length)],a[Math.ceil(.975*a.length)-1]]}
 const R=ci(rs),delta=ci(ds);
 const status=[R,delta].some(([lo,hi])=>lo<=0&&hi>=0)?'INSUFFICIENT':[R,delta].every(([lo])=>lo>0)?'POSITIVE':'NONPOSITIVE';
 return {days:n,R,delta,status}
}
function limits(start,end,part){
 check(Number.isSafeInteger(start)&&Number.isSafeInteger(end)&&start%DAY===0&&end%DAY===0&&end>start,'DAY_RANGE');
 const n=(end-start)/DAY,i=['DEV','VALID','OOS'].indexOf(part);
 if(part==='FORWARD'||part==='TECH')return [start,end];
 check(i>=0,'PART');const a=[start,start+Math.floor(n*.6)*DAY,start+Math.floor(n*.8)*DAY,end];
 return [a[i],a[i+1]]
}
function fingerprint(){
 const files=['engine.cjs','study.cjs','replay.cjs','replay.sql','scanner.json','monitor.json','setup.sql','../batch4/risk.js','../batch4/registry.sql','../batch5/001_paper.sql','../batch5/002_isolate_probes.sql','../batch6/001_paper_outcomes.sql','../batch6/002_aggregate_windows.sql'];
 return hash([plan,files.map(p=>hash(fs.readFileSync(path.join(__dirname,p)))),hash(fs.readFileSync(require.resolve('alasql')))])
}
const exclusive=(file,obj)=>fs.writeFileSync(file,JSON.stringify(obj,null,2)+'\n',{flag:'wx'});
function run(folder,part,pick){
 const root=path.resolve(folder),read=f=>JSON.parse(fs.readFileSync(path.join(root,f),'utf8'));
 const spec=read('manifest.json'),key=hash([spec,fingerprint()]);
 check(/^[A-Za-z0-9_-]{1,60}$/.test(spec.id),'ID');
 const dest=name=>path.join(root,name+'.json');
 const previous=name=>{const r=read(name+'.json');check(r.key===key,'LOCK_DRIFT');return r};
 if(part==='LOCK'){
  const v=previous('VALID');check(['FIX','CONTROL'].includes(pick)&&v.runs['FULL_'+pick].valid&&v.runs.FULL_MACD.valid&&v.runs['FULL_'+pick].clears>0,'NO_VALIDATION');
  exclusive(dest(part),{key,plan,pick,validation:hash(v)});return
 }
 const [start,end]=limits(spec.start,spec.end,part);
 if(part==='VALID')previous('DEV');
 const lock=part==='OOS'?previous('LOCK'):null;
 if(lock)check(lock.validation===hash(previous('VALID')),'VALIDATION_CHANGED');
 if(['TECH','FORWARD'].includes(part))check(spec.baseline==='MACD'&&spec.mode===part&&spec.startedAt<=start&&spec.frozen===fingerprint(),'UNLOCKED_FORWARD');
 if(part==='FORWARD')check(end-start>=90*DAY,'SHORT_FORWARD');
 if(part==='TECH')check(end-start>=30*DAY,'SHORT_TECH');
 
 const data=read(part+'-input.json');
 check(spec.inputs[part]===hash(data),'INPUT_HASH');
 const expected=[];
 for(let T=start+8*H;T<end;T+=2*H)if(T%DAY>=8*H&&T+delay+74*H+2*M<end)expected.push(T);
 check(expected.length&&hash(expected)===hash(data.frames.map(f=>f.T)),'MISSING_OR_UNSORTED_SLOTS');
 const frames=data.frames.map(ref=>{
  // A file per scan keeps the raw candle history out of the resident working set.
  const f=ref.sha256?read(part+'-'+ref.T+'.json'):ref;
  if(ref.sha256)check(f.T===ref.T&&hash(f)===ref.sha256,'FRAME_DRIFT');
  check(f.universeProof&&f.warmupStart<=f.T-90*DAY,'NO_MARKET_PROOF');
  return {T:f.T,rows:reconstruct(f)}
 });
 if(part==='OOS')exclusive(dest('OOS-started'),{key,lock});
 const runs={},execute=(arm,mode='FULL',stress='',omit='')=>{
  const r=trial(frames,data.tape,start,end,spec.id+'_'+part,arm,mode,stress,omit);
  runs[[mode,arm,stress].filter(Boolean).join('_')]=r;return r
 };
 const selected=lock?.pick||(part==='FORWARD'?spec.selected:'FIX');
 check(['FIX','CONTROL'].includes(selected),'SELECTED_VERSION');
 for(const mode of ['FULL','SELECTION'])for(const a of arms)execute(a,mode);
 if(part==='DEV')for(const a of diagnostics)execute(a);
 const r=runs['FULL_'+selected],base=runs.FULL_MACD;
 const totals={};for(const p of r.positions)if(p.status==='CLOSED')totals[p.symbol]=(totals[p.symbol]||0)+p.pnl;
 const winner=Object.keys(totals).sort((a,b)=>totals[b]-totals[a]||a.localeCompare(b))[0];
 if(['OOS','FORWARD'].includes(part))for(const stress of plan.stress){
  if(stress==='EXCLUDE'&&!winner)continue;
  for(const a of [selected,'MACD'])execute(a,'FULL',stress,stress==='EXCLUDE'?winner:'')
 }
 for(const [name,q] of Object.entries(runs)){
  const ref=name.startsWith('SELECTION_')?runs.SELECTION_FIX:runs.FULL_FIX;
  const baseline=runs[[name.split('_')[0],'MACD',name.split('_').at(-1)].filter((x,i)=>i<2||plan.stress.includes(x)).join('_')];
  q.delta=q.valid&&baseline?.valid?q.daily.map((x,i)=>x-baseline.daily[i]):null;
  const signature=y=>y.rows.filter(z=>z.p).map(z=>[z.T,z.symbol,z.side].join('/'));
  const opts=new Set(signature(q)),origin=new Set(signature(ref));
  q.differentSelections=[...new Set([...opts,...origin])].filter(x=>opts.has(x)!==origin.has(x)).length;
  q.intervals=plan.blocks.map(n=>intervals(q,baseline,start,n))
 }
 if(part==='DEV'){
  const fills=q=>q.positions.filter(z=>z.entry!=null).map(z=>[z.T,z.symbol,z.side,z.entry,z.qty]);
  runs.FULL_2R.matchedFills=hash(fills(runs.FULL_2R))===hash(fills(runs.FULL_FIX));
  if(!runs.FULL_2R.matchedFills)runs.FULL_2R.comparison='NOT_IDENTIFIABLE';
 }
 const top=part==='DEV'?hash(runs.FULL_TOP_SCORE.rows.filter(x=>x.p).map(x=>[x.T,x.symbol]))===hash(runs.FULL_TOP_VOLUME.rows.filter(x=>x.p).map(x=>[x.T,x.symbol]))?'UNIDENTIFIABLE':'DIFFERENT':null;
 const closed=r.positions.filter(x=>x.status==='CLOSED'),strata={};
 for(const x of closed){const k=[x.side,x.regime].join('/');strata[k]=(strata[k]||0)+1}
 const eligible=r.positions.filter(x=>!['REJECTED','SKIPPED'].includes(x.status));
 const quality=eligible.length?eligible.filter(x=>['CLOSED','EXPIRED'].includes(x.status)).length/eligible.length:0;
 const requirements={mature:['FORWARD','OOS'].includes(part),size:r.clears>=(part==='FORWARD'?100:200),quality:quality>=.99,
 strata:!!spec.requiredStrata?.length&&[...new Set([...spec.requiredStrata||[],...Object.keys(strata)])].every(k=>strata[k]>=50),
 costs:spec.costsVerified===true&&closed.every(p=>p.review===false),net:r.meanR>0&&r.pf>=1.2,drawdown:r.valid&&r.dd<=.1,
 uncertainty:r.intervals.every(z=>z.status==='POSITIVE'),stress:plan.stress.every(x=>runs['FULL_'+selected+'_'+x]?.meanR>0),
 coverage:spec.coverageVerified===true&&r.valid&&base.valid&&r.rows.every(x=>x.status!=='INVALID_DATA')&&frames.every(f=>f.rows.length===5)};
 exclusive(dest(part),{key,part,start,end,plan,selected,requirements,quality,strata,top,winner,runs,verdict:'RESEARCH_ONLY',orders:false})
}
if(require.main===module){
 const [folder,part,pick]=process.argv.slice(2);
 if(folder==='fingerprint')console.log(fingerprint());else run(folder,part,pick)
}
module.exports={plan,intervals,limits,fingerprint,run};
