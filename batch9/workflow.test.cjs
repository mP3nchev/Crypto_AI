const assert=require('node:assert/strict');
const patch=require('./patch.json');
for(const f of ['scanner','monitor']){
 const w=require('../batch8/'+f+'.json');
 for(const op of patch[f]){
  const n=w.nodes.find(x=>x.name===op.name); assert(n);
  Object.assign(n.parameters,op.parameters);
  const fn=new Function('$input','$','Date=globalThis.Date',op.parameters.jsCode);
  if(op.name==='B5 Mode'){
   const v=fn({first:()=>({json:{timestamp:'2026-12-17T16:05:01Z'}})},()=>({isExecuted:true}),{now:()=>Date.parse('2026-12-17T16:05Z'),parse:Date.parse});
   assert.equal(v[0].json.slot_ms,Date.parse('2026-12-17T16:05Z'));
  }
  if(op.name==='B5 Plan')assert.deepEqual(fn({first:()=>({json:{statusCode:200,body:{job:'j',skip:true,status:'DUPLICATE_SLOT'}}})}),[]);
  if(op.name==='B2 Select 5'){
   const symbols=['BTCUSDT','SOLUSDT','ETHUSDT','ZECUSDT'].map(symbol=>({symbol,contractType:'PERPETUAL',status:'TRADING',quoteAsset:'USDT'}));
   const [r]=fn({first:()=>({json:{body:symbols.map((s,i)=>({...s,quoteVolume:i+1,closeTime:1}))}})},()=>({first:()=>({json:{body:{symbols}}})}));
   assert.deepEqual(r.json.selection.map(x=>x.symbol),['ETHUSDT','SOLUSDT','BTCUSDT']);
  }
 }
}
console.log('PASS scanner scope and monitor guards');
