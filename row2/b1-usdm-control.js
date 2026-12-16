'use strict';
// Manual USD-M control, one contract per run. Bind Header Auth in n8n.
// Supply local symbol IDs from the target environment. No persistence or delivery.
// Downstream Code nodes and Merge use the existing row3 and row4 sources.
module.exports = function parameters(ids) {
  const local = {};
  for (const symbol of ['BTCUSDT','ETHUSDT','SOLUSDT']) {
    if (!Number.isSafeInteger(ids[symbol]) || ids[symbol] <= 0) throw Error('Invalid symbol ID');
    local[symbol] = ids[symbol];
  }
  if (new Set(Object.values(local)).size !== 3) throw Error('Duplicate symbol ID');
  const config = {
  "B1 Run Inputs": {
    "jsCode": "const symbol='BTCUSDT'; const ids=__SYMBOL_IDS__;return [{json:{T:0,run_id:'b1',started_at:Date.now(),symbol,symbol_id:ids[symbol],data_status:'VALID'}}];"
  },
  "B1 Binance clock": {
    "url": "https://fapi.binance.com/fapi/v1/time",
    "options": {
      "response": {
        "response": {
          "fullResponse": true,
          "neverError": true,
          "responseFormat": "json"
        }
      },
      "timeout": 30000
    }
  },
  "B1 Binance clock status": {
    "jsCode": "function retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\n\nconst r=$input.first().json, status=Number(r.statusCode||0);\nconst quota=/too many constructs/i.test(String(r.body?.error||''));\nconst now=Date.now();\nconst delay=quota?null:retry(status,$runIndex,r.headers?.['retry-after'],now,$('B1 Run Inputs').first().json.started_at+2700000);\nif(delay===null&&status!==200)throw Error('FAILED '+\"Binance clock\"+' '+(quota?'PLAN_LIMIT':status));\nreturn [{json:{statusCode:status,body:r.body??null,delay:delay===null?0:Math.ceil(delay/1000)},pairedItem:{item:0}}];"
  },
  "B1 Binance clock retry": {
    "conditions": {
      "options": {
        "caseSensitive": true,
        "leftValue": "",
        "typeValidation": "strict",
        "version": 2
      },
      "conditions": [
        {
          "id": "delay",
          "leftValue": "={{ $json.delay }}",
          "rightValue": 0,
          "operator": {
            "type": "number",
            "operation": "gt"
          }
        }
      ],
      "combinator": "and"
    },
    "options": {}
  },
  "B1 Binance clock wait": {
    "amount": "={{ $json.delay }}"
  },
  "B1 Binance clock OK": {
    "jsCode": "return $input.all();"
  },
  "B1 Cycle Context": {
    "jsCode": "const SPEC = {\n  '1h': {\n    rsi:      [['rsi_1h', 'value']],\n    macd:     [['macd_value_1h', 'valueMACD'], ['macd_signal_1h', 'valueMACDSignal'], ['macd_histogram_1h', 'valueMACDHist']],\n    vwap:     [['vwap_1h', 'value']],\n    obv:      [['obv_1h', 'value']],\n    atr:      [['atr_1h', 'value']],\n    bbw:      [['bbw_1h', 'value']],\n    ema20:    [['ema_20_1h', 'value']],\n    ema50:    [['ema_50_1h', 'value']],\n    stochrsi: [['stochrsi_k_1h', 'valueFastK'], ['stochrsi_d_1h', 'valueFastD']],\n  },\n  '15m': {\n    willr:    [['willr_15m', 'value']],\n    rsi:      [['rsi_15m', 'value']],\n  },\n};\nconst widths={'2h':7200000,'1h':3600000,'15m':900000,'1m':60000};\nfunction check(ok,msg){ if(!ok) throw Error(msg); }\nfunction cycle(run_id,T,serverTime,started_at){\n check(/^[A-Za-z0-9_-]{1,24}$/.test(run_id)&&Number.isSafeInteger(T)&&T>0&&T%widths['2h']===0&&Number.isSafeInteger(serverTime)&&T<=serverTime,'BAD_BOUNDARY');\n return {run_id,T,started_at,cycle_timestamp:new Date(T).toISOString(),scan_cycle_id:run_id+':USDM:2h:'+T};\n}\nfunction build(ctx,limit=2){\n const {symbol}=ctx;\n check(/^[A-Z0-9]+USDT$/.test(symbol)&&ctx.symbol_id&&ctx.scan_cycle_id&&!ctx.exclude_from_taapi&&ctx.data_status==='VALID','INVALID_INPUT');\n const common={rsi:{period:14},willr:{period:14},macd:{fastPeriod:12,slowPeriod:26,signalPeriod:9},\n  vwap:{anchorPeriod:'session'},atr:{period:14},bbw:{period:20},ema20:{period:20},ema50:{period:50},\n  stochrsi:{rsiPeriod:14,stochasticPeriod:14,kPeriod:5,dPeriod:3}};\n const constructs=Object.keys(SPEC).map(timeframe=>({id:symbol+'_'+timeframe,exchange:'binancefutures',symbol,timeframe,\n  indicators:Object.keys(SPEC[timeframe]).map(id=>({id,indicator:id.startsWith('ema')?'ema':id,...common[id],backtrack:1}))}));\n return limit===1?constructs.map(c=>({constructs:[c]})):[{constructs}];\n}\nfunction decode(ctx,envelopes){\n const expected=build(ctx)[0].constructs, fields={}, warnings=[];\n for(const {statusCode,body} of envelopes){\n  check(statusCode===200&&body&&typeof body==='object'&&!body.error,'HTTP_'+statusCode);\n  for(const id of Object.keys(body))check(expected.some(c=>c.id===id),'UNKNOWN_ID');\n }\n for(const {id,timeframe} of expected){\n  try{\n   const group=envelopes.flatMap(e=>e.body[id]?[e.body[id]]:[]);\n   check(group.length>0,'MISSING_'+id);\n   const out={};\n   for(const g of group)for(const [key,pairs] of Object.entries(SPEC[timeframe])){\n    const d=g[key],arr=v=>Array.isArray(v)?v:[v];\n    check(d&&!d._error&&!d.error&&(!d.errors||Array.isArray(d.errors)&&!d.errors.length),'MISSING_'+key);\n    const ts=arr(d.timestamp).map(t=>{check(Number.isSafeInteger(t)&&t>0,'TIMESTAMP');return t<1e11?t*1000:t});\n    const i=ts.indexOf(ctx.T-widths[timeframe]);\n    check(i>=0&&new Set(ts).size===ts.length,'STALE_'+key);\n    for(const [field,k] of pairs){\n     const vs=arr(d[k]),v=vs[i];\n     check(vs.length===ts.length&&Number.isFinite(v),'VALUE_'+field);\n     check(!(field in out)||v===out[field],'CONFLICT_'+field);\n     out[field]=v;\n    }\n   }\n   Object.assign(fields,out);\n  }catch(e){if(timeframe!=='15m')throw e;warnings.push(e.message)}\n }\n return {fields,warnings};\n}\nfunction series(body,T,tf,count,onboard){\n const w=widths[tf],unique=new Map();\n check(w&&Array.isArray(body)&&Number.isSafeInteger(T)&&T%w===0,'BAD_SERIES');\n for(const k of body){\n  check(Array.isArray(k)&&k.length>=8&&Number.isSafeInteger(k[0])&&k[0]%w===0,'GRID');\n  if(k[0]>=T)continue;\n  check(k[6]===k[0]+w-1&&k.slice(1,8).every(v=> (typeof v==='number'||typeof v==='string'&&v.trim())&&Number.isFinite(+v)),'BAD_NUMBER');\n  const [t,o,h,l,c,v,,q]=k.map(Number);\n  check(l>0&&l<=Math.min(o,c)&&h>=Math.max(o,c)&&v>=0&&q>=0,'BAD_OHLCV');\n  if(unique.has(t))check(JSON.stringify(unique.get(t))===JSON.stringify(k),'CONFLICT_CANDLE');\n  unique.set(t,k);\n }\n const rows=[...unique.values()].sort((a,b)=>a[0]-b[0]).slice(-count);\n if(tf==='2h'&&count===1000)check(rows.length>=200,'INSUFFICIENT_HISTORY');\n check(rows.length===count||(tf==='2h'&&count===1000&&Number.isSafeInteger(onboard)&&rows[0][0]===Math.floor(onboard/w)*w),'SHORT_PAGE');\n rows.forEach((k,i)=>check(k[0]===T-(rows.length-i)*w,'GAP'));\n return rows;\n}\nfunction enrich(ctx,data,raw,compute){\n const {T,symbol}=ctx;\n const rows=series(raw['2h'],T,'2h',1000,raw.onboard);\n const short=series(raw.short,T,'2h',20);\n check(short.every((k,i)=>k.slice(0,8).every((v,j)=>+v===+rows[rows.length-20+i][j])),'CANDLE_MISMATCH');\n const h=series(raw['1h'],T,'1h',12),m=series(raw['1m'],T,'1m',1)[0],k=rows.at(-1);\n const q=series(raw['15m'],T,'15m',1)[0];\n check([h.at(-1),q,m].every(a=>+a[4]===+k[4]),'CLOSE_MISMATCH');\n check(raw.ticker.symbol===symbol&&Number.isFinite(+raw.ticker.quoteVolume)&&+raw.ticker.quoteVolume>0,'TICKER');\n const {fields}=compute(rows,T);\n check(Object.keys(fields).length===12&&Object.values(fields).every(Number.isFinite),'INVALID_2H');\n const median=a=>{const s=a.map(x=>+x[5]).sort((a,b)=>a-b);return (s[s.length/2-1]+s[s.length/2])/2};\n check(median(h)>0,'MEDIAN');\n return {...ctx,...data.fields,...fields,warnings:data.warnings,history:{start:rows[0][0],end:k[6],count:rows.length},\n  rank_position:1,cs_volume:+raw.ticker.quoteVolume,open_price:+k[1],high_price:+k[2],low_price:+k[3],close_price:+k[4],\n  latest_1m_price:+m[4],volume:+k[5],candle_volume:+h.at(-1)[5],median_volume_1h:median(h),median_volume_2h:median(short),\n  sma_20:short.reduce((s,x)=>s+Number(x[4]),0)/20};\n}\nfunction retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\n\nconst x=$('B1 Run Inputs').first().json, server=$input.first().json.body.serverTime;\nconst T=x.T||Math.floor(server/7200000)*7200000;\nreturn [{json:{...x,...cycle(x.run_id,T,server,x.started_at)},pairedItem:{item:0}}];"
  },
  "B1 Binance Fetch Symbols": {
    "url": "={{ 'https://fapi.binance.com/fapi/v1/ticker/24hr?symbol=' + $('B1 Cycle Context').first().json.symbol }}",
    "options": {
      "response": {
        "response": {
          "fullResponse": true,
          "neverError": true,
          "responseFormat": "json"
        }
      },
      "timeout": 30000
    }
  },
  "B1 Binance Fetch Symbols status": {
    "jsCode": "function retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\n\nconst r=$input.first().json, status=Number(r.statusCode||0);\nconst quota=/too many constructs/i.test(String(r.body?.error||''));\nconst now=Date.now();\nconst delay=quota?null:retry(status,$runIndex,r.headers?.['retry-after'],now,$('B1 Run Inputs').first().json.started_at+2700000);\nif(delay===null&&status!==200)throw Error('FAILED '+\"Binance Fetch Symbols\"+' '+(quota?'PLAN_LIMIT':status));\nreturn [{json:{statusCode:status,body:r.body??null,delay:delay===null?0:Math.ceil(delay/1000)},pairedItem:{item:0}}];"
  },
  "B1 Binance Fetch Symbols retry": {
    "conditions": {
      "options": {
        "caseSensitive": true,
        "leftValue": "",
        "typeValidation": "strict",
        "version": 2
      },
      "conditions": [
        {
          "id": "delay",
          "leftValue": "={{ $json.delay }}",
          "rightValue": 0,
          "operator": {
            "type": "number",
            "operation": "gt"
          }
        }
      ],
      "combinator": "and"
    },
    "options": {}
  },
  "B1 Binance Fetch Symbols wait": {
    "amount": "={{ $json.delay }}"
  },
  "B1 Binance Fetch Symbols OK": {
    "jsCode": "return $input.all();"
  },
  "B1 Separation of Requests": {
    "jsCode": "const SPEC = {\n  '1h': {\n    rsi:      [['rsi_1h', 'value']],\n    macd:     [['macd_value_1h', 'valueMACD'], ['macd_signal_1h', 'valueMACDSignal'], ['macd_histogram_1h', 'valueMACDHist']],\n    vwap:     [['vwap_1h', 'value']],\n    obv:      [['obv_1h', 'value']],\n    atr:      [['atr_1h', 'value']],\n    bbw:      [['bbw_1h', 'value']],\n    ema20:    [['ema_20_1h', 'value']],\n    ema50:    [['ema_50_1h', 'value']],\n    stochrsi: [['stochrsi_k_1h', 'valueFastK'], ['stochrsi_d_1h', 'valueFastD']],\n  },\n  '15m': {\n    willr:    [['willr_15m', 'value']],\n    rsi:      [['rsi_15m', 'value']],\n  },\n};\nconst widths={'2h':7200000,'1h':3600000,'15m':900000,'1m':60000};\nfunction check(ok,msg){ if(!ok) throw Error(msg); }\nfunction cycle(run_id,T,serverTime,started_at){\n check(/^[A-Za-z0-9_-]{1,24}$/.test(run_id)&&Number.isSafeInteger(T)&&T>0&&T%widths['2h']===0&&Number.isSafeInteger(serverTime)&&T<=serverTime,'BAD_BOUNDARY');\n return {run_id,T,started_at,cycle_timestamp:new Date(T).toISOString(),scan_cycle_id:run_id+':USDM:2h:'+T};\n}\nfunction build(ctx,limit=2){\n const {symbol}=ctx;\n check(/^[A-Z0-9]+USDT$/.test(symbol)&&ctx.symbol_id&&ctx.scan_cycle_id&&!ctx.exclude_from_taapi&&ctx.data_status==='VALID','INVALID_INPUT');\n const common={rsi:{period:14},willr:{period:14},macd:{fastPeriod:12,slowPeriod:26,signalPeriod:9},\n  vwap:{anchorPeriod:'session'},atr:{period:14},bbw:{period:20},ema20:{period:20},ema50:{period:50},\n  stochrsi:{rsiPeriod:14,stochasticPeriod:14,kPeriod:5,dPeriod:3}};\n const constructs=Object.keys(SPEC).map(timeframe=>({id:symbol+'_'+timeframe,exchange:'binancefutures',symbol,timeframe,\n  indicators:Object.keys(SPEC[timeframe]).map(id=>({id,indicator:id.startsWith('ema')?'ema':id,...common[id],backtrack:1+Math.floor(($('B1 Binance clock OK').first().json.body.serverTime-ctx.T)/widths[timeframe])}))}));\n return limit===1?constructs.map(c=>({constructs:[c]})):[{constructs}];\n}\nfunction decode(ctx,envelopes){\n const expected=build(ctx)[0].constructs, fields={}, warnings=[];\n for(const {statusCode,body} of envelopes){\n  check(statusCode===200&&body&&typeof body==='object'&&!body.error,'HTTP_'+statusCode);\n  for(const id of Object.keys(body))check(expected.some(c=>c.id===id),'UNKNOWN_ID');\n }\n for(const {id,timeframe} of expected){\n  try{\n   const group=envelopes.flatMap(e=>e.body[id]?[e.body[id]]:[]);\n   check(group.length>0,'MISSING_'+id);\n   const out={};\n   for(const g of group)for(const [key,pairs] of Object.entries(SPEC[timeframe])){\n    const d=g[key],arr=v=>Array.isArray(v)?v:[v];\n    check(d&&!d._error&&!d.error&&(!d.errors||Array.isArray(d.errors)&&!d.errors.length),'MISSING_'+key);\n    const ts=arr(d.timestamp).map(t=>{check(Number.isSafeInteger(t)&&t>0,'TIMESTAMP');return t<1e11?t*1000:t});\n    const i=ts.indexOf(ctx.T-widths[timeframe]);\n    check(i>=0&&new Set(ts).size===ts.length,'STALE_'+key);\n    for(const [field,k] of pairs){\n     const vs=arr(d[k]),v=vs[i];\n     check(vs.length===ts.length&&Number.isFinite(v),'VALUE_'+field);\n     check(!(field in out)||v===out[field],'CONFLICT_'+field);\n     out[field]=v;\n    }\n   }\n   Object.assign(fields,out);\n  }catch(e){if(timeframe!=='15m')throw e;warnings.push(e.message)}\n }\n return {fields,warnings};\n}\nfunction series(body,T,tf,count,onboard){\n const w=widths[tf],unique=new Map();\n check(w&&Array.isArray(body)&&Number.isSafeInteger(T)&&T%w===0,'BAD_SERIES');\n for(const k of body){\n  check(Array.isArray(k)&&k.length>=8&&Number.isSafeInteger(k[0])&&k[0]%w===0,'GRID');\n  if(k[0]>=T)continue;\n  check(k[6]===k[0]+w-1&&k.slice(1,8).every(v=> (typeof v==='number'||typeof v==='string'&&v.trim())&&Number.isFinite(+v)),'BAD_NUMBER');\n  const [t,o,h,l,c,v,,q]=k.map(Number);\n  check(l>0&&l<=Math.min(o,c)&&h>=Math.max(o,c)&&v>=0&&q>=0,'BAD_OHLCV');\n  if(unique.has(t))check(JSON.stringify(unique.get(t))===JSON.stringify(k),'CONFLICT_CANDLE');\n  unique.set(t,k);\n }\n const rows=[...unique.values()].sort((a,b)=>a[0]-b[0]).slice(-count);\n if(tf==='2h'&&count===1000)check(rows.length>=200,'INSUFFICIENT_HISTORY');\n check(rows.length===count||(tf==='2h'&&count===1000&&Number.isSafeInteger(onboard)&&rows[0][0]===Math.floor(onboard/w)*w),'SHORT_PAGE');\n rows.forEach((k,i)=>check(k[0]===T-(rows.length-i)*w,'GAP'));\n return rows;\n}\nfunction enrich(ctx,data,raw,compute){\n const {T,symbol}=ctx;\n const rows=series(raw['2h'],T,'2h',1000,raw.onboard);\n const short=series(raw.short,T,'2h',20);\n check(short.every((k,i)=>k.slice(0,8).every((v,j)=>+v===+rows[rows.length-20+i][j])),'CANDLE_MISMATCH');\n const h=series(raw['1h'],T,'1h',12),m=series(raw['1m'],T,'1m',1)[0],k=rows.at(-1);\n const q=series(raw['15m'],T,'15m',1)[0];\n check([h.at(-1),q,m].every(a=>+a[4]===+k[4]),'CLOSE_MISMATCH');\n check(raw.ticker.symbol===symbol&&Number.isFinite(+raw.ticker.quoteVolume)&&+raw.ticker.quoteVolume>0,'TICKER');\n const {fields}=compute(rows,T);\n check(Object.keys(fields).length===12&&Object.values(fields).every(Number.isFinite),'INVALID_2H');\n const median=a=>{const s=a.map(x=>+x[5]).sort((a,b)=>a-b);return (s[s.length/2-1]+s[s.length/2])/2};\n check(median(h)>0,'MEDIAN');\n return {...ctx,...data.fields,...fields,warnings:data.warnings,history:{start:rows[0][0],end:k[6],count:rows.length},\n  rank_position:1,cs_volume:+raw.ticker.quoteVolume,open_price:+k[1],high_price:+k[2],low_price:+k[3],close_price:+k[4],\n  latest_1m_price:+m[4],volume:+k[5],candle_volume:+h.at(-1)[5],median_volume_1h:median(h),median_volume_2h:median(short),\n  sma_20:short.reduce((s,x)=>s+Number(x[4]),0)/20};\n}\nfunction retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\n\nconst ctx=$('B1 Cycle Context').first().json;\nreturn build(ctx).map(b=>({json:{...ctx,...b},pairedItem:{item:0}}));"
  },
  "B1 HTTP POST TAAPI BULK": {
    "method": "POST",
    "url": "https://v2.taapi.io/bulk",
    "authentication": "genericCredentialType",
    "genericAuthType": "httpHeaderAuth",
    "sendBody": true,
    "specifyBody": "json",
    "jsonBody": "={{ JSON.stringify({constructs:$('B1 Separation of Requests').first().json.constructs}) }}",
    "options": {
      "response": {
        "response": {
          "fullResponse": true,
          "neverError": true,
          "responseFormat": "json"
        }
      },
      "timeout": 60000
    }
  },
  "B1 HTTP POST TAAPI BULK status": {
    "jsCode": "function retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\n\nconst r=$input.first().json, status=Number(r.statusCode||0);\nconst quota=/too many constructs/i.test(String(r.body?.error||''));\nconst now=Date.now();\nconst delay=quota?null:retry(status,$runIndex,r.headers?.['retry-after'],now,$('B1 Run Inputs').first().json.started_at+2700000);\nif(delay===null&&status!==200)throw Error('FAILED '+\"HTTP POST TAAPI BULK\"+' '+(quota?'PLAN_LIMIT':status));\nreturn [{json:{statusCode:status,body:r.body??null,delay:delay===null?0:Math.ceil(delay/1000)},pairedItem:{item:0}}];"
  },
  "B1 HTTP POST TAAPI BULK retry": {
    "conditions": {
      "options": {
        "caseSensitive": true,
        "leftValue": "",
        "typeValidation": "strict",
        "version": 2
      },
      "conditions": [
        {
          "id": "delay",
          "leftValue": "={{ $json.delay }}",
          "rightValue": 0,
          "operator": {
            "type": "number",
            "operation": "gt"
          }
        }
      ],
      "combinator": "and"
    },
    "options": {}
  },
  "B1 HTTP POST TAAPI BULK wait": {
    "amount": "={{ $json.delay }}"
  },
  "B1 HTTP POST TAAPI BULK OK": {
    "jsCode": "return $input.all();"
  },
  "B1 TAAPI RESPONSE PROCESSOR": {
    "jsCode": "const SPEC = {\n  '1h': {\n    rsi:      [['rsi_1h', 'value']],\n    macd:     [['macd_value_1h', 'valueMACD'], ['macd_signal_1h', 'valueMACDSignal'], ['macd_histogram_1h', 'valueMACDHist']],\n    vwap:     [['vwap_1h', 'value']],\n    obv:      [['obv_1h', 'value']],\n    atr:      [['atr_1h', 'value']],\n    bbw:      [['bbw_1h', 'value']],\n    ema20:    [['ema_20_1h', 'value']],\n    ema50:    [['ema_50_1h', 'value']],\n    stochrsi: [['stochrsi_k_1h', 'valueFastK'], ['stochrsi_d_1h', 'valueFastD']],\n  },\n  '15m': {\n    willr:    [['willr_15m', 'value']],\n    rsi:      [['rsi_15m', 'value']],\n  },\n};\nconst widths={'2h':7200000,'1h':3600000,'15m':900000,'1m':60000};\nfunction check(ok,msg){ if(!ok) throw Error(msg); }\nfunction cycle(run_id,T,serverTime,started_at){\n check(/^[A-Za-z0-9_-]{1,24}$/.test(run_id)&&Number.isSafeInteger(T)&&T>0&&T%widths['2h']===0&&Number.isSafeInteger(serverTime)&&T<=serverTime,'BAD_BOUNDARY');\n return {run_id,T,started_at,cycle_timestamp:new Date(T).toISOString(),scan_cycle_id:run_id+':USDM:2h:'+T};\n}\nfunction build(ctx,limit=2){\n const {symbol}=ctx;\n check(/^[A-Z0-9]+USDT$/.test(symbol)&&ctx.symbol_id&&ctx.scan_cycle_id&&!ctx.exclude_from_taapi&&ctx.data_status==='VALID','INVALID_INPUT');\n const common={rsi:{period:14},willr:{period:14},macd:{fastPeriod:12,slowPeriod:26,signalPeriod:9},\n  vwap:{anchorPeriod:'session'},atr:{period:14},bbw:{period:20},ema20:{period:20},ema50:{period:50},\n  stochrsi:{rsiPeriod:14,stochasticPeriod:14,kPeriod:5,dPeriod:3}};\n const constructs=Object.keys(SPEC).map(timeframe=>({id:symbol+'_'+timeframe,exchange:'binancefutures',symbol,timeframe,\n  indicators:Object.keys(SPEC[timeframe]).map(id=>({id,indicator:id.startsWith('ema')?'ema':id,...common[id],backtrack:1}))}));\n return limit===1?constructs.map(c=>({constructs:[c]})):[{constructs}];\n}\nfunction decode(ctx,envelopes){\n const expected=build(ctx)[0].constructs, fields={}, warnings=[];\n for(const {statusCode,body} of envelopes){\n  check(statusCode===200&&body&&typeof body==='object'&&!body.error,'HTTP_'+statusCode);\n  for(const id of Object.keys(body))check(expected.some(c=>c.id===id),'UNKNOWN_ID');\n }\n for(const {id,timeframe} of expected){\n  try{\n   const group=envelopes.flatMap(e=>e.body[id]?[e.body[id]]:[]);\n   check(group.length>0,'MISSING_'+id);\n   const out={};\n   for(const g of group)for(const [key,pairs] of Object.entries(SPEC[timeframe])){\n    const d=g[key],arr=v=>Array.isArray(v)?v:[v];\n    check(d&&!d._error&&!d.error&&(!d.errors||Array.isArray(d.errors)&&!d.errors.length),'MISSING_'+key);\n    const ts=arr(d.timestamp).map(t=>{check(Number.isSafeInteger(t)&&t>0,'TIMESTAMP');return t<1e11?t*1000:t});\n    const i=ts.indexOf(ctx.T-widths[timeframe]);\n    check(i>=0&&new Set(ts).size===ts.length,'STALE_'+key);\n    for(const [field,k] of pairs){\n     const vs=arr(d[k]),v=vs[i];\n     check(vs.length===ts.length&&Number.isFinite(v),'VALUE_'+field);\n     check(!(field in out)||v===out[field],'CONFLICT_'+field);\n     out[field]=v;\n    }\n   }\n   Object.assign(fields,out);\n  }catch(e){if(timeframe!=='15m')throw e;warnings.push(e.message)}\n }\n return {fields,warnings};\n}\nfunction series(body,T,tf,count,onboard){\n const w=widths[tf],unique=new Map();\n check(w&&Array.isArray(body)&&Number.isSafeInteger(T)&&T%w===0,'BAD_SERIES');\n for(const k of body){\n  check(Array.isArray(k)&&k.length>=8&&Number.isSafeInteger(k[0])&&k[0]%w===0,'GRID');\n  if(k[0]>=T)continue;\n  check(k[6]===k[0]+w-1&&k.slice(1,8).every(v=> (typeof v==='number'||typeof v==='string'&&v.trim())&&Number.isFinite(+v)),'BAD_NUMBER');\n  const [t,o,h,l,c,v,,q]=k.map(Number);\n  check(l>0&&l<=Math.min(o,c)&&h>=Math.max(o,c)&&v>=0&&q>=0,'BAD_OHLCV');\n  if(unique.has(t))check(JSON.stringify(unique.get(t))===JSON.stringify(k),'CONFLICT_CANDLE');\n  unique.set(t,k);\n }\n const rows=[...unique.values()].sort((a,b)=>a[0]-b[0]).slice(-count);\n if(tf==='2h'&&count===1000)check(rows.length>=200,'INSUFFICIENT_HISTORY');\n check(rows.length===count||(tf==='2h'&&count===1000&&Number.isSafeInteger(onboard)&&rows[0][0]===Math.floor(onboard/w)*w),'SHORT_PAGE');\n rows.forEach((k,i)=>check(k[0]===T-(rows.length-i)*w,'GAP'));\n return rows;\n}\nfunction enrich(ctx,data,raw,compute){\n const {T,symbol}=ctx;\n const rows=series(raw['2h'],T,'2h',1000,raw.onboard);\n const short=series(raw.short,T,'2h',20);\n check(short.every((k,i)=>k.slice(0,8).every((v,j)=>+v===+rows[rows.length-20+i][j])),'CANDLE_MISMATCH');\n const h=series(raw['1h'],T,'1h',12),m=series(raw['1m'],T,'1m',1)[0],k=rows.at(-1);\n const q=series(raw['15m'],T,'15m',1)[0];\n check([h.at(-1),q,m].every(a=>+a[4]===+k[4]),'CLOSE_MISMATCH');\n check(raw.ticker.symbol===symbol&&Number.isFinite(+raw.ticker.quoteVolume)&&+raw.ticker.quoteVolume>0,'TICKER');\n const {fields}=compute(rows,T);\n check(Object.keys(fields).length===12&&Object.values(fields).every(Number.isFinite),'INVALID_2H');\n const median=a=>{const s=a.map(x=>+x[5]).sort((a,b)=>a-b);return (s[s.length/2-1]+s[s.length/2])/2};\n check(median(h)>0,'MEDIAN');\n return {...ctx,...data.fields,...fields,warnings:data.warnings,history:{start:rows[0][0],end:k[6],count:rows.length},\n  rank_position:1,cs_volume:+raw.ticker.quoteVolume,open_price:+k[1],high_price:+k[2],low_price:+k[3],close_price:+k[4],\n  latest_1m_price:+m[4],volume:+k[5],candle_volume:+h.at(-1)[5],median_volume_1h:median(h),median_volume_2h:median(short),\n  sma_20:short.reduce((s,x)=>s+Number(x[4]),0)/20};\n}\nfunction retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\n\nconst ctx=$('B1 Cycle Context').first().json;\ntry {\n const data=decode(ctx,$input.all().map(x=>x.json));\n return [{json:{...ctx,data},pairedItem:{item:0}}];\n} catch(e){return [{json:{...ctx,data_status:'INVALID',reason:e.message},pairedItem:{item:0}}]}"
  },
  "B1 Valid indicators": {
    "conditions": {
      "options": {
        "caseSensitive": true,
        "leftValue": "",
        "typeValidation": "strict",
        "version": 2
      },
      "conditions": [
        {
          "id": "status",
          "leftValue": "={{ $json.data_status }}",
          "rightValue": "VALID",
          "operator": {
            "type": "string",
            "operation": "equals"
          }
        }
      ],
      "combinator": "and"
    },
    "options": {}
  },
  "B1 Valid BTCUSDT": {
    "jsCode": "return $input.all();"
  },
  "B1 Rejected input": {
    "jsCode": "return $input.all();"
  },
  "B1 Binance Klines 2h": {
    "url": "={{ 'https://fapi.binance.com/fapi/v1/klines?symbol=' + $('B1 Cycle Context').first().json.symbol + '&interval=2h&limit=1000&endTime=' + ($('B1 Cycle Context').first().json.T - 1) }}",
    "options": {
      "response": {
        "response": {
          "fullResponse": true,
          "neverError": true,
          "responseFormat": "json"
        }
      },
      "timeout": 30000
    }
  },
  "B1 Binance Klines 2h status": {
    "jsCode": "function retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\n\nconst r=$input.first().json, status=Number(r.statusCode||0);\nconst quota=/too many constructs/i.test(String(r.body?.error||''));\nconst now=Date.now();\nconst delay=quota?null:retry(status,$runIndex,r.headers?.['retry-after'],now,$('B1 Run Inputs').first().json.started_at+2700000);\nif(delay===null&&status!==200)throw Error('FAILED '+\"Binance Klines 2h\"+' '+(quota?'PLAN_LIMIT':status));\nreturn [{json:{statusCode:status,body:r.body??null,delay:delay===null?0:Math.ceil(delay/1000)},pairedItem:{item:0}}];"
  },
  "B1 Binance Klines 2h retry": {
    "conditions": {
      "options": {
        "caseSensitive": true,
        "leftValue": "",
        "typeValidation": "strict",
        "version": 2
      },
      "conditions": [
        {
          "id": "delay",
          "leftValue": "={{ $json.delay }}",
          "rightValue": 0,
          "operator": {
            "type": "number",
            "operation": "gt"
          }
        }
      ],
      "combinator": "and"
    },
    "options": {}
  },
  "B1 Binance Klines 2h wait": {
    "amount": "={{ $json.delay }}"
  },
  "B1 Binance Klines 2h OK": {
    "jsCode": "return $input.all();"
  },
  "B1 Binance Klines short": {
    "url": "={{ 'https://fapi.binance.com/fapi/v1/klines?symbol=' + $('B1 Cycle Context').first().json.symbol + '&interval=2h&limit=20&endTime=' + ($('B1 Cycle Context').first().json.T - 1) }}",
    "options": {
      "response": {
        "response": {
          "fullResponse": true,
          "neverError": true,
          "responseFormat": "json"
        }
      },
      "timeout": 30000
    }
  },
  "B1 Binance Klines short status": {
    "jsCode": "function retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\n\nconst r=$input.first().json, status=Number(r.statusCode||0);\nconst quota=/too many constructs/i.test(String(r.body?.error||''));\nconst now=Date.now();\nconst delay=quota?null:retry(status,$runIndex,r.headers?.['retry-after'],now,$('B1 Run Inputs').first().json.started_at+2700000);\nif(delay===null&&status!==200)throw Error('FAILED '+\"Binance Klines short\"+' '+(quota?'PLAN_LIMIT':status));\nreturn [{json:{statusCode:status,body:r.body??null,delay:delay===null?0:Math.ceil(delay/1000)},pairedItem:{item:0}}];"
  },
  "B1 Binance Klines short retry": {
    "conditions": {
      "options": {
        "caseSensitive": true,
        "leftValue": "",
        "typeValidation": "strict",
        "version": 2
      },
      "conditions": [
        {
          "id": "delay",
          "leftValue": "={{ $json.delay }}",
          "rightValue": 0,
          "operator": {
            "type": "number",
            "operation": "gt"
          }
        }
      ],
      "combinator": "and"
    },
    "options": {}
  },
  "B1 Binance Klines short wait": {
    "amount": "={{ $json.delay }}"
  },
  "B1 Binance Klines short OK": {
    "jsCode": "return $input.all();"
  },
  "B1 Binance Klines 1h": {
    "url": "={{ 'https://fapi.binance.com/fapi/v1/klines?symbol=' + $('B1 Cycle Context').first().json.symbol + '&interval=1h&limit=12&endTime=' + ($('B1 Cycle Context').first().json.T - 1) }}",
    "options": {
      "response": {
        "response": {
          "fullResponse": true,
          "neverError": true,
          "responseFormat": "json"
        }
      },
      "timeout": 30000
    }
  },
  "B1 Binance Klines 1h status": {
    "jsCode": "function retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\n\nconst r=$input.first().json, status=Number(r.statusCode||0);\nconst quota=/too many constructs/i.test(String(r.body?.error||''));\nconst now=Date.now();\nconst delay=quota?null:retry(status,$runIndex,r.headers?.['retry-after'],now,$('B1 Run Inputs').first().json.started_at+2700000);\nif(delay===null&&status!==200)throw Error('FAILED '+\"Binance Klines 1h\"+' '+(quota?'PLAN_LIMIT':status));\nreturn [{json:{statusCode:status,body:r.body??null,delay:delay===null?0:Math.ceil(delay/1000)},pairedItem:{item:0}}];"
  },
  "B1 Binance Klines 1h retry": {
    "conditions": {
      "options": {
        "caseSensitive": true,
        "leftValue": "",
        "typeValidation": "strict",
        "version": 2
      },
      "conditions": [
        {
          "id": "delay",
          "leftValue": "={{ $json.delay }}",
          "rightValue": 0,
          "operator": {
            "type": "number",
            "operation": "gt"
          }
        }
      ],
      "combinator": "and"
    },
    "options": {}
  },
  "B1 Binance Klines 1h wait": {
    "amount": "={{ $json.delay }}"
  },
  "B1 Binance Klines 1h OK": {
    "jsCode": "return $input.all();"
  },
  "B1 Binance Klines 15m": {
    "url": "={{ 'https://fapi.binance.com/fapi/v1/klines?symbol=' + $('B1 Cycle Context').first().json.symbol + '&interval=15m&limit=1&endTime=' + ($('B1 Cycle Context').first().json.T - 1) }}",
    "options": {
      "response": {
        "response": {
          "fullResponse": true,
          "neverError": true,
          "responseFormat": "json"
        }
      },
      "timeout": 30000
    }
  },
  "B1 Binance Klines 15m status": {
    "jsCode": "function retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\n\nconst r=$input.first().json, status=Number(r.statusCode||0);\nconst quota=/too many constructs/i.test(String(r.body?.error||''));\nconst now=Date.now();\nconst delay=quota?null:retry(status,$runIndex,r.headers?.['retry-after'],now,$('B1 Run Inputs').first().json.started_at+2700000);\nif(delay===null&&status!==200)throw Error('FAILED '+\"Binance Klines 15m\"+' '+(quota?'PLAN_LIMIT':status));\nreturn [{json:{statusCode:status,body:r.body??null,delay:delay===null?0:Math.ceil(delay/1000)},pairedItem:{item:0}}];"
  },
  "B1 Binance Klines 15m retry": {
    "conditions": {
      "options": {
        "caseSensitive": true,
        "leftValue": "",
        "typeValidation": "strict",
        "version": 2
      },
      "conditions": [
        {
          "id": "delay",
          "leftValue": "={{ $json.delay }}",
          "rightValue": 0,
          "operator": {
            "type": "number",
            "operation": "gt"
          }
        }
      ],
      "combinator": "and"
    },
    "options": {}
  },
  "B1 Binance Klines 15m wait": {
    "amount": "={{ $json.delay }}"
  },
  "B1 Binance Klines 15m OK": {
    "jsCode": "return $input.all();"
  },
  "B1 Binance Klines 1m": {
    "url": "={{ 'https://fapi.binance.com/fapi/v1/klines?symbol=' + $('B1 Cycle Context').first().json.symbol + '&interval=1m&limit=1&endTime=' + ($('B1 Cycle Context').first().json.T - 1) }}",
    "options": {
      "response": {
        "response": {
          "fullResponse": true,
          "neverError": true,
          "responseFormat": "json"
        }
      },
      "timeout": 30000
    }
  },
  "B1 Binance Klines 1m status": {
    "jsCode": "function retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\n\nconst r=$input.first().json, status=Number(r.statusCode||0);\nconst quota=/too many constructs/i.test(String(r.body?.error||''));\nconst now=Date.now();\nconst delay=quota?null:retry(status,$runIndex,r.headers?.['retry-after'],now,$('B1 Run Inputs').first().json.started_at+2700000);\nif(delay===null&&status!==200)throw Error('FAILED '+\"Binance Klines 1m\"+' '+(quota?'PLAN_LIMIT':status));\nreturn [{json:{statusCode:status,body:r.body??null,delay:delay===null?0:Math.ceil(delay/1000)},pairedItem:{item:0}}];"
  },
  "B1 Binance Klines 1m retry": {
    "conditions": {
      "options": {
        "caseSensitive": true,
        "leftValue": "",
        "typeValidation": "strict",
        "version": 2
      },
      "conditions": [
        {
          "id": "delay",
          "leftValue": "={{ $json.delay }}",
          "rightValue": 0,
          "operator": {
            "type": "number",
            "operation": "gt"
          }
        }
      ],
      "combinator": "and"
    },
    "options": {}
  },
  "B1 Binance Klines 1m wait": {
    "amount": "={{ $json.delay }}"
  },
  "B1 Binance Klines 1m OK": {
    "jsCode": "return $input.all();"
  },
  "B1 2H INDICATOR CALCULATOR": {
    "jsCode": "const SPEC = {\n  '1h': {\n    rsi:      [['rsi_1h', 'value']],\n    macd:     [['macd_value_1h', 'valueMACD'], ['macd_signal_1h', 'valueMACDSignal'], ['macd_histogram_1h', 'valueMACDHist']],\n    vwap:     [['vwap_1h', 'value']],\n    obv:      [['obv_1h', 'value']],\n    atr:      [['atr_1h', 'value']],\n    bbw:      [['bbw_1h', 'value']],\n    ema20:    [['ema_20_1h', 'value']],\n    ema50:    [['ema_50_1h', 'value']],\n    stochrsi: [['stochrsi_k_1h', 'valueFastK'], ['stochrsi_d_1h', 'valueFastD']],\n  },\n  '15m': {\n    willr:    [['willr_15m', 'value']],\n    rsi:      [['rsi_15m', 'value']],\n  },\n};\nconst widths={'2h':7200000,'1h':3600000,'15m':900000,'1m':60000};\nfunction check(ok,msg){ if(!ok) throw Error(msg); }\nfunction cycle(run_id,T,serverTime,started_at){\n check(/^[A-Za-z0-9_-]{1,24}$/.test(run_id)&&Number.isSafeInteger(T)&&T>0&&T%widths['2h']===0&&Number.isSafeInteger(serverTime)&&T<=serverTime,'BAD_BOUNDARY');\n return {run_id,T,started_at,cycle_timestamp:new Date(T).toISOString(),scan_cycle_id:run_id+':USDM:2h:'+T};\n}\nfunction build(ctx,limit=2){\n const {symbol}=ctx;\n check(/^[A-Z0-9]+USDT$/.test(symbol)&&ctx.symbol_id&&ctx.scan_cycle_id&&!ctx.exclude_from_taapi&&ctx.data_status==='VALID','INVALID_INPUT');\n const common={rsi:{period:14},willr:{period:14},macd:{fastPeriod:12,slowPeriod:26,signalPeriod:9},\n  vwap:{anchorPeriod:'session'},atr:{period:14},bbw:{period:20},ema20:{period:20},ema50:{period:50},\n  stochrsi:{rsiPeriod:14,stochasticPeriod:14,kPeriod:5,dPeriod:3}};\n const constructs=Object.keys(SPEC).map(timeframe=>({id:symbol+'_'+timeframe,exchange:'binancefutures',symbol,timeframe,\n  indicators:Object.keys(SPEC[timeframe]).map(id=>({id,indicator:id.startsWith('ema')?'ema':id,...common[id],backtrack:1}))}));\n return limit===1?constructs.map(c=>({constructs:[c]})):[{constructs}];\n}\nfunction decode(ctx,envelopes){\n const expected=build(ctx)[0].constructs, fields={}, warnings=[];\n for(const {statusCode,body} of envelopes){\n  check(statusCode===200&&body&&typeof body==='object'&&!body.error,'HTTP_'+statusCode);\n  for(const id of Object.keys(body))check(expected.some(c=>c.id===id),'UNKNOWN_ID');\n }\n for(const {id,timeframe} of expected){\n  try{\n   const group=envelopes.flatMap(e=>e.body[id]?[e.body[id]]:[]);\n   check(group.length>0,'MISSING_'+id);\n   const out={};\n   for(const g of group)for(const [key,pairs] of Object.entries(SPEC[timeframe])){\n    const d=g[key],arr=v=>Array.isArray(v)?v:[v];\n    check(d&&!d._error&&!d.error&&(!d.errors||Array.isArray(d.errors)&&!d.errors.length),'MISSING_'+key);\n    const ts=arr(d.timestamp).map(t=>{check(Number.isSafeInteger(t)&&t>0,'TIMESTAMP');return t<1e11?t*1000:t});\n    const i=ts.indexOf(ctx.T-widths[timeframe]);\n    check(i>=0&&new Set(ts).size===ts.length,'STALE_'+key);\n    for(const [field,k] of pairs){\n     const vs=arr(d[k]),v=vs[i];\n     check(vs.length===ts.length&&Number.isFinite(v),'VALUE_'+field);\n     check(!(field in out)||v===out[field],'CONFLICT_'+field);\n     out[field]=v;\n    }\n   }\n   Object.assign(fields,out);\n  }catch(e){if(timeframe!=='15m')throw e;warnings.push(e.message)}\n }\n return {fields,warnings};\n}\nfunction series(body,T,tf,count,onboard){\n const w=widths[tf],unique=new Map();\n check(w&&Array.isArray(body)&&Number.isSafeInteger(T)&&T%w===0,'BAD_SERIES');\n for(const k of body){\n  check(Array.isArray(k)&&k.length>=8&&Number.isSafeInteger(k[0])&&k[0]%w===0,'GRID');\n  if(k[0]>=T)continue;\n  check(k[6]===k[0]+w-1&&k.slice(1,8).every(v=> (typeof v==='number'||typeof v==='string'&&v.trim())&&Number.isFinite(+v)),'BAD_NUMBER');\n  const [t,o,h,l,c,v,,q]=k.map(Number);\n  check(l>0&&l<=Math.min(o,c)&&h>=Math.max(o,c)&&v>=0&&q>=0,'BAD_OHLCV');\n  if(unique.has(t))check(JSON.stringify(unique.get(t))===JSON.stringify(k),'CONFLICT_CANDLE');\n  unique.set(t,k);\n }\n const rows=[...unique.values()].sort((a,b)=>a[0]-b[0]).slice(-count);\n if(tf==='2h'&&count===1000)check(rows.length>=200,'INSUFFICIENT_HISTORY');\n check(rows.length===count||(tf==='2h'&&count===1000&&Number.isSafeInteger(onboard)&&rows[0][0]===Math.floor(onboard/w)*w),'SHORT_PAGE');\n rows.forEach((k,i)=>check(k[0]===T-(rows.length-i)*w,'GAP'));\n return rows;\n}\nfunction enrich(ctx,data,raw,compute){\n const {T,symbol}=ctx;\n const rows=series(raw['2h'],T,'2h',1000,raw.onboard);\n const short=series(raw.short,T,'2h',20);\n check(short.every((k,i)=>k.slice(0,8).every((v,j)=>+v===+rows[rows.length-20+i][j])),'CANDLE_MISMATCH');\n const h=series(raw['1h'],T,'1h',12),m=series(raw['1m'],T,'1m',1)[0],k=rows.at(-1);\n const q=series(raw['15m'],T,'15m',1)[0];\n check([h.at(-1),q,m].every(a=>+a[4]===+k[4]),'CLOSE_MISMATCH');\n check(raw.ticker.symbol===symbol&&Number.isFinite(+raw.ticker.quoteVolume)&&+raw.ticker.quoteVolume>0,'TICKER');\n const {fields}=compute(rows,T);\n check(Object.keys(fields).length===12&&Object.values(fields).every(Number.isFinite),'INVALID_2H');\n const median=a=>{const s=a.map(x=>+x[5]).sort((a,b)=>a-b);return (s[s.length/2-1]+s[s.length/2])/2};\n check(median(h)>0,'MEDIAN');\n return {...ctx,...data.fields,...fields,warnings:data.warnings,history:{start:rows[0][0],end:k[6],count:rows.length},\n  rank_position:1,cs_volume:+raw.ticker.quoteVolume,open_price:+k[1],high_price:+k[2],low_price:+k[3],close_price:+k[4],\n  latest_1m_price:+m[4],volume:+k[5],candle_volume:+h.at(-1)[5],median_volume_1h:median(h),median_volume_2h:median(short),\n  sma_20:short.reduce((s,x)=>s+Number(x[4]),0)/20};\n}\nfunction retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\nconst lastOf = (a) => a[a.length - 1];\n\nfunction sma(values, n) {                      // returns array aligned to input (NaN before n-1)\n  const out = new Array(values.length).fill(NaN);\n  let sum = 0;\n  for (let i = 0; i < values.length; i++) {\n    sum += values[i];\n    if (i >= n) sum -= values[i - n];\n    if (i >= n - 1) out[i] = sum / n;\n  }\n  return out;\n}\n\nfunction ema(values, n, startAt = 0) {        // TA-Lib: seed = SMA of the first n values from startAt\n  const out = new Array(values.length).fill(NaN);\n  if (values.length - startAt < n) return out;\n  const k = 2 / (n + 1);\n  let sum = 0;\n  for (let i = startAt; i < startAt + n; i++) sum += values[i];\n  let prev = sum / n;\n  out[startAt + n - 1] = prev;\n  for (let i = startAt + n; i < values.length; i++) {\n    prev = (values[i] - prev) * k + prev;\n    out[i] = prev;\n  }\n  return out;\n}\n\nfunction rsi(close, n = 14) {                  // Wilder smoothing, first average = simple mean\n  const out = new Array(close.length).fill(NaN);\n  if (close.length <= n) return out;\n  let gain = 0, loss = 0;\n  for (let i = 1; i <= n; i++) {\n    const d = close[i] - close[i - 1];\n    if (d > 0) gain += d; else loss -= d;\n  }\n  gain /= n; loss /= n;\n  // same operation order as TA-Lib (100 * (gain / (gain + loss))): identical rounding matters for StochRSI plateaus\n  const calc = () => (gain + loss === 0 ? 50 : 100 * (gain / (gain + loss)));\n  out[n] = calc();\n  for (let i = n + 1; i < close.length; i++) {\n    const d = close[i] - close[i - 1];\n    gain = (gain * (n - 1) + (d > 0 ? d : 0)) / n;\n    loss = (loss * (n - 1) + (d < 0 ? -d : 0)) / n;\n    out[i] = calc();\n  }\n  return out;\n}\n\nfunction macd(close, fast = 12, slow = 26, signal = 9) {\n  const f = ema(close, fast, slow - fast), s = ema(close, slow);\n  const line = close.map((_, i) => (Number.isNaN(f[i]) || Number.isNaN(s[i]) ? NaN : f[i] - s[i]));\n  const first = line.findIndex((x) => !Number.isNaN(x));\n  const sig = first < 0 ? line.map(() => NaN) : ema(line, signal, first);\n  const hist = line.map((x, i) => (Number.isNaN(x) || Number.isNaN(sig[i]) ? NaN : x - sig[i]));\n  return { line, signal: sig, hist };\n}\n\nfunction adx(high, low, close, n = 14) {       // Wilder: smoothed TR / +DM / -DM, DX, ADX\n  const out = new Array(close.length).fill(NaN);\n  if (close.length < 2 * n) return out;\n  let tr = 0, pdm = 0, mdm = 0;\n  const parts = (i) => {\n    const up = high[i] - high[i - 1], dn = low[i - 1] - low[i];\n    return [\n      Math.max(high[i] - low[i], Math.abs(high[i] - close[i - 1]), Math.abs(low[i] - close[i - 1])),\n      up > dn && up > 0 ? up : 0,\n      dn > up && dn > 0 ? dn : 0,\n    ];\n  };\n  // TA-Lib: the first n-1 values are plain sums; the n-th value already enters through the Wilder step\n  for (let i = 1; i <= n - 1; i++) { const [t, p, m] = parts(i); tr += t; pdm += p; mdm += m; }\n  {\n    const [t, p, m] = parts(n);\n    tr = tr - tr / n + t; pdm = pdm - pdm / n + p; mdm = mdm - mdm / n + m;\n  }\n  const dx = () => {\n    const pdi = tr === 0 ? 0 : (100 * pdm) / tr, mdi = tr === 0 ? 0 : (100 * mdm) / tr;\n    return pdi + mdi === 0 ? 0 : (100 * Math.abs(pdi - mdi)) / (pdi + mdi);\n  };\n  let dxSum = dx(), cnt = 1, adxVal = NaN;\n  for (let i = n + 1; i < close.length; i++) {\n    const [t, p, m] = parts(i);\n    tr = tr - tr / n + t; pdm = pdm - pdm / n + p; mdm = mdm - mdm / n + m;\n    const d = dx();\n    if (cnt < n) { dxSum += d; cnt++; if (cnt === n) { adxVal = dxSum / n; out[i] = adxVal; } }\n    else { adxVal = (adxVal * (n - 1) + d) / n; out[i] = adxVal; }\n  }\n  return out;\n}\n\nfunction stochRsi(close, n = 14, fastK = 3, fastD = 3) {   // TA-Lib STOCHRSI: STOCHF over the RSI series\n  const r = rsi(close, n);\n  const k = new Array(close.length).fill(NaN);\n  for (let i = 0; i < close.length; i++) {\n    if (i - fastK + 1 < 0) continue;\n    let hh = -Infinity, ll = Infinity, ok = true;\n    for (let j = i - fastK + 1; j <= i; j++) { if (Number.isNaN(r[j])) { ok = false; break; } hh = Math.max(hh, r[j]); ll = Math.min(ll, r[j]); }\n    if (!ok) continue;\n    // RSI on a plateau (price unchanged) is constant: a range below 1e-9 is float noise, not a real range\n    const diff = (hh - ll) / 100;                       // TA-Lib STOCHF arithmetic\n    k[i] = hh - ll > 1e-9 ? (r[i] - ll) / diff : 0;\n  }\n  const d = new Array(close.length).fill(NaN);\n  for (let i = 0; i < close.length; i++) {\n    if (i - fastD + 1 < 0) continue;\n    let s = 0, ok = true;\n    for (let j = i - fastD + 1; j <= i; j++) { if (Number.isNaN(k[j])) { ok = false; break; } s += k[j]; }\n    if (ok) d[i] = s / fastD;\n  }\n  return { k, d };\n}\n\nfunction willr(high, low, close, n = 14) {\n  const out = new Array(close.length).fill(NaN);\n  for (let i = n - 1; i < close.length; i++) {\n    let hh = -Infinity, ll = Infinity;\n    for (let j = i - n + 1; j <= i; j++) { hh = Math.max(hh, high[j]); ll = Math.min(ll, low[j]); }\n    out[i] = hh === ll ? 0 : (-100 * (hh - close[i])) / (hh - ll);\n  }\n  return out;\n}\n\nfunction mfi(high, low, close, volume, n = 14) {\n  const out = new Array(close.length).fill(NaN);\n  const tp = close.map((c, i) => (high[i] + low[i] + c) / 3);\n  const pos = new Array(close.length).fill(0), neg = new Array(close.length).fill(0);\n  for (let i = 1; i < close.length; i++) {\n    const flow = tp[i] * volume[i], dlt = tp[i] - tp[i - 1];\n    // TA-Lib treats |change| < 1e-8 as \"no change\" (its TA_IS_ZERO): float noise must not count as up/down\n    if (dlt >= 1e-8) pos[i] = flow; else if (dlt <= -1e-8) neg[i] = flow;\n  }\n  for (let i = n; i < close.length; i++) {\n    let p = 0, q = 0;\n    for (let j = i - n + 1; j <= i; j++) { p += pos[j]; q += neg[j]; }\n    out[i] = p + q === 0 ? 0 : (100 * p) / (p + q);\n  }\n  return out;\n}\n\n// Compute the 12 output fields from Binance klines (closed candles only).\nfunction compute2h(klines, nowMs) {\n  const rows = klines.filter((k) => Array.isArray(k) && k.length >= 7 && Number(k[6]) < nowMs);   // drop the forming candle\n  const high = rows.map((k) => Number(k[2])), low = rows.map((k) => Number(k[3]));\n  const close = rows.map((k) => Number(k[4])), volume = rows.map((k) => Number(k[5]));\n  const out = {};\n  const put = (field, series) => { const v = lastOf(series); if (series.length && Number.isFinite(v)) out[field] = v; };\n  if (rows.length === 0) return { fields: out, candles: 0 };\n\n  put('rsi_2h', rsi(close, 14));\n  const m = macd(close);\n  if (rows.length >= 34) put('macd_value_2h', m.line); put('macd_signal_2h', m.signal); put('macd_histogram_2h', m.hist);\n  put('adx_2h', adx(high, low, close, 14));\n  put('ema_200_2h', ema(close, 200)); put('ema_20_2h', ema(close, 20)); put('ema_50_2h', ema(close, 50));\n  const sr = stochRsi(close, 14, 3, 3);\n  if (rows.length >= 19) put('stochrsi_k_2h', sr.k); put('stochrsi_d_2h', sr.d);\n  put('willr_2h', willr(high, low, close, 14));\n  put('mfi_2h', mfi(high, low, close, volume, 14));\n  return { fields: out, candles: rows.length, lastCloseTime: Number(rows[rows.length - 1][6]) };\n}\n\n\nconst ctx=$('B1 Cycle Context').first().json;\nconst data=$('B1 TAAPI RESPONSE PROCESSOR').first().json.data;\nconst raw={ticker:$('B1 Binance Fetch Symbols OK').first().json.body,'2h':$('B1 Binance Klines 2h OK').first().json.body,'short':$('B1 Binance Klines short OK').first().json.body,'1h':$('B1 Binance Klines 1h OK').first().json.body,'15m':$('B1 Binance Klines 15m OK').first().json.body,'1m':$('B1 Binance Klines 1m OK').first().json.body};\nconst row=enrich(ctx,data,raw,compute2h);\nreturn [{json:row,pairedItem:{item:0}}];"
  }
};
  const input = config['B1 Run Inputs'];
  input.jsCode = input.jsCode.replace('__SYMBOL_IDS__', '{' + Object.entries(local).map(([k,v])=>k+':'+v).join(',') + '}');
  return config;
};

// Manual control path only. Existing trigger and downstream nodes are referenced by name.
// Each connection lists source, output index, target, input index.
module.exports.connections = [
 [
  "When clicking ‘Execute workflow’",
  0,
  "B1 Run Inputs",
  0
 ],
 [
  "B1 Run Inputs",
  0,
  "B1 Binance clock",
  0
 ],
 [
  "B1 Binance clock",
  0,
  "B1 Binance clock status",
  0
 ],
 [
  "B1 Binance clock status",
  0,
  "B1 Binance clock retry",
  0
 ],
 [
  "B1 Binance clock retry",
  0,
  "B1 Binance clock wait",
  0
 ],
 [
  "B1 Binance clock retry",
  1,
  "B1 Binance clock OK",
  0
 ],
 [
  "B1 Binance clock wait",
  0,
  "B1 Binance clock",
  0
 ],
 [
  "B1 Binance clock OK",
  0,
  "B1 Cycle Context",
  0
 ],
 [
  "B1 Cycle Context",
  0,
  "B1 Binance Fetch Symbols",
  0
 ],
 [
  "B1 Binance Fetch Symbols",
  0,
  "B1 Binance Fetch Symbols status",
  0
 ],
 [
  "B1 Binance Fetch Symbols status",
  0,
  "B1 Binance Fetch Symbols retry",
  0
 ],
 [
  "B1 Binance Fetch Symbols retry",
  0,
  "B1 Binance Fetch Symbols wait",
  0
 ],
 [
  "B1 Binance Fetch Symbols retry",
  1,
  "B1 Binance Fetch Symbols OK",
  0
 ],
 [
  "B1 Binance Fetch Symbols wait",
  0,
  "B1 Binance Fetch Symbols",
  0
 ],
 [
  "B1 Binance Fetch Symbols OK",
  0,
  "B1 Separation of Requests",
  0
 ],
 [
  "B1 Separation of Requests",
  0,
  "B1 HTTP POST TAAPI BULK",
  0
 ],
 [
  "B1 HTTP POST TAAPI BULK",
  0,
  "B1 HTTP POST TAAPI BULK status",
  0
 ],
 [
  "B1 HTTP POST TAAPI BULK status",
  0,
  "B1 HTTP POST TAAPI BULK retry",
  0
 ],
 [
  "B1 HTTP POST TAAPI BULK retry",
  0,
  "B1 HTTP POST TAAPI BULK wait",
  0
 ],
 [
  "B1 HTTP POST TAAPI BULK retry",
  1,
  "B1 HTTP POST TAAPI BULK OK",
  0
 ],
 [
  "B1 HTTP POST TAAPI BULK wait",
  0,
  "B1 HTTP POST TAAPI BULK",
  0
 ],
 [
  "B1 HTTP POST TAAPI BULK OK",
  0,
  "B1 TAAPI RESPONSE PROCESSOR",
  0
 ],
 [
  "B1 TAAPI RESPONSE PROCESSOR",
  0,
  "B1 Valid indicators",
  0
 ],
 [
  "B1 Valid indicators",
  0,
  "B1 Valid BTCUSDT",
  0
 ],
 [
  "B1 Valid indicators",
  1,
  "B1 Rejected input",
  0
 ],
 [
  "B1 Valid BTCUSDT",
  0,
  "B1 Binance Klines 2h",
  0
 ],
 [
  "B1 Binance Klines 2h",
  0,
  "B1 Binance Klines 2h status",
  0
 ],
 [
  "B1 Binance Klines 2h status",
  0,
  "B1 Binance Klines 2h retry",
  0
 ],
 [
  "B1 Binance Klines 2h retry",
  0,
  "B1 Binance Klines 2h wait",
  0
 ],
 [
  "B1 Binance Klines 2h retry",
  1,
  "B1 Binance Klines 2h OK",
  0
 ],
 [
  "B1 Binance Klines 2h wait",
  0,
  "B1 Binance Klines 2h",
  0
 ],
 [
  "B1 Binance Klines 2h OK",
  0,
  "B1 Binance Klines short",
  0
 ],
 [
  "B1 Binance Klines short",
  0,
  "B1 Binance Klines short status",
  0
 ],
 [
  "B1 Binance Klines short status",
  0,
  "B1 Binance Klines short retry",
  0
 ],
 [
  "B1 Binance Klines short retry",
  0,
  "B1 Binance Klines short wait",
  0
 ],
 [
  "B1 Binance Klines short retry",
  1,
  "B1 Binance Klines short OK",
  0
 ],
 [
  "B1 Binance Klines short wait",
  0,
  "B1 Binance Klines short",
  0
 ],
 [
  "B1 Binance Klines short OK",
  0,
  "B1 Binance Klines 1h",
  0
 ],
 [
  "B1 Binance Klines 1h",
  0,
  "B1 Binance Klines 1h status",
  0
 ],
 [
  "B1 Binance Klines 1h status",
  0,
  "B1 Binance Klines 1h retry",
  0
 ],
 [
  "B1 Binance Klines 1h retry",
  0,
  "B1 Binance Klines 1h wait",
  0
 ],
 [
  "B1 Binance Klines 1h retry",
  1,
  "B1 Binance Klines 1h OK",
  0
 ],
 [
  "B1 Binance Klines 1h wait",
  0,
  "B1 Binance Klines 1h",
  0
 ],
 [
  "B1 Binance Klines 1h OK",
  0,
  "B1 Binance Klines 15m",
  0
 ],
 [
  "B1 Binance Klines 15m",
  0,
  "B1 Binance Klines 15m status",
  0
 ],
 [
  "B1 Binance Klines 15m status",
  0,
  "B1 Binance Klines 15m retry",
  0
 ],
 [
  "B1 Binance Klines 15m retry",
  0,
  "B1 Binance Klines 15m wait",
  0
 ],
 [
  "B1 Binance Klines 15m retry",
  1,
  "B1 Binance Klines 15m OK",
  0
 ],
 [
  "B1 Binance Klines 15m wait",
  0,
  "B1 Binance Klines 15m",
  0
 ],
 [
  "B1 Binance Klines 15m OK",
  0,
  "B1 Binance Klines 1m",
  0
 ],
 [
  "B1 Binance Klines 1m",
  0,
  "B1 Binance Klines 1m status",
  0
 ],
 [
  "B1 Binance Klines 1m status",
  0,
  "B1 Binance Klines 1m retry",
  0
 ],
 [
  "B1 Binance Klines 1m retry",
  0,
  "B1 Binance Klines 1m wait",
  0
 ],
 [
  "B1 Binance Klines 1m retry",
  1,
  "B1 Binance Klines 1m OK",
  0
 ],
 [
  "B1 Binance Klines 1m wait",
  0,
  "B1 Binance Klines 1m",
  0
 ],
 [
  "B1 Binance Klines 1m OK",
  0,
  "B1 2H INDICATOR CALCULATOR",
  0
 ],
 [
  "B1 2H INDICATOR CALCULATOR",
  0,
  "ASSET TIER CALCULATOR",
  0
 ],
 [
  "ASSET TIER CALCULATOR",
  0,
  "ATR Volatility Analyzer2",
  0
 ],
 [
  "ATR Volatility Analyzer2",
  0,
  "ADX Market Condition Detector1",
  0
 ],
 [
  "ATR Volatility Analyzer2",
  0,
  "MOMENTUM SCORE CALCULATOR",
  0
 ],
 [
  "ATR Volatility Analyzer2",
  0,
  "Volatility Score Calculator1",
  0
 ],
 [
  "ATR Volatility Analyzer2",
  0,
  "TREND SCORE CALCULATOR",
  0
 ],
 [
  "ATR Volatility Analyzer2",
  0,
  "VOLUME SCORE CALCULATOR",
  0
 ],
 [
  "ADX Market Condition Detector1",
  0,
  "Adaptive Weights Calculator1",
  0
 ],
 [
  "Adaptive Weights Calculator1",
  0,
  "Merge",
  0
 ],
 [
  "Merge",
  0,
  "SCORE AGGREGATOR",
  0
 ],
 [
  "MOMENTUM SCORE CALCULATOR",
  0,
  "Merge",
  1
 ],
 [
  "Volatility Score Calculator1",
  0,
  "Merge",
  2
 ],
 [
  "TREND SCORE CALCULATOR",
  0,
  "Merge",
  3
 ],
 [
  "VOLUME SCORE CALCULATOR",
  0,
  "Price Action Score Calculator",
  0
 ],
 [
  "Price Action Score Calculator",
  0,
  "Merge",
  4
 ],
 [
  "SCORE AGGREGATOR",
  0,
  "VOLUME PENALTY APPLICATOR",
  0
 ],
 [
  "VOLUME PENALTY APPLICATOR",
  0,
  "TP-SL CALCULATOR",
  0
 ],
 [
  "TP-SL CALCULATOR",
  0,
  "RISK-REWARD FILTER",
  0
 ],
 [
  "RISK-REWARD FILTER",
  0,
  "RISK-REWARD SCORE OUTPUT",
  0
 ],
 [
  "RISK-REWARD SCORE OUTPUT",
  0,
  "Technical Level Identifier",
  0
 ],
 [
  "Technical Level Identifier",
  0,
  "Entry Zone Validator",
  0
 ],
 [
  "Entry Zone Validator",
  0,
  "HARD FILTERS ENFORCER",
  0
 ],
 [
  "HARD FILTERS ENFORCER",
  0,
  "SIGNAL RANKING & TOP 5 SELECTION",
  0
 ],
 [
  "SIGNAL RANKING & TOP 5 SELECTION",
  0,
  "SIGNAL LOGGER",
  0
 ]
];
// Names of the matching downstream source files.
module.exports.sources = {
  "ASSET TIER CALCULATOR": "row3/ASSET TIER CALCULATOR",
  "ATR Volatility Analyzer2": "row3/ATR Volatility Analyzer2",
  "ADX Market Condition Detector1": "row3/ADX Market Condition Detector1",
  "Adaptive Weights Calculator1": "row3/Adaptive Weights Calculator1",
  "Merge": "row3/Merge",
  "MOMENTUM SCORE CALCULATOR": "row3/MOMENTUM SCORE CALCULATOR",
  "Volatility Score Calculator1": "row3/Volatility Score Calculator1",
  "TREND SCORE CALCULATOR": "row3/TREND SCORE CALCULATOR",
  "VOLUME SCORE CALCULATOR": "row3/VOLUME SCORE CALCULATOR",
  "Price Action Score Calculator": "row3/Price Action Score Calculator",
  "SCORE AGGREGATOR": "row3/SCORE AGGREGATOR",
  "VOLUME PENALTY APPLICATOR": "row3/VOLUME PENALTY APPLICATOR",
  "TP-SL CALCULATOR": "row4/TP-SL CALCULATOR",
  "RISK-REWARD FILTER": "row4/RISK-REWARD FILTER",
  "RISK-REWARD SCORE OUTPUT": "row4/RISK-REWARD SCORE OUTPUT",
  "Technical Level Identifier": "row4/TECHNICAL LEVEL IDENTIFIER",
  "Entry Zone Validator": "row4/ENTRY ZONE VALIDATOR",
  "HARD FILTERS ENFORCER": "row4/HARD FILTERS ENFORCER",
  "SIGNAL RANKING & TOP 5 SELECTION": "row4/SIGNAL RANKING & TOP 5 SELECTION",
  "SIGNAL LOGGER": "row4/SIGNAL LOGGER"
};
module.exports.types = {
  "B1 Run Inputs": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance clock": [
    "n8n-nodes-base.httpRequest",
    4.4,
    "continueRegularOutput"
  ],
  "B1 Binance clock status": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance clock retry": [
    "n8n-nodes-base.if",
    2.3,
    "stopWorkflow"
  ],
  "B1 Binance clock wait": [
    "n8n-nodes-base.wait",
    1.1,
    "stopWorkflow"
  ],
  "B1 Binance clock OK": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Cycle Context": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Fetch Symbols": [
    "n8n-nodes-base.httpRequest",
    4.4,
    "continueRegularOutput"
  ],
  "B1 Binance Fetch Symbols status": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Fetch Symbols retry": [
    "n8n-nodes-base.if",
    2.3,
    "stopWorkflow"
  ],
  "B1 Binance Fetch Symbols wait": [
    "n8n-nodes-base.wait",
    1.1,
    "stopWorkflow"
  ],
  "B1 Binance Fetch Symbols OK": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Separation of Requests": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 HTTP POST TAAPI BULK": [
    "n8n-nodes-base.httpRequest",
    4.4,
    "continueRegularOutput"
  ],
  "B1 HTTP POST TAAPI BULK status": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 HTTP POST TAAPI BULK retry": [
    "n8n-nodes-base.if",
    2.3,
    "stopWorkflow"
  ],
  "B1 HTTP POST TAAPI BULK wait": [
    "n8n-nodes-base.wait",
    1.1,
    "stopWorkflow"
  ],
  "B1 HTTP POST TAAPI BULK OK": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 TAAPI RESPONSE PROCESSOR": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Valid indicators": [
    "n8n-nodes-base.if",
    2.3,
    "stopWorkflow"
  ],
  "B1 Valid BTCUSDT": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Rejected input": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Klines 2h": [
    "n8n-nodes-base.httpRequest",
    4.4,
    "continueRegularOutput"
  ],
  "B1 Binance Klines 2h status": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Klines 2h retry": [
    "n8n-nodes-base.if",
    2.3,
    "stopWorkflow"
  ],
  "B1 Binance Klines 2h wait": [
    "n8n-nodes-base.wait",
    1.1,
    "stopWorkflow"
  ],
  "B1 Binance Klines 2h OK": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Klines short": [
    "n8n-nodes-base.httpRequest",
    4.4,
    "continueRegularOutput"
  ],
  "B1 Binance Klines short status": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Klines short retry": [
    "n8n-nodes-base.if",
    2.3,
    "stopWorkflow"
  ],
  "B1 Binance Klines short wait": [
    "n8n-nodes-base.wait",
    1.1,
    "stopWorkflow"
  ],
  "B1 Binance Klines short OK": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Klines 1h": [
    "n8n-nodes-base.httpRequest",
    4.4,
    "continueRegularOutput"
  ],
  "B1 Binance Klines 1h status": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Klines 1h retry": [
    "n8n-nodes-base.if",
    2.3,
    "stopWorkflow"
  ],
  "B1 Binance Klines 1h wait": [
    "n8n-nodes-base.wait",
    1.1,
    "stopWorkflow"
  ],
  "B1 Binance Klines 1h OK": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Klines 15m": [
    "n8n-nodes-base.httpRequest",
    4.4,
    "continueRegularOutput"
  ],
  "B1 Binance Klines 15m status": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Klines 15m retry": [
    "n8n-nodes-base.if",
    2.3,
    "stopWorkflow"
  ],
  "B1 Binance Klines 15m wait": [
    "n8n-nodes-base.wait",
    1.1,
    "stopWorkflow"
  ],
  "B1 Binance Klines 15m OK": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Klines 1m": [
    "n8n-nodes-base.httpRequest",
    4.4,
    "continueRegularOutput"
  ],
  "B1 Binance Klines 1m status": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 Binance Klines 1m retry": [
    "n8n-nodes-base.if",
    2.3,
    "stopWorkflow"
  ],
  "B1 Binance Klines 1m wait": [
    "n8n-nodes-base.wait",
    1.1,
    "stopWorkflow"
  ],
  "B1 Binance Klines 1m OK": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ],
  "B1 2H INDICATOR CALCULATOR": [
    "n8n-nodes-base.code",
    2,
    "stopWorkflow"
  ]
};
