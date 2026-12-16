const assert=require("node:assert/strict");
const {nodes}=require('./control.js');
const src=nodes['B2 Validate candles'].parameters.jsCode.split("const batch=$('B2 Loop')")[0];
const sort=nodes['B2 Select 5'].parameters.jsCode.split("const {T,scan_cycle_id}=$(")[0];
const engine=new Function(src+'\n'+sort+'\nreturn {select,group,build,decode,retry}')();
const {select,group,build,decode,retry}=engine;
const T=1797436800000,scan_cycle_id='b2:USDM:2h:'+T;
const meta=['BUSDT','AUSDT','USDCUSDT','USDEUSDT','CUSDT','DUSDT','EUSDT','FUSDT','GUSDT','HUSDT','IUSDT'].map((symbol,i)=>({symbol,contractType:i===4?'CURRENT_QUARTER':'PERPETUAL',quoteAsset:i===5?'USDC':'USDT',status:i===6?'BREAK':'TRADING'}));
const tick=meta.map(({symbol})=>({symbol,quoteVolume:'20',closeTime:T}));
const selected=select({symbols:meta},tick,T);
assert.deepEqual(selected.map(x=>x.symbol),['AUSDT','BUSDT','FUSDT','GUSDT','HUSDT']);
assert.deepEqual(select({symbols:meta},[],T),[]);
const contexts=selected.slice(0,2).map((x,i)=>({...x,symbol_id:i+1,T,scan_cycle_id,data_status:'VALID'}));
const rows=contexts.flatMap((c,i)=>[['2h',20,7200000],['1h',12,3600000],['1m',1,60000],['15m',1,900000],['2h',1000,7200000]].map(([interval,limit,w])=>({...c,limit,interval,statusCode:200,body:Array.from({length:limit},(_,j)=>{const a=T-(limit-j)*w,p=100+i+(a/7200000|0)%17;return [a,100,130,80,a===T-w?100+i:p,limit===12?j+1:5,a+w-1,123]})}))).reverse();
for(const c of contexts){
 const a=group(c,rows);
 assert.equal(a.row.median_volume_1h,6.5);assert.equal(a.row.candle_volume,12);
 assert.equal(a.row.rank_position,c.rank_position);
 assert.equal(a.row.close_price,99+c.symbol_id);
 const no15=group(c,rows.filter(x=>x.interval!=='15m'));assert.equal(no15.row.sma_20,a.row.sma_20);
 assert.throws(()=>group(c,rows.filter(x=>x.interval!=='1m')));
 const changed=structuredClone(rows);changed.find(x=>x.limit===20&&x.symbol===c.symbol).body[0][4]++;assert.throws(()=>group(c,changed),/CANDLE_MISMATCH/);
 const missing=structuredClone(rows);missing.find(x=>x.limit===12&&x.symbol===c.symbol).body.splice(5,1);assert.throws(()=>group(c,missing));
 const zeros=structuredClone(rows);zeros.find(x=>x.limit===12&&x.symbol===c.symbol).body.forEach(x=>x[5]=0);assert.throws(()=>group(c,zeros),/MEDIAN/);
 assert.equal(build({...c,now:T+1800000})[0].constructs[1].indicators[0].backtrack,3);
}
assert.equal(retry(429,0,9,T,T+20000),9000);
console.log("PASS selection, joins, history, volume, missing data, overlap, timing, 429");