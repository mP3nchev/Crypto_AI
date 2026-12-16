'use strict';
const policy={version:'B4.1',fee:0.00055,slippage:0.0005,funding:'separate',timeframe:'2h',maxAge:30000,maxHalfSpread:0.0005};
function grid(v,tick,dir=0){
 const units=v/tick,nearest=Math.round(units);
 if(!Number.isSafeInteger(nearest))throw Error('UNSAFE_PRICE');
 const i=dir===0||Math.abs(units-nearest)<1e-8?nearest:dir>0?Math.ceil(units):Math.floor(units);
 return Number((i*tick).toPrecision(15))
}
function targets(score,tier=1){
 return score>=70?['STRONG_TREND',[1.5,2,[0,2.5,3.5,4.5][tier]],[40,40,20]]:
 score>=50?['MODERATE_TREND',[1.3,2,3],[50,35,15]]:['WEAK_RANGING',[1.2,1.5,2.5],[50,35,15]]
}
function levels(x){
 const E=x.latest_1m_price,C=x.close_price,A=x.atr_1h,t=Number(x.tickSize);
 const s=x.signal_direction==='LONG'?1:x.signal_direction==='SHORT'?-1:0;
 const fail=reason=>({...x,tpsl_calculated:false,reason,entry_calculated:false,is_valid_entry:false});
 if(!s)return fail('NEUTRAL');
 if(x.tier!==1||![E,C,A,t,Number(x.stepSize)].every(v=>Number.isFinite(v)&&v>0)||!Number.isFinite(x.trend_score))return fail('MISSING_MARKET_INPUT');
 if(Math.abs(E-C)/C>0.03||Math.abs(E-C)>t*(1+1e-8))return fail('PRICE_CONFLICT');
 if(Math.abs(grid(E,t)-E)>t*1e-7)return fail('ENTRY_OFF_GRID');
 const risk=Math.max(1.5*A,.005*E),[tp_strategy,k,w]=targets(x.trend_score);
 const stop=grid(E-s*risk,t,-s),tp=k.map(m=>grid(E+s*risk*m,t,-s));
 if(Math.min(stop,...tp)<=0||s*(E-stop)<=0||tp.some((a,i)=>s*(a-(i?tp[i-1]:E))<=0))return fail('GRID_COLLISION');
 return {...x,entry_price:E,stop_loss:stop,sl_distance_pct:100*Math.abs(stop-E)/E,
 take_profit_1:tp[0],take_profit_2:tp[1],take_profit_3:tp[2],tp1_allocation:w[0],tp2_allocation:w[1],tp3_allocation:w[2],
 tpsl_calculated:true,tp_strategy,risk:Math.abs(stop-E),side:s,targets:tp,allocations:w}
}
function rr(E,SL,s,prices,weights,tier=1){
 const f=policy.fee,l=policy.slippage,R=Math.abs(E-SL),G=prices.reduce((sum,z,i)=>sum+s*(z-E)*weights[i]/100,0)/R;
 const d=R/E,a=1-s*f,X=E*(1+s*l),Z=SL*(1-s*l);
 const win=prices.reduce((sum,z,i)=>sum+weights[i]/100*(s*(z-X)-f*(z+X)),0);
 const loss=s*(X-Z)+f*(X+Z);
 const fee_adjusted_rr=(a*G*d-2*f)/(a*d+2*f),estimated_net_rr=win/loss,minimum=[null,1.5,2,2.5][tier];
 return {gross_rr:G,fee_adjusted_rr,estimated_net_rr,minimum_rr:minimum,rr_filter_passed:tier===1&&Number.isFinite(estimated_net_rr)&&estimated_net_rr>=minimum,rr_bonus:0,rr_bonus_applied_to_total:0}
}
function risk(x){return x.tpsl_calculated?{...x,...rr(x.entry_price,x.stop_loss,x.side,x.targets,x.allocations,x.tier)}:x}
function structure(rows){
 const lows=[],highs=[];
 for(let i=2;i<rows.length-2;i++){
  const other=[rows[i-2],rows[i-1],rows[i+1],rows[i+2]];
  if(other.every(a=>+a[3]>+rows[i][3]))lows.push(+rows[i][3]);
  if(other.every(a=>+a[2]<+rows[i][2]))highs.push(+rows[i][2])
 }
 return {lows,highs}
}
function zone(x){
 if(!x.tpsl_calculated)return x;
 const E=x.entry_price,s=x.side,t=+x.tickSize,h=Math.min(.25*x.atr_1h,.015*E);
 const lo=grid(E-h,t,1),hi=grid(E+h,t,-1);
 const sup=Math.max(...(x.structure?.lows||[]).filter(a=>a<E)),res=Math.min(...(x.structure?.highs||[]).filter(a=>a>E));
 const wall=s>0?res:sup,base=s>0?sup:res;
 return {...x,entry_calculated:true,entry_min:lo,entry_max:hi,zone_width:2*h/E,
 nearest_support:Number.isFinite(sup)?sup:null,nearest_resistance:Number.isFinite(res)?res:null,
 stop_structure_valid:Number.isFinite(base)?s*(base-x.stop_loss)>0:null,
 target_obstruction:Number.isFinite(wall)?s*(x.take_profit_1-wall)>=0:null,
 is_valid_entry:lo<=E&&hi>=E&&2*h/E<=.015+1e-14&&(s>0?x.stop_loss<lo&&x.targets.every(v=>v>hi):x.stop_loss>hi&&x.targets.every(v=>v<lo))}
}
function filters(x){
 const a=x.adx_2h,floor=a>=25?70:a>=20?65:a>=15?60:55;
 const checks={data:x.data_status==='VALID'&&Number.isFinite(a)&&a>0&&x.tier===1&&Number.isInteger(x.rank_position)&&x.rank_position>=1&&x.rank_position<=5,
 direction:['LONG','SHORT'].includes(x.signal_direction),levels:x.tpsl_calculated===true,entry_validation:x.tpsl_calculated?x.entry_calculated===true&&x.is_valid_entry===true:null,
 volume_ratio:Number.isFinite(x.volume_ratio)&&x.volume_ratio>=.5,net_rr:x.tpsl_calculated?x.rr_filter_passed===true:null,
 score_floor:Number.isFinite(x.total_score)&&x.total_score>=floor};
 const reasons=Object.keys(checks).filter(k=>checks[k]===false);
 return {...x,floor,checks:Object.fromEntries(Object.entries(checks).map(([k,passed])=>[k,passed===null?null:{passed}])),reasons,eligible:!reasons.length}
}
function market(x,bars,book,now){
 const s=x.side,ask=+book?.askPrice,bid=+book?.bidPrice,age=now-book?.time;
 const half_spread=(ask-bid)/(ask+bid),qty=+(s>0?book?.askQty:book?.bidQty);
 const review=book?.symbol!==x.symbol||![ask,bid,+book?.askQty,+book?.bidQty,+book?.time].every(v=>Number.isFinite(v)&&v>0)||ask<bid||age>policy.maxAge||age<0||half_spread>policy.maxHalfSpread||x.quantity>qty;
 const top={bidPrice:book?.bidPrice??null,askPrice:book?.askPrice??null,bidQty:book?.bidQty??null,askQty:book?.askQty??null,time:book?.time??null,half_spread:Number.isFinite(half_spread)?half_spread:null,review,quantity_covered:x.quantity&&qty>0?x.quantity<=qty:null};
 let stale=null;
 if(x.eligible){
 const start=x.T,valid=Array.isArray(bars)&&bars.length>0&&bars.every((k,i)=>Array.isArray(k)&&k[0]===start+60000*i&&k[0]<=now&&+k[3]>0&&Number.isFinite(+k[2])&&+k[2]>=+k[3])&&bars.at(-1)[0]+60000>now;
 if(!valid)stale='MISSING_FRESHNESS';
 else{
 const high=Math.max(...bars.map(k=>+k[2]),...(top.time>=start&&top.time<=now&&!review?[bid]:[]));
 const low=Math.min(...bars.map(k=>+k[3]),...(top.time>=start&&top.time<=now&&!review?[ask]:[]));
 if(s>0?low<=x.stop_loss:high>=x.stop_loss)stale='SL_ALREADY_REACHED';
 else if(s>0?high>=x.take_profit_1:low<=x.take_profit_1)stale='TP1_ALREADY_REACHED'
 }}
 const checks={...x.checks,freshness:x.eligible?{passed:!stale,reason:stale}:null};
 return {...x,eligible:x.eligible&&!stale,checks,book:top,invalid:stale==='MISSING_FRESHNESS'||!x.checks.data.passed||['MISSING_MARKET_INPUT','PRICE_CONFLICT','ENTRY_OFF_GRID'].includes(x.reason),reasons:[...x.reasons,...(stale?[stale]:[])],
 quality:{direction:x.signal_direction,strength:{trend:x.trend_score,momentum:x.momentum_score},entry:checks.entry_validation?.passed??null,risk:x.estimated_net_rr??null,data:checks.data.passed&&stale!=='MISSING_FRESHNESS',cost_review:review}}
}
function rank(rows){
 const pass=rows.filter(x=>x.eligible&&!x.invalid).sort((a,b)=>b.total_score-a.total_score||a.rank_position-b.rank_position||(a.symbol<b.symbol?-1:a.symbol>b.symbol?1:0)).slice(0,5);
 return rows.map(x=>{const i=pass.indexOf(x);return {...x,final_rank:i<0?null:i+1,status:x.invalid?'INVALID_DATA':!x.eligible?'REJECTED':i<0?'NOT_SELECTED':'SELECTED'}})
}
function payload(x){
 if(x.status!=='SELECTED'||!x.eligible||!x.final_rank)throw Error('NOT_SELECTED');
 const keys='scan_cycle_id symbol tier signal_direction final_rank entry_price stop_loss entry_min entry_max tp1_allocation tp2_allocation tp3_allocation sl_distance_pct total_score cycle_timestamp market_condition fee_adjusted_rr atr_percentage_1h tp_strategy signal_strength confidence_level gross_rr estimated_net_rr strategy_version config_version config_hash'.split(' ');
 const pick=list=>Object.fromEntries(list.map(k=>[k,x[k]??null]));
 return {...pick(keys),run_id:'b4',exchange:'binancefutures',market:'USDM',timeframe:'2h',tp1:x.take_profit_1,tp2:x.take_profit_2,tp3:x.take_profit_3,
 suggested_leverage:null,entry_quality:x.is_valid_entry?'VALID':'INVALID',
 score_snapshot:{momentum:x.momentum_score,trend:x.trend_score,volatility:x.volatility_score,volume:x.volume_score,price_action:x.price_action_score,total:x.total_score,pre_rr_bonus:x.total_score,rr_bonus:0,weights:x.applied_weights,
 direction:x.signal_direction,regime:x.market_condition,rank:x.final_rank,quality:x.quality,book:x.book,costs:policy,config:x.score_config,source_hash:x.input_hash,
 ...pick('rank_position tickSize stepSize adx_2h atr_1h ema_20_2h ema_50_2h ema_200_2h rsi_2h rsi_1h macd_histogram_2h volume_ratio bbw_1h mfi_2h vwap_1h nearest_support nearest_resistance stop_structure_valid target_obstruction'.split(' '))}}
}
module.exports={policy,grid,targets,levels,rr,risk,structure,zone,filters,market,rank,payload};