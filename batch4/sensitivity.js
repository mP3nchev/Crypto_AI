// Recompute the Batch 3 FIX score on both sides of each boundary.
const sql=require('alasql'),assert=require('node:assert/strict'),path=require('node:path'),fs=require('node:fs');
const {levels,risk,zone,filters,market,rank}=require('./risk');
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

const common={...sample,atr_1h:1.25,tickSize:0.00001,stepSize:.001,T:120000};
function result(x){
 let z=fix(x);
 if(!z)return {score:null,regime:null,direction:null,decision:'REJECTED',reason:'early volume'};
 let a=filters(zone(risk(levels({...x,...z,tier:1}))));
 const y=rank([market(a,[[x.T,100,100,100]],{symbol:x.symbol,askPrice:100.01,bidPrice:100,askQty:2,bidQty:3,time:x.T},x.T+1)])[0];
 return {score:z.exact_score,regime:z.market_condition,direction:z.signal_direction,decision:y.status,reason:y.reasons.join(',')||y.reason||'pass'}
}
const report=[];
for(const [field,limits,eps] of [['adx_2h',[15,20,25],.001],['rsi_2h',[40,50,60],.001],['macd_histogram_2h',[0,.012,.025],.000001],['bbw_1h',[.8,1.8,3],.0001],['candle_volume',[30,50,60,70,80],.001],['atr_1h',[.6,.69,1.5,3],.0001],['vwap_1h',[100/1.005,100/1.02],.00001]]){
 for(const threshold of limits){
 const runs=[-1,0,1].map(m=>result({...common,[field]:threshold+m*eps}));
 const [a,b,c]=runs;
 const changed=Object.keys(a).filter(k=>a[k]!==b[k]||a[k]!==c[k]);
 report.push({field,threshold,eps,changed,runs})
 }}
assert.ok(report.some(x=>x.changed.includes('decision')));
assert.ok(report.some(x=>x.changed.includes('direction')));
console.log(JSON.stringify(report,null,2));
