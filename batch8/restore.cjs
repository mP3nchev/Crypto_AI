'use strict';
const fs=require('node:fs'),assert=require('node:assert/strict');
const {hash}=require('./engine.cjs'),patch=require('./workflow.patch.json');
const expected={"scanner":"6be517f4b8d619fe54d6b083e7a25e915995baeac53cb59b9d864b57345c5ba6","monitor":"104b6b9adea4c38e891bb350250a3bdcb51ddbe57ade16bf09b29a78055b02a9"};
for(const f of ['scanner','monitor']){
 const w=JSON.parse(fs.readFileSync(__dirname+'/'+f+'.json','utf8')), [add,wire]=patch[f];
 assert.equal(w.active,false);assert.equal(w.settings.timezone,'UTC');
 const n=w.nodes.find(x=>x.name===wire.target);assert.deepEqual(n,add.node);
 const fn=new Function('$input','$',n.parameters.jsCode);
 for(const [scheduled,r,phase] of [[true,{status:'OK'},'TECHNICAL'],[false,{status:'OK'},'PROBE'],[true,{skip:true},'ARCHIVE'],[true,{status:'DATA_GAP'},'TECHNICAL']]){
 const [out]=fn({all:()=>[{json:r}]},()=>({isExecuted:scheduled}));
 assert.equal(out.json.b8.phase,phase);assert(!out.json.b8.eligible_for_forward);assert.equal(out.json.b8.blocked,r.status==='DATA_GAP')
 }
 const trigger=w.nodes.filter(x=>x.type.endsWith('.scheduleTrigger'));assert.equal(trigger.length,1);
 trigger[0].disabled=true;
 assert.equal(w.connections[wire.source].main[0][0].node,n.name);
 delete w.connections[wire.source];w.nodes=w.nodes.filter(x=>x!==n);
 delete trigger[0].disabled; // Restore previous inactive definition, never publish.
 assert.equal(hash(JSON.stringify(w,null,1)+'\n'),expected[f]);
 console.log(f,'PASS inactive export, evidence, B7 restore hash')
}
