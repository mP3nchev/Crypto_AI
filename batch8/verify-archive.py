"""Run after python batch8/archive.py, from repo root."""
import csv, io, json, zipfile, subprocess, hashlib
from pathlib import Path
root=Path('archive')
manifest=json.loads(Path('batch8/btc-manifest.json').read_text())
k=[]
for x in manifest:
    data=(root/(x['month']+'.zip')).read_bytes()
    if not x['verified'] or hashlib.sha256(data).hexdigest()!=x['sha256']:
        raise ValueError(x['month'])
    with zipfile.ZipFile(io.BytesIO(data)) as a:
        r=csv.reader(io.StringIO(a.read(a.namelist()[0]).decode()))
        k.extend([[int(x[0]),*x[1:6],int(x[6]),x[7]] for x in r if x[0].isdigit()])
subprocess.run(['node','-e',"""
const {A,DAY}=require('./batch8/engine.cjs'),rows=JSON.parse(require('fs').readFileSync(0,'utf8'));let n=0;
A.series(rows,rows.at(-1)[6]+1,'2h',rows.length);
for(let i=1092;i<=rows.length;i++){
 const T=rows[i-1][6]+1;if(T%DAY<28800000)continue;
 const fields=A.compute2h(A.series(rows.slice(i-1000,i),T,'2h',1000),T).fields;
 if(Object.keys(fields).length!==12||!Object.values(fields).every(Number.isFinite))throw Error(String(T));n++;
}
require('node:assert/strict').deepEqual([rows.length,n],[9852,5840]);
console.log('PASS 9852 BTCUSDT candles, 5840 slots x 12 fields. No P&L.');
"""],input=json.dumps(k).encode(),check=True)
