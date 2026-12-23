// Minimal stand-in for Google OAuth and the Drive API, for the token refresh test. Access tokens live TTL seconds.
const https=require('https'),fs=require('fs');const ttl=+process.env.TTL||2,files=new Map([['root',{id:'root',name:'My Drive',mimeType:'application/vnd.google-apps.folder',parents:[]}]]);let n=0;const live=new Map();
const log=l=>fs.appendFileSync('/m/log',l+'\n'),out=(r,c,b)=>{r.writeHead(c,{'content-type':'application/json'});r.end(JSON.stringify(b))};
https.createServer({key:fs.readFileSync('/m/k.pem'),cert:fs.readFileSync('/m/c.pem')},(q,r)=>{const chunks=[];q.on('data',d=>chunks.push(d));q.on('end',()=>{
 const body=Buffer.concat(chunks),u=new URL(q.url,'https://x'),p=u.pathname;
 if(p==='/token'){const f=new URLSearchParams(body.toString());if(f.get('grant_type')!=='refresh_token'||f.get('refresh_token')!=='R1'||fs.existsSync('/m/revoked')){log('refresh refused');return out(r,400,{error:'invalid_grant'})}
  const t='A'+(++n);live.set(t,Date.now()+ttl*1000);log('refresh '+t);return out(r,200,{access_token:t,token_type:'Bearer',expires_in:ttl})}
 const t=(q.headers.authorization||'').replace('Bearer ','');if(!(live.get(t)>Date.now())){log('401 '+(live.has(t)?'expired':'unknown'));return out(r,401,{error:{code:401,message:'Invalid Credentials',errors:[{reason:'authError'}]}})}
 log('api '+t);const id=p.split('/').pop();
 const view=f=>({id:f.id,name:f.name,mimeType:f.mimeType,parents:f.parents,trashed:false,size:f.data?String(f.data.length):undefined,md5Checksum:f.data?require('crypto').createHash('md5').update(f.data).digest('hex'):undefined,modifiedTime:'2026-01-01T00:00:00.000Z',createdTime:'2026-01-01T00:00:00.000Z',capabilities:{canDownload:true}});
 if(p.startsWith('/upload/')){const b=q.headers['content-type'].match(/boundary="?([^";]+)/)[1],s=body.toString('latin1').split('--'+b),meta=JSON.parse(s[1].slice(s[1].indexOf('\r\n\r\n')+4)),d=s[2].slice(s[2].indexOf('\r\n\r\n')+4,-2);const f={id:'f'+files.size+Date.now(),name:meta.name,mimeType:meta.mimeType||'application/octet-stream',parents:meta.parents,data:Buffer.from(d,'latin1')};files.set(f.id,f);return out(r,200,view(f))}
 if(p.endsWith('/files')&&q.method==='POST'){const m=JSON.parse(body);const f={id:'d'+files.size+Date.now(),name:m.name,mimeType:m.mimeType,parents:m.parents};files.set(f.id,f);return out(r,200,view(f))}
 if(p.endsWith('/files')){const s=u.searchParams.get('q')||'',par=[...s.matchAll(/'([^']+)' in parents/g)].map(m=>m[1]),nm=[...s.matchAll(/name\s*=\s*'([^']+)'/g)].map(m=>m[1]),dir=/mimeType\s*=\s*'application\/vnd.google-apps.folder'/.test(s);return out(r,200,{files:[...files.values()].filter(f=>f.id!=='root'&&(!par.length||par.some(x=>f.parents?.includes(x)))&&(!nm.length||nm.includes(f.name))&&(!dir||f.mimeType.endsWith('folder'))).map(view)})}
 const f=files.get(id);if(!f)return out(r,404,{error:{code:404,message:'nf'}});
 if(q.method==='DELETE'){files.delete(id);r.writeHead(204);return r.end()}
 if(q.method==='PATCH'){files.delete(id);return out(r,200,view(f))}
 if(u.searchParams.get('alt')==='media'){r.writeHead(200,{'content-length':f.data.length});return r.end(f.data)}
 out(r,200,view(f))})}).listen(443);
