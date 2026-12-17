'use strict';
const sql=require('alasql'),R=require('../batch4/risk'),crypto=require('node:crypto');
const N=Object.fromEntries(require('./scanner.json').nodes.map(n=>[n.name,n.parameters]));
const hash=x=>crypto.createHash('sha256').update(typeof x==='string'||Buffer.isBuffer(x)?x:JSON.stringify(x)).digest('hex');
function check(x,msg){if(!x)throw Error(msg)}
const DAY=86400000,H=3600000,M=60000,delay=185000; // 02 UTC minute + ceil(64.87 seconds)
const unused='macd_value_1h macd_signal_1h stochrsi_d_1h stochrsi_d_2h ema_50_1h rsi_15m willr_15m sma_20'.split(' ');
const select=new Function(N['B2 Select 5'].jsCode.split('const {T,scan_cycle_id}')[0]+';return select')();
function adapter(lean=false){
 const src=N['B2 Validate candles'].jsCode.split("const batch=$('B2 Loop')")[0];
 const a=new Function(src+';return {SPEC,build,decode,group,series,compute2h}')();
 if(lean){
  delete a.SPEC['15m'];
  for(const [k,v] of Object.entries(a.SPEC['1h'])){
   const fields=v.filter(([name])=>!unused.includes(name));
   if(fields.length)a.SPEC['1h'][k]=fields;else delete a.SPEC['1h'][k]
  }
 }
 return a;
}
const A=adapter(),L=adapter(true);
function universe(T,contracts){
 check(Number.isSafeInteger(T)&&T%(2*H)===0,'GRID');
 const symbols=contracts.filter(c=>c.onboardDate<=T&&T<(c.delist??Infinity)&&c.knownAt<=T&&c.contractType==='PERPETUAL'&&c.quoteAsset==='USDT'&&c.status==='TRADING');
 check(new Set(symbols.map(x=>x.symbol)).size===symbols.length,'DUPLICATE_CONTRACT');
 const tickers=symbols.map(c=>{
  const count=Math.min(12,Math.ceil((T-c.onboardDate)/(2*H)));
  const rows=count?A.series(c.candles.filter(r=>r[0]>=T-DAY&&r[0]<T),T,'2h',count):[];
  return {symbol:c.symbol,quoteVolume:rows.reduce((s,k)=>s+Number(k[7]),0),closeTime:T-1};
 });
 return select({symbols},tickers,T)
}
// rows, book and pre-decision highs/lows are frozen separately from subsequent execution bars.
function reconstruct(frame,lean=false){
 const {T,contracts,inputs}=frame,api=lean?L:A;
 check(contracts.every(x=>Number.isSafeInteger(x.knownAt)&&Number.isSafeInteger(x.onboardDate)&&(x.delist==null||Number.isSafeInteger(x.delist))),'CONTRACT_TIME');
 const scan_cycle_id='b4:USDM:2h:'+T, top=universe(T,contracts);
 return top.map(c=>{
 const v=inputs[c.symbol];
 check(v&&v.received_at>=T&&v.received_at<=T+delay&&v.source==='TAAPI_V2'&&v.asOf===T,'UNVERIFIED_TAAPI');
 const ctx={...c,symbol_id:c.rank_position,market:'USDM',tier:1,T,scan_cycle_id,cycle_timestamp:new Date(T).toISOString(),data_status:'VALID'};
 const responses=Object.entries(v.klines).map(([k,body])=>({...ctx,interval:k==='short'?'2h':k,limit:{short:20,'2h':1000,'1h':12,'1m':1,'15m':1}[k],statusCode:200,body:body.filter(r=>r[0]<T)}));
 const {row,series}=api.group(ctx,responses);
 check(series.length===1000,'WARMUP');
 const history=contracts.find(x=>x.symbol===c.symbol);
 check(hash(series.slice(-12).map(k=>k.slice(0,8).map(Number)))===hash(A.series(history.candles.filter(k=>k[0]<T),T,'2h',12).map(k=>k.slice(0,8).map(Number))),'UNIVERSE_MISMATCH');
 const values=decode(row,v.indicators,lean);
 const b=v.indicators[c.symbol+'_1h'].bbw,i=b.timestamp.findIndex(t=>+t===T-H||+t*1000===T-H);
 const [u,m,l]=['upperBand','middleBand','lowerBand'].map(k=>b[k]?.[i]);
 if([u,m,l].every(Number.isFinite))check(m>0&&u>=m&&m>=l&&Math.abs(100*(u-l)/m-values.bbw_1h)<=.000051+.016/m,'BBW_MISMATCH');
 return {...row,...values,input_hash:hash([row,values]),fresh:v.fresh,book:v.book};
 })
}
function decode(row,i,lean=false){
 const a=lean?L:A;
 const body=Object.fromEntries(a.build(row)[0].constructs.map(c=>[c.id,Object.fromEntries(c.indicators.map(z=>[z.id,i[c.id]?.[z.id]]))]));
 return a.decode(row,[{statusCode:200,body}]).fields
}
const keys=['ASSET TIER CALCULATOR','ATR Volatility Analyzer2','ADX Market Condition Detector1','Adaptive Weights Calculator1','MOMENTUM SCORE CALCULATOR','Volatility Score Calculator1','TREND SCORE CALCULATOR','VOLUME SCORE CALCULATOR','Price Action Score Calculator','SCORE AGGREGATOR','B2 Restore'];
const silent={log(){},warn(){},error(){}};
const cache=new Map();
function score(rows,ab='',lean=false){
 if(!rows.length)return [];
 const {scan_cycle_id,T}=rows[0];
 check(rows.every(x=>x.T===T&&x.scan_cycle_id===scan_cycle_id),'MIXED_CYCLE');
 const run=(i,x)=>{
  const items=x.map(json=>({json}));let src=N[keys[i]].jsCode;
  function change(from,to){check(src.includes(from),'NODE_DRIFT');src=src.replace(from,to)}
  if(i===8&&ab==='VWAP')change("data.strategy_version==='FIX'?data.trend_direction:'NEUTRAL'","'NEUTRAL'");
  if(i===4&&ab==='OSC')change('(totalScore / STRUCTURAL_MAX_TOTAL)','(rsiContribution / 40)');
  if(i===9&&ab==='BONUS')change('coherenceBonus=0;coherencePenalty=0','coherencePenalty=0');
  if(i===7&&ab==='VOLUME30')change('if (volumeRatio < 0.3)','if (volumeRatio < 0)');
  if(i===10&&ab==='VOLUME30')change('x.candle_volume/x.median_volume_1h>=0.3','x.candle_volume>=0');
  if(!cache.has(src))cache.set(src,new Function('$input','console',src));
  return cache.get(src)({all:()=>items,first:()=>items[0]},silent).map(x=>x.json)
 };
 const input=rows.map(({fresh,book,...x})=>{if(lean)for(const k of unused)delete x[k];return {...x,tier:1}});
 const ready=run(10,[{statusCode:200,body:{T,scan_cycle_id,rows:input}}]).filter(x=>x.symbol);
 if(!ready.length)return [];
 const a=run(1,run(0,ready));
 for(const x of a)if(x.strategy_version==='FIX'&&['OBV','MOM'].includes(ab)){
  x.config[ab==='OBV'?'obv':'momentumCorrection']=true;
  x.config_hash=x.config.config_hash=hash([x.config_hash,ab]);
 }
 const branches=[run(3,run(2,a)),run(4,a),run(5,a),run(6,a),run(7,a)];
 const merged=sql(N.Merge.query.replace(/\b(FROM|JOIN) input(\d)\b/g,'$1 ? AS input$2'),branches);
 return run(9,run(8,merged)).filter(x=>x.symbol)
}
const arms=['FIX','CONTROL','MACD','EMA','CASH'];
const diagnostics=['MOM','VWAP','OBV','OSC','BONUS','FLOOR','VOLUME30','VOLUME50','RR','TOP_SCORE','TOP_VOLUME','2R'];
function decisions(rows,arm,mode='FULL',stress='',lean=false){
 check(arms.includes(arm)||diagnostics.includes(arm),'UNKNOWN_ARM');
 const scored=score(rows,arm,lean),base=['EMA','MACD'].includes(arm);
 const risk=stress==='DOUBLE'?Object.assign({},R):R;
 const old=R.policy.slippage;
 try{
 if(stress==='DOUBLE')R.policy.slippage=old*2;
 let all=rows.map(x=>{
  const z=scored.find(y=>y.symbol===x.symbol&&y.strategy_version===(arm==='CONTROL'?arm:'FIX'));
  const skip=reason=>({...x,eligible:false,invalid:reason==='INVALID_DATA',reasons:[reason]});
  if(arm==='CASH')return skip('CASH');
  if(!z)return skip(x.candle_volume/x.median_volume_1h<.3?'VOLUME30':'INVALID_DATA');
  const sign=arm==='EMA'?x.ema_20_2h-x.ema_50_2h:x.macd_histogram_2h;
  const dir=base?(sign>0?'LONG':sign<0?'SHORT':'NEUTRAL'):z.signal_direction;
  const y={...x,...z,T:x.T,tier:1,signal_direction:dir};
  const fixed=mode==='SELECTION';
  let d=risk.levels({...y,trend_score:fixed?70:y.trend_score});
  d.trend_score=y.trend_score;
  d=risk.filters(risk.zone(risk.risk(d)));
  const ignore=base||arm==='FLOOR'?'score_floor':arm==='VOLUME50'?'volume_ratio':arm==='RR'?'net_rr':null;
  if(ignore){d.reasons=d.reasons.filter(r=>r!==ignore);d.eligible=!d.reasons.length}
  const now=x.T+delay;
  // A partial minute can be used only with its own observation timestamp.
  const bars=(x.fresh||[]).filter(b=>b[0]<=now&&b[4]<=now&&b[4]>=b[0]&&b[4]<b[0]+M);
  check(bars.every(b=>b[4]===Math.min(now,b[0]+M-1)),'INCOMPLETE_FRESHNESS');
  return R.market(d,bars,x.book?.time<=now?x.book:null,now)
 });
 all=R.rank(all);
 const pass=all.filter(x=>x.status==='SELECTED');
 if(mode==='SELECTION'||arm.startsWith('TOP_')){
  if(arm!=='TOP_SCORE')pass.sort((a,b)=>a.rank_position-b.rank_position);
  else pass.sort((a,b)=>a.final_rank-b.final_rank);
  pass.forEach((x,i)=>{x.final_rank=i+1;if(arm.startsWith('TOP_')&&(pass.length<3||i>=2)){x.status='NOT_SELECTED';x.final_rank=null}})
 }
 return all.map(x=>{
 const p=x.status==='SELECTED'?R.payload(x):null;
 if(p&&arm==='2R'){
  const target=R.grid(p.entry_price+2*x.side*x.risk,Number(x.tickSize),-x.side);
  Object.assign(p,{tp1:target,tp2:target,tp3:target,tp1_allocation:40,tp2_allocation:40,tp3_allocation:20})
 }
 return {T:x.T,symbol:x.symbol,side:x.signal_direction,status:x.status,reasons:x.reasons,score:x.total_score,regime:x.market_condition,
 rank:x.final_rank,available:x.T+delay+(stress==='LATE'?M:0),step:x.stepSize,min:x.minQty,notional:x.minNotional,p}
 })
 }finally{R.policy.slippage=old}
}
module.exports={hash,check,DAY,H,M,delay,unused,universe,reconstruct,score,decode,A,L,arms,diagnostics,decisions};
