// TASK-64: native two-hour calculations + FIX scoring + risk gates. Lower periods are controlled inputs.
const sql=require('alasql'),assert=require('node:assert/strict'),path=require('node:path'),fs=require('node:fs');
const {levels,risk,zone,filters,market,rank}=require('../batch4/risk');
const p=require('../batch3/nodes.json');
const names=["ASSET TIER CALCULATOR","ATR Volatility Analyzer2","ADX Market Condition Detector1","Adaptive Weights Calculator1","MOMENTUM SCORE CALCULATOR","Volatility Score Calculator1","TREND SCORE CALCULATOR","VOLUME SCORE CALCULATOR","Price Action Score Calculator","Merge","SCORE AGGREGATOR","B2 Restore"];
const b=Object.fromEntries(names.map(n=>{
 if(n==='B2 Restore')return [n,{}];
 const source=fs.readFileSync(path.join(__dirname,'..','row3',n),'utf8');
 return [n,n==='Merge'?{query:source}:{jsCode:source}]
}));
const ctx={symbol:'BTCUSDT',symbol_id:1,scan_cycle_id:'demo',cycle_timestamp:'2026-12-16T16:00:00Z',history:{count:1000},data_status:'VALID',market:'USDM'};
const sample={...ctx,rank_position:1,cs_volume:2e9,open_price:99,high_price:100.5,low_price:98.7,close_price:100,latest_1m_price:100,
 volume:100,candle_volume:110,median_volume_1h:100,median_volume_2h:100,rsi_2h:62,rsi_1h:58,stochrsi_k_1h:55,stochrsi_d_1h:50,
 stochrsi_k_2h:55,stochrsi_d_2h:50,willr_2h:-35,adx_2h:28,macd_histogram_2h:.02,macd_value_2h:.05,macd_signal_2h:.03,
 macd_histogram_1h:.03,macd_value_1h:.06,macd_signal_1h:.03,ema_20_2h:99,ema_50_2h:98,ema_200_2h:90,ema_20_1h:99,ema_50_1h:98,

atr_1h:.6,bbw_1h:1.5,obv_1h:33,mfi_2h:62,vwap_1h:99.2,sma_20:98};
const key=Object.keys(b),nodes={...b,...p};
const silent={log(){},warn(){},error(){}};
function run(i,rows) {
 const input=rows.map(json=>({json}));
 return new Function('$input','console',nodes[key[i]].jsCode)({all:()=>input,first:()=>input[0]},silent).map(x=>x.json)
}
const merge=args=>sql(nodes.Merge.query.replace(/\b(FROM|JOIN) input(\d)\b/g,'$1 ? AS input$2'),args);
function flow(xs){
 const restored=run(11,[{statusCode:200,body:{T:11,scan_cycle_id:xs[0].scan_cycle_id,rows:xs.map(x=>({...x,input_hash:'test',tier:1,T:11}))}}]).filter(x=>x.symbol);
 if(!restored.length)return {out:[]};
 const a=run(1,run(0,restored));
 const branches=[run(3,run(2,a)),run(4,a),run(5,a),run(6,a),run(7,a)];
 const merged=merge(branches);
 const prices=run(8,merged),out=run(10,prices).filter(x=>x.symbol);
 return {branches,merged,prices,out}
}
const fix=x=>flow([x]).out.find(x=>x.strategy_version==='FIX');


const raw=fs.readFileSync(path.join(__dirname,'..','row2','2H INDICATOR CALCULATOR'),'utf8');
const compute=new Function(raw.split('// ---------- N8N wiring')[0]+';return compute2h')();
const widths={'2h':7200000,'1h':3600000,'15m':900000,'1m':60000};
function check(ok,msg){ if(!ok) throw Error(msg); }
function series(body,T,tf,count,onboard){
 const w=widths[tf],unique=new Map();
 check(w&&Array.isArray(body)&&Number.isSafeInteger(T)&&T%w===0,'BAD_SERIES');
 for(const k of body){
  check(Array.isArray(k)&&k.length>=8&&Number.isSafeInteger(k[0])&&k[0]%w===0,'GRID');
  if(k[0]>=T)continue;
  check(k[6]===k[0]+w-1&&k.slice(1,8).every(v=> (typeof v==='number'||typeof v==='string'&&v.trim())&&Number.isFinite(+v)),'BAD_NUMBER');
  const [t,o,h,l,c,v,,q]=k.map(Number);
  check(l>0&&l<=Math.min(o,c)&&h>=Math.max(o,c)&&v>=0&&q>=0,'BAD_OHLCV');
  if(unique.has(t))check(JSON.stringify(unique.get(t))===JSON.stringify(k),'CONFLICT_CANDLE');
  unique.set(t,k);
 }
 const rows=[...unique.values()].sort((a,b)=>a[0]-b[0]).slice(-count);
 if(tf==='2h'&&count===1000)check(rows.length>=200,'INSUFFICIENT_HISTORY');
 check(rows.length===count||(tf==='2h'&&count===1000&&Number.isSafeInteger(onboard)&&rows[0][0]===Math.floor(onboard/w)*w),'SHORT_PAGE');
 rows.forEach((k,i)=>check(k[0]===T-(rows.length-i)*w,'GAP'));
 return rows;
}

const step=7200000,T=step*250000;
function candles(mode,mult=1){
 const rows=[];let last=100;
 for(let i=0;i<1000;i++){
 const t=T-(1000-i)*step;
 let z=100+Math.sin(i*.27)*.9+Math.cos(i*.063)*.6;
 const ramp=Math.max(0,i-919)*.18;
 if(['up','down','reverse','volume'].includes(mode))z+=ramp;
 if(mode==='reverse')z-=Math.max(0,i-978)*.75;
 if(mode==='break'&&i>=995)z+=6;
 if(mode==='fake'&&i>=995&&i<999)z+=6;
 if(mode==='flat')z=100;
 if(mode==='shock'&&i===999)z=65;
 if(mode==='down')z=200-z;
 if(mode==='lift'||mode==='fall')z=100+(mode==='lift'?1:-1)*.0004*Math.max(0,i-800)**2;
 z=+z.toFixed(5);
 const extra=mode==='flat'?0:.16;
 const v=mode==='volume'&&i===999?1:1000;
 rows.push([t,last*mult,(Math.max(last,z)+extra)*mult,(Math.min(last,z)-extra)*mult,z*mult,v,t+step-1,v*z*mult]);
 last=z;
 }
 if(mode==='gap')rows.splice(961,1);
 return rows;
}
function scenario(mode,mult=1){
 const a=candles(mode,mult),last=a.at(-1),E=last[4];
 try{series(a,T,'2h',1000,T-1000*step)}catch(e){assert.equal(mode,'gap');assert.match(e.message,/SHORT_PAGE|GAP/);return {mode,status:'DATA_GAP'}}
 const f=compute(a,T).fields;
 for(const v of Object.values(f))assert(Number.isFinite(v));
 if(mode==='flat'){assert.ok(!f.adx_2h||Object.keys(f).length<12);return {mode,status:'NO_VALID_TREND'};}
 assert.equal(Object.keys(f).length,12);
 const down=['down','fall','reverse','shock'].includes(mode),d=down?-1:1;
 const x={...sample,...f,T,cycle_timestamp:new Date(T).toISOString(),tickSize:1e-5*mult,stepSize:.001,
 open_price:last[1],high_price:last[2],low_price:last[3],close_price:E,latest_1m_price:E,
 candle_volume:last[5],volume:last[5],median_volume_2h:1000,median_volume_1h:1000,
 atr_1h:(mode==='shock'?5:1.25)*mult,ema_20_1h:E-d*mult,ema_50_1h:E-2*d*mult,
 rsi_1h:50+d*8,macd_histogram_1h:d*.03*mult,macd_value_1h:d*.06*mult,macd_signal_1h:d*.03*mult,
 vwap_1h:E-d*.8*mult,sma_20:E-d*2*mult};
 const z=fix(x);
 if(!z){assert.equal(mode,'volume');return {mode,status:'VOLUME_REJECTED'};}
 const y=rank([market(filters(zone(risk(levels({...x,...z,T,tier:1})))),[[T,E,E,E]],{symbol:x.symbol,askPrice:E*1.0001,bidPrice:E,askQty:2,bidQty:3,time:T},T+1)])[0];
 assert.ok(Number.isFinite(z.exact_score)&&z.exact_score>=0&&z.exact_score<=100);
 if(y.status==='SELECTED')assert(y.eligible&&y.estimated_net_rr>=1.5&&y.side*(E-y.stop_loss)>0&&y.targets.every(t=>y.side*(t-E)>0));
 assert.notEqual(y.status,'INVALID_DATA',mode+' '+JSON.stringify([y.reason,y.reasons,y.T]));
 assert.equal(z.signal_direction,f.macd_histogram_2h>0?'LONG':f.macd_histogram_2h<0?'SHORT':'NEUTRAL');
 return {mode,mult,side:z.signal_direction,score:z.exact_score,status:y.status,rsi:f.rsi_2h,adx:f.adx_2h,ema:f.ema_20_2h};
}
const cases=['up','down','range','break','fake','reverse','flat','volume','shock','gap','lift','fall'];
const rows=cases.map(k=>scenario(k));const [up,dn]=rows;const scaled=scenario('up',100);
console.table([...rows,scaled].map(({mode,mult,side,score,status})=>({mode,mult,side,score,status})));
assert.notEqual(up.side,dn.side);assert.equal(rows[10].side,'LONG');assert.equal(rows[11].side,'SHORT');
assert(Math.abs(up.rsi+dn.rsi-100)<1e-8&&Math.abs(up.adx-dn.adx)<1e-8);
assert(Math.abs(scaled.ema/up.ema-100)<1e-8&&Math.abs(scaled.adx-up.adx)<1e-8);
assert.equal(scaled.score,up.score);assert.equal(scaled.side,up.side);assert.equal(scaled.status,up.status);
assert.equal(rows[7].status,'VOLUME_REJECTED');assert.notEqual(rows[8].status,'SELECTED');assert.equal(rows[9].status,'DATA_GAP');
assert.deepEqual(rows,cases.map(k=>scenario(k)));