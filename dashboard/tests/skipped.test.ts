import {it,expect} from 'vitest';
import {summarize,type Shadow} from '../src/lib/skipped';
it('isolates closed simulations from open, expired and uncertain signals',()=>{
 const rows=['OPEN','EXPIRED','DATA_GAP','AMBIGUOUS','WAITING'].map(status=>({status,pnl:10} as Shadow));
 expect(summarize(rows)).toMatchObject({winRate:null,net:null,unclear:2});
 expect(summarize([...rows,{status:'CLOSED',pnl:-2,r:-1} as Shadow,{status:'CLOSED',pnl:4,r:2} as Shadow])).toMatchObject({total:7,done:2,net:2,avg:1,meanR:0.5,winRate:50});
});
