#!/usr/bin/env bash
# Tests archive_tags.sh against a stand-in for gh. No network.
set -Eeuo pipefail
cd "$(dirname "$0")/../.."; d=$(mktemp -d); trap 'rm -rf "$d"' EXIT; n=0
cat > "$d/gh" <<'G'
#!/usr/bin/env node
const fs=require('fs'),f=process.env.DB,s=JSON.parse(fs.readFileSync(f)),a=process.argv.slice(2);const post=a.includes('POST'),url=a.find(x=>x.startsWith('repos/')).split('/').slice(3).join('/'),kv=Object.fromEntries(a.flatMap((x,i)=>a[i-1]==='-f'?[[x.slice(0,x.indexOf('=')),x.slice(x.indexOf('=')+1)]]:[]));
const die=()=>{console.error('HTTP error');process.exit(1)};if(s.down)die();
if(post){s.writes++;if(url==='git/tags'){const h=String(s.writes).padStart(40,'a');s.objs[h]='commit '+kv.object;console.log(h)}else{const r=kv.ref;if(s.refs[r])die();s.refs[r]='tag '+kv.sha;console.log(r)}fs.writeFileSync(f,JSON.stringify(s));process.exit()}
if(url.startsWith('git/matching-refs/tags/')){for(const[k,v]of Object.entries(s.refs))console.log(k,v)}
else if(url.startsWith('git/ref/heads/')){const v=s.heads[url.slice(14)];v?console.log(v):die()}
else if(url.startsWith('git/tags/')){const v=s.objs[url.slice(9)];v?console.log(v):die()}else die();
G
chmod +x "$d/gh"; export PATH="$d:$PATH" DB="$d/db"
reset() { sed -n "s/^\(list='\)\{0,1\}\([a-zA-Z0-9-]* [0-9a-f]\{40\}\)'\{0,1\}$/\2/p" scripts/ops/archive_tags.sh | node -e 'const h={};let c=0;for(const l of require("fs").readFileSync(0,"utf8").trim().split("\n")){const[a,b]=l.split(" ");h["archive/2026-12-23/"+a]=b;c++}if(c!==6)throw c;require("fs").writeFileSync(process.env.DB,JSON.stringify({heads:h,refs:{},objs:{},writes:0}))'; }
set_() { node -e 'const fs=require("fs"),s=JSON.parse(fs.readFileSync(process.env.DB));eval(process.argv[1]);fs.writeFileSync(process.env.DB,JSON.stringify(s))' "$1"; }
writes() { node -p 'JSON.parse(require("fs").readFileSync(process.env.DB)).writes'; }
t() { scripts/ops/archive_tags.sh "$1" > "$d/out" 2>&1 && r=0 || r=$?; }
ok() { n=$((n+1)); echo "ok $n $1"; }
want() { [[ $r == "$1" && "$(writes)" == "$2" ]] && grep -q -- "$3" "$d/out" || { echo "FAIL $4: rc=$r writes=$(writes)"; cat "$d/out"; exit 1; }; ok "$4"; }
reset; t check; want 3 0 missing 'check writes nothing'
t create; want 0 12 'ALL 6 TAGS CORRECT' 'creates six annotated tags'
t create; want 0 12 'ALL 6 TAGS CORRECT' 'a second run writes nothing'
set_ 'delete s.refs["refs/tags/vps-archive-2026-12-23-main"]'; t create; want 0 14 'ALL 6 TAGS CORRECT' 'only the missing tag is created'
reset; set_ 's.heads["archive/2026-12-23/live-b10"]="0".repeat(40)'; t create; want 1 0 'STOP archive branch live-b10' 'moved branch: nothing is written'
reset; set_ 'delete s.heads["archive/2026-12-23/main"]'; t create; want 1 0 'STOP archive branch main is missing' 'missing branch: nothing is written'
reset; set_ 's.objs.x="commit "+"1".repeat(40);s.refs["refs/tags/vps-archive-2026-12-23-main"]="tag x"'; t create; want 1 0 'STOP tag of main points to' 'tag on another commit: nothing is written'
reset; set_ 's.refs["refs/tags/vps-archive-2026-12-23-main"]="commit "+s.heads["archive/2026-12-23/main"]'; t create; want 1 0 'not annotated' 'lightweight tag: nothing is written'
reset; set_ 's.down=1'; t create; want 1 0 'cannot read tags' 'GitHub unavailable is not read as missing'
[[ -z "$(grep -vE '^ *#' scripts/ops/archive_tags.sh | grep -nE 'DELETE|PATCH|PUT|force|git push' || true)" ]]; ok 'no call that moves or deletes'
echo "ALL PASS $n"
