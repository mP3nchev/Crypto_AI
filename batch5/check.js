const assert=require("node:assert/strict");
const code=require("./scan.patch.json")[0].parameters.jsCode;
const run=new Function('$input','$',code);
function report(count,archived=false){
 const body={run_id:'b4',expected_symbols:5,metrics:{confirmed:3},paper_positions:count,status:'OK',candidates:['SELECTED','SELECTED','SELECTED','REJECTED','REJECTED'].map((status,i)=>({symbol:'T'+i,status}))};
 return run({first:()=>({json:{statusCode:200,body}})},name=>({isExecuted:archived&&name==='B4 Saved result'}))[0].json
}
assert.equal(report(3).paper_check,'MATCHED');
assert.equal(report(undefined,true).paper_check,'ARCHIVED');
for(const n of [undefined,0,2,4])assert.throws(()=>report(n),/PAPER_COUNT_MISMATCH/);
console.log('PASS matching positions, missing, excess, archived');