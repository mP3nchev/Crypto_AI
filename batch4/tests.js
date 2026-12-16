const assert=require('node:assert/strict');
const {grid,levels,targets,rr,risk,zone,filters,structure,market,rank,payload}=require('./risk');
const x={symbol:'XUSDT',T:120000,data_status:'VALID',rank_position:1,tier:1,signal_direction:'LONG',total_score:75,adx_2h:22,trend_score:70,atr_1h:1,close_price:100,latest_1m_price:100,tickSize:.01,stepSize:.001,volume_ratio:.5};
const evalRow=x=>filters(zone(risk(levels(x))));
const a=evalRow(x),b=evalRow({...x,signal_direction:'SHORT'});
assert.deepEqual([a.stop_loss,...a.targets],[98.5,102.25,103,103.75]);
assert.deepEqual([b.stop_loss,...b.targets],[101.5,97.75,97,96.25]);
assert.ok(a.eligible&&b.eligible);
const quote={symbol:x.symbol,askPrice:100.01,bidPrice:100,askQty:2,bidQty:3,time:x.T};
let ticks=[[x.T,100,101,99]],now=x.T+5000;
function ratio(tier,score,d,s=1){
 const [,m,w]=targets(score,tier);
 return rr(100,100-s*100*d,s,m.map(k=>100+s*k*d*100),w,tier)
}
for(const [tier,score,g] of [[1,70,1.9],[2,70,2.1],[3,70,2.3],[1,60,1.8],[1,49,1.5]])assert.ok(Math.abs(ratio(tier,score,.01).gross_rr-g)<1e-12);
for(const [tier,d,pass] of [[1,.005,false],[1,.0068,false],[1,.0069,true],[1,.0092,true],[2,.0329,false],[2,.0331,true],[3,.3,false]]){
 const z=ratio(tier,70,d);assert.equal(z.fee_adjusted_rr>=z.minimum_rr,pass);if(tier!==1)assert.ok(!z.rr_filter_passed)
}
let z=ratio(1,70,.01);assert.ok(Math.abs(z.estimated_net_rr-1.438)<.001);assert.ok(!z.rr_filter_passed);
assert.equal(evalRow({...x,atr_1h:3}).is_valid_entry,true);
assert.equal(evalRow({...x,atr_1h:3.01}).is_valid_entry,false);
for(const input of [{signal_direction:'NEUTRAL'},{latest_1m_price:null},{close_price:100.02},{tickSize:0},{total_score:64.999},{volume_ratio:.499},{tier:2}])assert.equal(evalRow({...x,...input}).eligible,false);
assert.ok(evalRow({...x,total_score:65}).eligible);
assert.ok(!market(a,[[x.T,100,103,99]],quote,now).eligible);
assert.ok(!market(b,[[x.T,100,102,99]],quote,now).eligible);
assert.ok(market(a,[],quote,now).invalid);
for(const q of [null,{...quote,time:now-31000},{...quote,bidPrice:101},{...quote,askPrice:102}]){let y=market(a,ticks,q,now);assert.ok(y.book.review&&y.eligible)}
let arr=['C','A','B'].map(symbol=>({...a,symbol}));for(let i=0;i<3;i++){arr.unshift(arr.pop());assert.deepEqual(rank(arr).sort((a,b)=>a.final_rank-b.final_rank).map(x=>x.symbol),['A','B','C'])}
assert.equal(grid(1.034,.01,-1),1.03);assert.equal(grid(1.034,.01,1),1.04);
assert.equal(structure([[0,0,1,1],[0,0,2,1],[0,0,3,.1],[0,0,2,1]]).highs.length,0);
assert.throws(()=>payload({}));
console.log('PASS IT06, net vs gross, grid, symmetry, stale, book, zone, ranking, no placeholder signal');
