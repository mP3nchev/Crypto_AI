const fs=require('node:fs'),path=require('node:path');
const names=["ASSET TIER CALCULATOR","ATR Volatility Analyzer2","ADX Market Condition Detector1","Adaptive Weights Calculator1","MOMENTUM SCORE CALCULATOR","Volatility Score Calculator1","TREND SCORE CALCULATOR","VOLUME SCORE CALCULATOR","Price Action Score Calculator","Merge","SCORE AGGREGATOR","B2 Restore"];
const b=Object.fromEntries(names.map(n=>{
 if(n==='B2 Restore')return [n,{}];
 const source=fs.readFileSync(path.join(__dirname,'..','row3',n),'utf8');
 return [n,n==='Merge'?{query:source}:{jsCode:source}]
}));
const assert=require("node:assert/strict"),sql=require('alasql');
const ctx={symbol:'BTCUSDT',symbol_id:1,scan_cycle_id:'demo',cycle_timestamp:'2026-12-16T16:00:00Z',history:{count:1000},data_status:'VALID',market:'USDM'};
const sample={...ctx,rank_position:1,cs_volume:2e9,open_price:99,high_price:100.5,low_price:98.7,close_price:100,latest_1m_price:100,
 volume:100,candle_volume:110,median_volume_1h:100,median_volume_2h:100,rsi_2h:62,rsi_1h:58,stochrsi_k_1h:55,stochrsi_d_1h:50,
 stochrsi_k_2h:55,stochrsi_d_2h:50,willr_2h:-35,adx_2h:28,macd_histogram_2h:.02,macd_value_2h:.05,macd_signal_2h:.03,
 macd_histogram_1h:.03,macd_value_1h:.06,macd_signal_1h:.03,ema_20_2h:99,ema_50_2h:98,ema_200_2h:90,ema_20_1h:99,ema_50_1h:98,
 atr_1h:.6,bbw_1h:1.5,obv_1h:33,mfi_2h:62,vwap_1h:99.2,sma_20:98};

const key=Object.keys(b);
const run=(i,arr)=>new Function('$input','console',b[key[i]].jsCode)({all:()=>arr.map(json=>({json}))},{log(){},warn(){},error(){}}).map(a=>a.json);
const merge=inputs=>sql(b.Merge.query.replace(/\b(FROM|JOIN) input(\d)\b/g,'$1 ? AS input$2'),inputs);
function legacy(x){
const a=run(1,run(0,[x]));
const m=merge([run(3,run(2,a)),run(4,a),run(5,a),run(6,a),run(8,run(7,a))]);
return {row:m[0],res:run(10,m)[0]};
}
function matrix(fn){let results={};
for(const [k,vs] of Object.entries({adx_2h:[14.99,15,20,24.99,25,25.01],rsi_2h:[40,60],d:[-.8,.8],ratio:[.299,.30,.499,.50]}))
 for(const v of vs)results[k+'='+v]=fn({...sample,...(k==='d'?{vwap_1h:100/(1+v/100)}:k==='ratio'?{candle_volume:v*100}:{[k]:v})});
 return results}
if(require.main===module){
let {res}=legacy(sample);assert.equal(res.total_score,94.05);
let data=matrix(x=>{if(x.candle_volume/x.median_volume_1h<.3)return 'REJECTED';let r=legacy(x).res;return [r.market_condition,r.total_score]});
let row=legacy({...sample,adx_2h:22}).row;
for(let m of [70,75]){let z=run(10,[{...row,rsi_2h:50,obv_1h:0,momentum_score:m,trend_score:75,volatility_score:60,volume_score:70,price_action_score:60,trend_direction:'SHORT'}])[0];data['short'+m]=z.total_score}
console.log(JSON.stringify({reference:res.total_score,...data}))
}


{
const assert=require('node:assert/strict'),sql=require('alasql'),p=require('./nodes.json');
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
const {out,branches,prices}=flow([sample]);
assert.equal(out.length,2);
assert.equal(out[0].total_score,94.05);
assert.deepEqual(out.map(x=>x.price_action_score),[80,95]);
const test05=matrix(x=>{
 let res=flow([x]).out;
 if(x.candle_volume/x.median_volume_1h<.30){assert.equal(res.length,0);return "REJECTED"}
 assert.equal(res.length,2);assert.equal(res[0].total_score,legacy(x).res.total_score);
 return res.map(y=>[y.strategy_version,y.market_condition,y.score_floor,y.exact_score])
});
console.log(JSON.stringify(test05));
for(const [a,regime,floor] of [[14.99,'RANGING',55],[15,'NEUTRAL',60],[20,'NEUTRAL',65],[24.99,'NEUTRAL',65],[25,'STRONG_TREND',70],[25.01,'STRONG_TREND',70]]){
 const x=fix({...sample,adx_2h:a});assert.equal(x.market_condition,regime);assert.equal(x.score_floor,floor);assert.ok(Math.abs(Object.values(x.applied_weights).reduce((s,v)=>s+v,0)-1)<1e-10)
}
const short={...sample,rsi_2h:50,adx_2h:22,obv_1h:0,macd_histogram_2h:-.02,macd_histogram_1h:-.03,ema_20_2h:101,ema_50_2h:102,ema_200_2h:110};
const pr=flow([short]).prices;assert.equal(fix(short).signal_direction,'SHORT');
for(const [m,c,f] of [[70,65.375,73.25],[75,62.3125,74.5]]){
 const r=run(10,pr.map(x=>({...x,momentum_score:m,trend_score:75,volatility_score:60,volume_score:70,price_action_score:60})));
 assert.deepEqual(r.map(x=>x.diagnostic.before57),[c,f]);assert.deepEqual(r.map(x=>x.exact_score),[c,f-5]);
}
for(const [t,value] of [[55,5],[54,0],[50,0],[49,-15]]){
 const r=run(10,pr.map(x=>({...x,momentum_score:70,trend_score:t})));
 assert.equal(r[0].diagnostic.coherence_applied,value);assert.equal(r[1].diagnostic.adjustment25,value);assert.equal(r[1].diagnostic.coherence_applied,0);
}
for(const [x,k] of [[sample,40],[short,60]])assert.equal(fix({...x,rsi_2h:k}).diagnostic.rsi_penalty,0);
for(const k of ['ema_200_2h','macd_histogram_1h','macd_histogram_2h','macd_value_2h','macd_signal_2h','mfi_2h','stochrsi_k_1h','rsi_2h','adx_2h'])assert.equal(flow([{...sample,[k]:null}]).out.length,0);
assert.equal(flow([{...sample,history:{count:199}}]).out.length,0);
assert.equal(fix({...sample,stochrsi_k_2h:null}).momentum_score,100);
assert.equal(fix({...sample,macd_histogram_2h:0,macd_value_2h:0,macd_signal_2h:0}).signal_direction,'LONG');
assert.equal(fix({...sample,macd_histogram_2h:0,ema_20_2h:100}).signal_direction,'NEUTRAL');
const scaled=Object.fromEntries(Object.entries(sample).map(([k,v])=>[k,/price|^ema_|^macd_|^atr_|^vwap_/.test(k)?v*10:v]));
assert.equal(fix(scaled).exact_score,fix(sample).exact_score);
for(const a of [1.5,3,6,9,10])assert.equal(fix({...sample,atr_1h:a}).volatility_score,40+({1.5:20,3:40,6:60,9:30,10:10})[a]);
assert.equal(fix(sample).volatility_score,60);
for(const v of [.8,1.8,3,3.01])assert.equal(fix({...sample,bbw_1h:v}).volatility_score,20+({0.8:25,1.8:40,3:30,3.01:15})[v]);
assert.equal(fix({...sample,candle_volume:50}).volume_score,40);
assert.equal(fix({...sample,obv_1h:-999999}).exact_score,fix(sample).exact_score);
assert.equal(fix({...sample,high_price:100,low_price:100,open_price:100}).price_action_score,80);
for(let [dir,delta,points] of [['LONG',.8,50],['LONG',-.8,30],['SHORT',.8,30],['SHORT',-.8,50]]){
 let x=dir==='LONG'?sample:short;assert.equal(fix({...x,vwap_1h:100/(1+delta/100),ema_20_1h:dir==='LONG'?99:101}).price_action_score,points+45)
}
const joinTest=(j,op)=>{const a=structuredClone(branches);a[j]=op(a[j]);return run(10,run(8,merge(a))).filter(x=>x.symbol)};
for(let i=1;i<5;i++){assert.equal(joinTest(i,rows=>rows.map(x=>({...x,scan_cycle_id:'other'}))).length,0);assert.equal(joinTest(i,rows=>rows.map(x=>({...x,duplicate_branch:true}))).length,0)}
assert.equal(run(6,[branches[0][0],branches[0][0]])[0].duplicate_branch,true);
for(let bad of [101,-1,null,NaN])assert.equal(run(10,[{...prices[0],trend_score:bad}])[0].b2_empty,true);
console.log('PASS IT05, versions, thresholds, missing inputs, scaling, duplicates, cross-cycle and mirror tests')
for(const [k,v] of [['rank_position',null],['adx_2h',0],['median_volume_1h',0],['bbw_verified',false]]){
const a=flow([sample,{...sample,symbol:'ETHUSDT',[k]:v}]);assert.equal(a.out.length,2);assert.equal(a.out[0].symbol,sample.symbol)
}
assert.equal(flow([sample,sample]).out.length,0);
for(const [m,v] of [[90,70],[91,70]]){
 const z=run(10,pr.map(x=>({...x,momentum_score:m,trend_score:v,trend_direction:'LONG',rsi_2h:50})));
 if(m===90)global.prev=z;else {assert.equal(z[0].exact_score-global.prev[0].exact_score,-14.75);assert.equal(z[1].exact_score-global.prev[1].exact_score,.25)}
}
const low=flow([{...sample,candle_volume:49.9}]).out[1];
assert.ok(low.volume_ratio<0.5);
for(const mult of [[.30,.20],[.50,.40],[.60,.65],[.70,.85],[.80,1]])assert.equal(fix({...sample,candle_volume:mult[0]*100}).diagnostic.volume.multiplier,mult[1]);
console.log("PASS mixed invalid inputs, per-key rejection and TASK-57 discontinuity")
}
