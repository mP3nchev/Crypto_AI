// Manual simulation. Supply your project URL and bind credentials privately in n8n.
// B2 Mode defaults to PREVIEW. No database or message delivery in this mode.
module.exports = {
  "nodes": {
    "B2 Mode": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return [{json:{batch:'PREVIEW',T:0}}];"
      }
    },
    "B2 Enabled": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ ($json.batch!=='B1') ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 Clock": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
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
      }
    },
    "B2 Context": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const now=$input.first().json.body?.serverTime,T=$('B2 Mode').first().json.T||Math.floor(now/7200000)*7200000;\nif(!Number.isSafeInteger(T)||T<=0||T%7200000||T>now)throw Error('BAD_CLOCK');\nreturn [{json:{T,scan_cycle_id:'b2:USDM:2h:'+T,op:'start'}}]"
      }
    },
    "B2 Register live": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ ($('B2 Mode').first().json.batch==='B2') ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 Register": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "__SUPABASE_PROJECT_URL__/rest/v1/rpc/crypto_b2_control",
        "options": {
          "response": {
            "response": {
              "fullResponse": true,
              "neverError": true,
              "responseFormat": "json"
            }
          },
          "timeout": 60000
        },
        "method": "POST",
        "authentication": "genericCredentialType",
        "genericAuthType": "httpCustomAuth",
        "sendBody": true,
        "specifyBody": "json",
        "jsonBody": "={{ JSON.stringify({p:$json}) }}"
      }
    },
    "B2 Register preview": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const x=$input.first().json;const body=(()=>{return {...x,selection:null,candidates:{}}})();return [{json:{statusCode:200,body}}]"
      }
    },
    "B2 Register result": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all();"
      }
    },
    "B2 Check registration": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const rsp=$input.first().json;if(rsp.statusCode!==200||!rsp.body||rsp.body.status==='CONFLICT')throw Error('REGISTRY '+rsp.statusCode+' '+(rsp.body?.message||rsp.body?.status||''));const out=rsp.body;\nreturn [{json:{...out,statusCode:200,body:out}}]"
      }
    },
    "B2 New selection": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ (!$json.selection) ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 Exchange Info": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "https://fapi.binance.com/fapi/v1/exchangeInfo",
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
      }
    },
    "B2 24h Tickers": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "https://fapi.binance.com/fapi/v1/ticker/24hr",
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
      }
    },
    "B2 Select 5": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "function select(info,tickers,received_at){\n if(!info?.symbols?.length||!Array.isArray(tickers)||!tickers.length)return [];\n const meta=new Map(info.symbols.filter(s=>s.contractType==='PERPETUAL'&&s.status==='TRADING'&&s.quoteAsset==='USDT'&&!['USDCUSDT','USDEUSDT'].includes(s.symbol)).map(s=>[s.symbol,s]));\n const pool=new Map();\n for(const t of tickers){\n const m=meta.get(t.symbol),q=+t.quoteVolume;\n if(!m||!Number.isFinite(q)||q<=0||!Number.isSafeInteger(t.closeTime)||!t.symbol.match(/^[A-Z0-9]{1,16}USDT$/))continue;\n if(pool.has(t.symbol)){pool.set(t.symbol,null);continue}\n pool.set(t.symbol,{symbol:t.symbol,quote_volume:q,closeTime:t.closeTime,onboard:m.onboardDate,received_at,is_active:true});\n }\n return [...pool.values()].filter(Boolean).sort((a,b)=>b.quote_volume-a.quote_volume||(a.symbol<b.symbol?-1:1)).slice(0,5).map((s,i)=>({...s,rank_position:i+1}))\n}\nconst {T,scan_cycle_id}=$('B2 Context').first().json;\nconst received_at=Date.now();\nlet selection=select($('B2 Exchange Info').first().json.body,$input.first().json.body,received_at);\nreturn [{json:{op:'select',T,scan_cycle_id,selection}}]"
      }
    },
    "B2 Store selection live": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ ($('B2 Mode').first().json.batch==='B2') ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 Store selection": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "__SUPABASE_PROJECT_URL__/rest/v1/rpc/crypto_b2_control",
        "options": {
          "response": {
            "response": {
              "fullResponse": true,
              "neverError": true,
              "responseFormat": "json"
            }
          },
          "timeout": 60000
        },
        "method": "POST",
        "authentication": "genericCredentialType",
        "genericAuthType": "httpCustomAuth",
        "sendBody": true,
        "specifyBody": "json",
        "jsonBody": "={{ JSON.stringify({p:$json}) }}"
      }
    },
    "B2 Store selection preview": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const x=$input.first().json;const body=(()=>{return {...x,selection:x.selection.map((a,i)=>({...a,symbol_id:i+1}))}})();return [{json:{statusCode:200,body}}]"
      }
    },
    "B2 Store selection result": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all();"
      }
    },
    "B2 Active contracts": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const rsp=$input.first().json;if(rsp.statusCode!==200||!rsp.body||rsp.body.status==='CONFLICT')throw Error('REGISTRY '+rsp.statusCode+' '+(rsp.body?.message||rsp.body?.status||''));const out=rsp.body;\n\nconst {T,scan_cycle_id,selection}=out;\nconst pending=selection.filter(x=>x.is_active&&(!out.candidates||out.candidates[x.symbol]?.status==='PENDING'));\nreturn pending.length?pending.map(x=>({json:{...x,T,scan_cycle_id,market:'USDM',run_id:'b2',data_status:'VALID',cycle_timestamp:new Date(T).toISOString()}})):[{json:{T,scan_cycle_id,empty:true}}]"
      }
    },
    "B2 Has work": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ (Boolean($json.symbol)) ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 Loop": {
      "type": "n8n-nodes-base.splitInBatches",
      "typeVersion": 3,
      "parameters": {
        "batchSize": 2,
        "options": {}
      }
    },
    "B2 Requests": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all().flatMap(({json:{T,symbol,scan_cycle_id}})=>[['2h',20],['2h',1000],['1h',12],['15m',1],['1m',1]].map(([interval,limit])=>({json:{T,symbol,scan_cycle_id,interval,limit}})));"
      }
    },
    "B2 Append": {
      "type": "n8n-nodes-base.merge",
      "typeVersion": 3.1,
      "parameters": {
        "mode": "append",
        "numberInputs": 4
      }
    },
    "B2 Filter 2h": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all().filter(x=>x.json.interval==='2h').map(x=>({json:x.json}));"
      }
    },
    "B2 Get 2h": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "={{ 'https://fapi.binance.com/fapi/v1/klines?symbol='+$json.symbol+'&interval='+$json.interval+'&limit='+$json.limit+'&endTime='+($json.T-1) }}",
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
      }
    },
    "B2 Tag 2h": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all().map((x,i)=>({json:{...$('B2 Filter 2h').itemMatching(i).json,statusCode:x.json.statusCode||0,body:x.json.body||null}}));"
      }
    },
    "B2 Filter 1h": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all().filter(x=>x.json.interval==='1h').map(x=>({json:x.json}));"
      }
    },
    "B2 Get 1h": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "={{ 'https://fapi.binance.com/fapi/v1/klines?symbol='+$json.symbol+'&interval='+$json.interval+'&limit='+$json.limit+'&endTime='+($json.T-1) }}",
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
      }
    },
    "B2 Tag 1h": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all().map((x,i)=>({json:{...$('B2 Filter 1h').itemMatching(i).json,statusCode:x.json.statusCode||0,body:x.json.body||null}}));"
      }
    },
    "B2 Filter 15m": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all().filter(x=>x.json.interval==='15m').map(x=>({json:x.json}));"
      }
    },
    "B2 Get 15m": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "={{ 'https://fapi.binance.com/fapi/v1/klines?symbol='+$json.symbol+'&interval='+$json.interval+'&limit='+$json.limit+'&endTime='+($json.T-1) }}",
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
      }
    },
    "B2 Tag 15m": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all().map((x,i)=>({json:{...$('B2 Filter 15m').itemMatching(i).json,statusCode:x.json.statusCode||0,body:x.json.body||null}}));"
      }
    },
    "B2 Filter 1m": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all().filter(x=>x.json.interval==='1m').map(x=>({json:x.json}));"
      }
    },
    "B2 Get 1m": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "={{ 'https://fapi.binance.com/fapi/v1/klines?symbol='+$json.symbol+'&interval='+$json.interval+'&limit='+$json.limit+'&endTime='+($json.T-1) }}",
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
      }
    },
    "B2 Tag 1m": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all().map((x,i)=>({json:{...$('B2 Filter 1m').itemMatching(i).json,statusCode:x.json.statusCode||0,body:x.json.body||null}}));"
      }
    },
    "B2 Validate candles": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const SPEC = {\n  '1h': {\n    rsi:      [['rsi_1h', 'value']],\n    macd:     [['macd_value_1h', 'valueMACD'], ['macd_signal_1h', 'valueMACDSignal'], ['macd_histogram_1h', 'valueMACDHist']],\n    vwap:     [['vwap_1h', 'value']],\n    obv:      [['obv_1h', 'value']],\n    atr:      [['atr_1h', 'value']],\n    bbw:      [['bbw_1h', 'value']],\n    ema20:    [['ema_20_1h', 'value']],\n    ema50:    [['ema_50_1h', 'value']],\n    stochrsi: [['stochrsi_k_1h', 'valueFastK'], ['stochrsi_d_1h', 'valueFastD']],\n  },\n  '15m': {\n    willr:    [['willr_15m', 'value']],\n    rsi:      [['rsi_15m', 'value']],\n  },\n};\nconst widths={'2h':7200000,'1h':3600000,'15m':900000,'1m':60000};\nfunction check(ok,msg){ if(!ok) throw Error(msg); }\nfunction cycle(run_id,T,serverTime,started_at){\n check(/^[A-Za-z0-9_-]{1,24}$/.test(run_id)&&Number.isSafeInteger(T)&&T>0&&T%widths['2h']===0&&Number.isSafeInteger(serverTime)&&T<=serverTime,'BAD_BOUNDARY');\n return {run_id,T,started_at,cycle_timestamp:new Date(T).toISOString(),scan_cycle_id:run_id+':USDM:2h:'+T};\n}\nfunction build(ctx,limit=2){\n const {symbol}=ctx;\n check(/^[A-Z0-9]+USDT$/.test(symbol)&&ctx.symbol_id&&ctx.scan_cycle_id&&!ctx.exclude_from_taapi&&ctx.data_status==='VALID','INVALID_INPUT');\n const common={rsi:{period:14},willr:{period:14},macd:{fastPeriod:12,slowPeriod:26,signalPeriod:9},\n  vwap:{anchorPeriod:'session'},atr:{period:14},bbw:{period:20},ema20:{period:20},ema50:{period:50},\n  stochrsi:{rsiPeriod:14,stochasticPeriod:14,kPeriod:5,dPeriod:3}};\n const constructs=Object.keys(SPEC).map(timeframe=>({id:symbol+'_'+timeframe,exchange:'binancefutures',symbol,timeframe,\n  indicators:Object.keys(SPEC[timeframe]).map(id=>({id,indicator:id.startsWith('ema')?'ema':id,...common[id],backtrack:1+Math.floor(((ctx.now||ctx.T)-ctx.T)/widths[timeframe])}))}));\n return limit===1?constructs.map(c=>({constructs:[c]})):[{constructs}];\n}\nfunction decode(ctx,envelopes){\n const expected=build(ctx)[0].constructs, fields={}, warnings=[];\n for(const {statusCode,body} of envelopes){\n  check(statusCode===200&&body&&typeof body==='object'&&!body.error,'HTTP_'+statusCode);\n  for(const id of Object.keys(body))check(expected.some(c=>c.id===id),'UNKNOWN_ID');\n }\n for(const {id,timeframe} of expected){\n  try{\n   const group=envelopes.flatMap(e=>e.body[id]?[e.body[id]]:[]);\n   check(group.length>0,'MISSING_'+id);\n   const out={};\n   for(const g of group)for(const [key,pairs] of Object.entries(SPEC[timeframe])){\n    const d=g[key],arr=v=>Array.isArray(v)?v:[v];\n    check(d&&!d._error&&!d.error&&(!d.errors||Array.isArray(d.errors)&&!d.errors.length),'MISSING_'+key);\n    const ts=arr(d.timestamp).map(t=>{check(Number.isSafeInteger(t)&&t>0,'TIMESTAMP');return t<1e11?t*1000:t});\n    const i=ts.indexOf(ctx.T-widths[timeframe]);\n    check(i>=0&&new Set(ts).size===ts.length,'STALE_'+key);\n    for(const [field,k] of pairs){\n     const vs=arr(d[k]),v=vs[i];\n     check(vs.length===ts.length&&Number.isFinite(v),'VALUE_'+field);\n     check(!(field in out)||v===out[field],'CONFLICT_'+field);\n     out[field]=v;\n    }\n   }\n   Object.assign(fields,out);\n  }catch(e){if(timeframe!=='15m')throw e;warnings.push(e.message)}\n }\n return {fields,warnings};\n}\nfunction series(body,T,tf,count,onboard){\n const w=widths[tf],unique=new Map();\n check(w&&Array.isArray(body)&&Number.isSafeInteger(T)&&T%w===0,'BAD_SERIES');\n for(const k of body){\n  check(Array.isArray(k)&&k.length>=8&&Number.isSafeInteger(k[0])&&k[0]%w===0,'GRID');\n  if(k[0]>=T)continue;\n  check(k[6]===k[0]+w-1&&k.slice(1,8).every(v=> (typeof v==='number'||typeof v==='string'&&v.trim())&&Number.isFinite(+v)),'BAD_NUMBER');\n  const [t,o,h,l,c,v,,q]=k.map(Number);\n  check(l>0&&l<=Math.min(o,c)&&h>=Math.max(o,c)&&v>=0&&q>=0,'BAD_OHLCV');\n  if(unique.has(t))check(JSON.stringify(unique.get(t))===JSON.stringify(k),'CONFLICT_CANDLE');\n  unique.set(t,k);\n }\n const rows=[...unique.values()].sort((a,b)=>a[0]-b[0]).slice(-count);\n if(tf==='2h'&&count===1000)check(rows.length>=200,'INSUFFICIENT_HISTORY');\n check(rows.length===count||(tf==='2h'&&count===1000&&Number.isSafeInteger(onboard)&&rows[0][0]===Math.floor(onboard/w)*w),'SHORT_PAGE');\n rows.forEach((k,i)=>check(k[0]===T-(rows.length-i)*w,'GAP'));\n return rows;\n}\nfunction enrich(ctx,data,raw,compute){\n const {T,symbol}=ctx;\n const rows=series(raw['2h'],T,'2h',1000,raw.onboard);\n const short=series(raw.short,T,'2h',20);\n check(short.every((k,i)=>k.slice(0,8).every((v,j)=>+v===+rows[rows.length-20+i][j])),'CANDLE_MISMATCH');\n const h=series(raw['1h'],T,'1h',12),m=series(raw['1m'],T,'1m',1)[0],k=rows.at(-1);\n const q=raw['15m']?.length?series(raw['15m'],T,'15m',1)[0]:k;\n check([h.at(-1),q,m].every(a=>+a[4]===+k[4]),'CLOSE_MISMATCH');\n check(raw.ticker.symbol===symbol&&Number.isFinite(+raw.ticker.quoteVolume)&&+raw.ticker.quoteVolume>0,'TICKER');\n const {fields}=compute(rows,T);\n check(Object.keys(fields).length===12&&Object.values(fields).every(Number.isFinite),'INVALID_2H');\n const median=a=>{const s=a.map(x=>+x[5]).sort((a,b)=>a-b);return (s[s.length/2-1]+s[s.length/2])/2};\n check(median(h)>0,'MEDIAN');\n return {...ctx,...data.fields,...fields,warnings:data.warnings,history:{start:rows[0][0],end:k[6],count:rows.length},\n  rank_position:ctx.rank_position,cs_volume:+raw.ticker.quoteVolume,open_price:+k[1],high_price:+k[2],low_price:+k[3],close_price:+k[4],\n  latest_1m_price:+m[4],volume:+k[5],candle_volume:+h.at(-1)[5],median_volume_1h:median(h),median_volume_2h:median(short),\n  sma_20:short.reduce((s,x)=>s+Number(x[4]),0)/20};\n}\nfunction retry(status,attempt,header,now,deadline){\n if(attempt>=2||!(status===0||status===429||status>=500&&status<600))return null;\n const after=Number.isFinite(+header)?+header*1000:Date.parse(header)-now;\n const ms=Math.max(2000*2**attempt,after||0);\n return now+ms<=deadline?ms:null;\n}\nconst lastOf = (a) => a[a.length - 1];\n\nfunction sma(values, n) {                      // returns array aligned to input (NaN before n-1)\n  const out = new Array(values.length).fill(NaN);\n  let sum = 0;\n  for (let i = 0; i < values.length; i++) {\n    sum += values[i];\n    if (i >= n) sum -= values[i - n];\n    if (i >= n - 1) out[i] = sum / n;\n  }\n  return out;\n}\n\nfunction ema(values, n, startAt = 0) {        // TA-Lib: seed = SMA of the first n values from startAt\n  const out = new Array(values.length).fill(NaN);\n  if (values.length - startAt < n) return out;\n  const k = 2 / (n + 1);\n  let sum = 0;\n  for (let i = startAt; i < startAt + n; i++) sum += values[i];\n  let prev = sum / n;\n  out[startAt + n - 1] = prev;\n  for (let i = startAt + n; i < values.length; i++) {\n    prev = (values[i] - prev) * k + prev;\n    out[i] = prev;\n  }\n  return out;\n}\n\nfunction rsi(close, n = 14) {                  // Wilder smoothing, first average = simple mean\n  const out = new Array(close.length).fill(NaN);\n  if (close.length <= n) return out;\n  let gain = 0, loss = 0;\n  for (let i = 1; i <= n; i++) {\n    const d = close[i] - close[i - 1];\n    if (d > 0) gain += d; else loss -= d;\n  }\n  gain /= n; loss /= n;\n  // same operation order as TA-Lib (100 * (gain / (gain + loss))): identical rounding matters for StochRSI plateaus\n  const calc = () => (gain + loss === 0 ? 50 : 100 * (gain / (gain + loss)));\n  out[n] = calc();\n  for (let i = n + 1; i < close.length; i++) {\n    const d = close[i] - close[i - 1];\n    gain = (gain * (n - 1) + (d > 0 ? d : 0)) / n;\n    loss = (loss * (n - 1) + (d < 0 ? -d : 0)) / n;\n    out[i] = calc();\n  }\n  return out;\n}\n\nfunction macd(close, fast = 12, slow = 26, signal = 9) {\n  const f = ema(close, fast, slow - fast), s = ema(close, slow);\n  const line = close.map((_, i) => (Number.isNaN(f[i]) || Number.isNaN(s[i]) ? NaN : f[i] - s[i]));\n  const first = line.findIndex((x) => !Number.isNaN(x));\n  const sig = first < 0 ? line.map(() => NaN) : ema(line, signal, first);\n  const hist = line.map((x, i) => (Number.isNaN(x) || Number.isNaN(sig[i]) ? NaN : x - sig[i]));\n  return { line, signal: sig, hist };\n}\n\nfunction adx(high, low, close, n = 14) {       // Wilder: smoothed TR / +DM / -DM, DX, ADX\n  const out = new Array(close.length).fill(NaN);\n  if (close.length < 2 * n) return out;\n  let tr = 0, pdm = 0, mdm = 0;\n  const parts = (i) => {\n    const up = high[i] - high[i - 1], dn = low[i - 1] - low[i];\n    return [\n      Math.max(high[i] - low[i], Math.abs(high[i] - close[i - 1]), Math.abs(low[i] - close[i - 1])),\n      up > dn && up > 0 ? up : 0,\n      dn > up && dn > 0 ? dn : 0,\n    ];\n  };\n  // TA-Lib: the first n-1 values are plain sums; the n-th value already enters through the Wilder step\n  for (let i = 1; i <= n - 1; i++) { const [t, p, m] = parts(i); tr += t; pdm += p; mdm += m; }\n  {\n    const [t, p, m] = parts(n);\n    tr = tr - tr / n + t; pdm = pdm - pdm / n + p; mdm = mdm - mdm / n + m;\n  }\n  const dx = () => {\n    const pdi = tr === 0 ? 0 : (100 * pdm) / tr, mdi = tr === 0 ? 0 : (100 * mdm) / tr;\n    return pdi + mdi === 0 ? 0 : (100 * Math.abs(pdi - mdi)) / (pdi + mdi);\n  };\n  let dxSum = dx(), cnt = 1, adxVal = NaN;\n  for (let i = n + 1; i < close.length; i++) {\n    const [t, p, m] = parts(i);\n    tr = tr - tr / n + t; pdm = pdm - pdm / n + p; mdm = mdm - mdm / n + m;\n    const d = dx();\n    if (cnt < n) { dxSum += d; cnt++; if (cnt === n) { adxVal = dxSum / n; out[i] = adxVal; } }\n    else { adxVal = (adxVal * (n - 1) + d) / n; out[i] = adxVal; }\n  }\n  return out;\n}\n\nfunction stochRsi(close, n = 14, fastK = 3, fastD = 3) {   // TA-Lib STOCHRSI: STOCHF over the RSI series\n  const r = rsi(close, n);\n  const k = new Array(close.length).fill(NaN);\n  for (let i = 0; i < close.length; i++) {\n    if (i - fastK + 1 < 0) continue;\n    let hh = -Infinity, ll = Infinity, ok = true;\n    for (let j = i - fastK + 1; j <= i; j++) { if (Number.isNaN(r[j])) { ok = false; break; } hh = Math.max(hh, r[j]); ll = Math.min(ll, r[j]); }\n    if (!ok) continue;\n    // RSI on a plateau (price unchanged) is constant: a range below 1e-9 is float noise, not a real range\n    const diff = (hh - ll) / 100;                       // TA-Lib STOCHF arithmetic\n    k[i] = hh - ll > 1e-9 ? (r[i] - ll) / diff : 0;\n  }\n  const d = new Array(close.length).fill(NaN);\n  for (let i = 0; i < close.length; i++) {\n    if (i - fastD + 1 < 0) continue;\n    let s = 0, ok = true;\n    for (let j = i - fastD + 1; j <= i; j++) { if (Number.isNaN(k[j])) { ok = false; break; } s += k[j]; }\n    if (ok) d[i] = s / fastD;\n  }\n  return { k, d };\n}\n\nfunction willr(high, low, close, n = 14) {\n  const out = new Array(close.length).fill(NaN);\n  for (let i = n - 1; i < close.length; i++) {\n    let hh = -Infinity, ll = Infinity;\n    for (let j = i - n + 1; j <= i; j++) { hh = Math.max(hh, high[j]); ll = Math.min(ll, low[j]); }\n    out[i] = hh === ll ? 0 : (-100 * (hh - close[i])) / (hh - ll);\n  }\n  return out;\n}\n\nfunction mfi(high, low, close, volume, n = 14) {\n  const out = new Array(close.length).fill(NaN);\n  const tp = close.map((c, i) => (high[i] + low[i] + c) / 3);\n  const pos = new Array(close.length).fill(0), neg = new Array(close.length).fill(0);\n  for (let i = 1; i < close.length; i++) {\n    const flow = tp[i] * volume[i], dlt = tp[i] - tp[i - 1];\n    // TA-Lib treats |change| < 1e-8 as \"no change\" (its TA_IS_ZERO): float noise must not count as up/down\n    if (dlt >= 1e-8) pos[i] = flow; else if (dlt <= -1e-8) neg[i] = flow;\n  }\n  for (let i = n; i < close.length; i++) {\n    let p = 0, q = 0;\n    for (let j = i - n + 1; j <= i; j++) { p += pos[j]; q += neg[j]; }\n    out[i] = p + q === 0 ? 0 : (100 * p) / (p + q);\n  }\n  return out;\n}\n\n// Compute the 12 output fields from Binance klines (closed candles only).\nfunction compute2h(klines, nowMs) {\n  const rows = klines.filter((k) => Array.isArray(k) && k.length >= 7 && Number(k[6]) < nowMs);   // drop the forming candle\n  const high = rows.map((k) => Number(k[2])), low = rows.map((k) => Number(k[3]));\n  const close = rows.map((k) => Number(k[4])), volume = rows.map((k) => Number(k[5]));\n  const out = {};\n  const put = (field, series) => { const v = lastOf(series); if (series.length && Number.isFinite(v)) out[field] = v; };\n  if (rows.length === 0) return { fields: out, candles: 0 };\n\n  put('rsi_2h', rsi(close, 14));\n  const m = macd(close);\n  if (rows.length >= 34) put('macd_value_2h', m.line); put('macd_signal_2h', m.signal); put('macd_histogram_2h', m.hist);\n  put('adx_2h', adx(high, low, close, 14));\n  put('ema_200_2h', ema(close, 200)); put('ema_20_2h', ema(close, 20)); put('ema_50_2h', ema(close, 50));\n  const sr = stochRsi(close, 14, 3, 3);\n  if (rows.length >= 19) put('stochrsi_k_2h', sr.k); put('stochrsi_d_2h', sr.d);\n  put('willr_2h', willr(high, low, close, 14));\n  put('mfi_2h', mfi(high, low, close, volume, 14));\n  return { fields: out, candles: rows.length, lastCloseTime: Number(rows[rows.length - 1][6]) };\n}\n\n\n\nfunction group(ctx,responses){\n const {T,scan_cycle_id,symbol}=ctx;\n const raw={onboard:ctx.onboard,ticker:{symbol,quoteVolume:ctx.quote_volume}};\n const warnings=[];\n for(const [name,tf,count] of [['2h','2h',1000],['short','2h',20],['1h','1h',12],['15m','15m',1],['1m','1m',1]]){\n const slots=responses.filter(x=>x.symbol===symbol&&x.scan_cycle_id===scan_cycle_id&&x.T===T&&x.interval===tf&&x.limit===count);\n if(tf==='15m'&&(!slots.length||slots[0].statusCode!==200||!slots[0].body?.length)){warnings.push('MISSING_15m');continue}\n check(slots.length>0&&slots.every(s=>s.statusCode===200&&JSON.stringify(s.body)===JSON.stringify(slots[0].body)),'MISSING_OR_CONFLICT_'+name);\n raw[name]=series(slots[0].body,T,tf,count,ctx.onboard);\n }\n const row=enrich(ctx,{fields:{},warnings},raw,compute2h);\n return {row,series:raw['2h'].map(k=>k.slice(0,8)),short:Object.fromEntries(['short','1h','1m','15m'].filter(k=>raw[k]).map(k=>[k==='short'?'2h':k,raw[k].map(a=>a.slice(0,8))]))};\n}\nconst batch=$('B2 Loop').all(1,$runIndex).map(x=>x.json),responses=$input.all().map(x=>x.json);\nconst rejects=[],ok=[],requests=[];\nfor(const ctx of batch){\n try{\n const input=group(ctx,responses);\n const constructs=build({...ctx,now:Date.now()})[0].constructs;\n ok.push({...input,constructs});requests.push({symbol:ctx.symbol,constructs,attempt:0});\n }catch(e){rejects.push({symbol:ctx.symbol,status:'INVALID_DATA',stage:'candles',reason:e.message,checks:null,exclude_from_taapi:true})}\n}\nreturn [{json:{ok,rejects,constructs:requests.length?requests:null,count:batch.length}}]"
      }
    },
    "B2 Candidate valid": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ (!!$json.constructs) ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 TAAPI": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "https://v2.taapi.io/bulk",
        "options": {
          "response": {
            "response": {
              "fullResponse": true,
              "neverError": true,
              "responseFormat": "json"
            }
          },
          "timeout": 60000
        },
        "method": "POST",
        "authentication": "genericCredentialType",
        "genericAuthType": "httpHeaderAuth",
        "sendBody": true,
        "specifyBody": "json",
        "jsonBody": "={{ JSON.stringify({constructs:$json.constructs}) }}"
      }
    },
    "B2 TAAPI status": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const src=$input.all(),completed=[],constructs=[];let delay=0;\nfor(let [i,x] of src.entries()){\n const r=x.json,req=$('B2 Expand TAAPI').itemMatching(i).json;\n completed.push(...req.completed);\n const status=Number(r.statusCode||0),after=r.headers?.['retry-after'];\n const pause=Math.max(2,Number(after)||Math.ceil((Date.parse(after)-Date.now())/1000)||0);\n if((status===429||status===0||status>=500)&&req.attempt===0&&pause<=60){delay=Math.max(delay,pause);constructs.push({symbol:req.symbol,constructs:req.constructs,attempt:1})}\n else completed.push({symbol:req.symbol,statusCode:status,body:r.body||null,attempt:req.attempt});\n}\nreturn [{json:{completed,constructs,delay}}];"
      }
    },
    "B2 Retry": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ ($json.delay>0) ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 Backoff": {
      "type": "n8n-nodes-base.wait",
      "typeVersion": 1.1,
      "parameters": {
        "amount": "={{ $json.delay }}",
        "unit": "seconds"
      }
    },
    "B2 Expand TAAPI": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const {constructs,completed=[]}=$input.first().json;return constructs.map((x,i)=>({json:{...x,completed:i===0?completed:[]}}));"
      }
    },
    "B2 Batch summary": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const SPEC = {\n  '1h': {\n    rsi:      [['rsi_1h', 'value']],\n    macd:     [['macd_value_1h', 'valueMACD'], ['macd_signal_1h', 'valueMACDSignal'], ['macd_histogram_1h', 'valueMACDHist']],\n    vwap:     [['vwap_1h', 'value']],\n    obv:      [['obv_1h', 'value']],\n    atr:      [['atr_1h', 'value']],\n    bbw:      [['bbw_1h', 'value']],\n    ema20:    [['ema_20_1h', 'value']],\n    ema50:    [['ema_50_1h', 'value']],\n    stochrsi: [['stochrsi_k_1h', 'valueFastK'], ['stochrsi_d_1h', 'valueFastD']],\n  },\n  '15m': {\n    willr:    [['willr_15m', 'value']],\n    rsi:      [['rsi_15m', 'value']],\n  },\n};\nconst widths={'2h':7200000,'1h':3600000,'15m':900000,'1m':60000};\nfunction check(ok,msg){ if(!ok) throw Error(msg); }\nfunction cycle(run_id,T,serverTime,started_at){\n check(/^[A-Za-z0-9_-]{1,24}$/.test(run_id)&&Number.isSafeInteger(T)&&T>0&&T%widths['2h']===0&&Number.isSafeInteger(serverTime)&&T<=serverTime,'BAD_BOUNDARY');\n return {run_id,T,started_at,cycle_timestamp:new Date(T).toISOString(),scan_cycle_id:run_id+':USDM:2h:'+T};\n}\nfunction build(ctx,limit=2){\n const {symbol}=ctx;\n check(/^[A-Z0-9]+USDT$/.test(symbol)&&ctx.symbol_id&&ctx.scan_cycle_id&&!ctx.exclude_from_taapi&&ctx.data_status==='VALID','INVALID_INPUT');\n const common={rsi:{period:14},willr:{period:14},macd:{fastPeriod:12,slowPeriod:26,signalPeriod:9},\n  vwap:{anchorPeriod:'session'},atr:{period:14},bbw:{period:20},ema20:{period:20},ema50:{period:50},\n  stochrsi:{rsiPeriod:14,stochasticPeriod:14,kPeriod:5,dPeriod:3}};\n const constructs=Object.keys(SPEC).map(timeframe=>({id:symbol+'_'+timeframe,exchange:'binancefutures',symbol,timeframe,\n  indicators:Object.keys(SPEC[timeframe]).map(id=>({id,indicator:id.startsWith('ema')?'ema':id,...common[id],backtrack:1+Math.floor(((ctx.now||ctx.T)-ctx.T)/widths[timeframe])}))}));\n return limit===1?constructs.map(c=>({constructs:[c]})):[{constructs}];\n}\nfunction decode(ctx,envelopes){\n const expected=build(ctx)[0].constructs, fields={}, warnings=[];\n for(const {statusCode,body} of envelopes){\n  check(statusCode===200&&body&&typeof body==='object'&&!body.error,'HTTP_'+statusCode);\n  for(const id of Object.keys(body))check(expected.some(c=>c.id===id),'UNKNOWN_ID');\n }\n for(const {id,timeframe} of expected){\n  try{\n   const group=envelopes.flatMap(e=>e.body[id]?[e.body[id]]:[]);\n   check(group.length>0,'MISSING_'+id);\n   const out={};\n   for(const g of group)for(const [key,pairs] of Object.entries(SPEC[timeframe])){\n    const d=g[key],arr=v=>Array.isArray(v)?v:[v];\n    check(d&&!d._error&&!d.error&&(!d.errors||Array.isArray(d.errors)&&!d.errors.length),'MISSING_'+key);\n    const ts=arr(d.timestamp).map(t=>{check(Number.isSafeInteger(t)&&t>0,'TIMESTAMP');return t<1e11?t*1000:t});\n    const i=ts.indexOf(ctx.T-widths[timeframe]);\n    check(i>=0&&new Set(ts).size===ts.length,'STALE_'+key);\n    for(const [field,k] of pairs){\n     const vs=arr(d[k]),v=vs[i];\n     check(vs.length===ts.length&&Number.isFinite(v),'VALUE_'+field);\n     check(!(field in out)||v===out[field],'CONFLICT_'+field);\n     out[field]=v;\n    }\n   }\n   Object.assign(fields,out);\n  }catch(e){if(timeframe!=='15m')throw e;warnings.push(e.message)}\n }\n return {fields,warnings};\n}\n\nconst {ok,rejects,count}=$('B2 Validate candles').all(0,$runIndex)[0].json;\nconst completed=$input.first().json.completed||[],items=[...rejects];\nconst {T,scan_cycle_id}=$('B2 Context').first().json;\nfor(const input of ok){\n const {symbol}=input.row;\n try{\n const e=completed.filter(a=>a.symbol===symbol);check(e.length===1,'ENVELOPE');\n const data=decode(input.row,e);\n Object.assign(input.row,data.fields);\n input.row.warnings.push(...data.warnings);\n const mandatory=Object.values(SPEC['1h']).flat().map(x=>x[0]);\n check(mandatory.every(k=>Number.isFinite(input.row[k])),'INDICATORS');\n input.indicators=e[0].body;\n input.received_at=Date.now();\n check(input.row.closeTime<=input.received_at,'FUTURE_TICKER');\n items.push({symbol,input})\n }catch(e){items.push({symbol,status:'INVALID_DATA',stage:'TAAPI',reason:e.message,checks:null,exclude_from_taapi:true})}\n}\ncheck(items.length===count,'BATCH_COUNT');\nconst retries=completed.reduce((s,x)=>s+x.attempt,0);\nreturn [{json:{op:'batch',T,scan_cycle_id,items,requests:5*count+completed.length+retries,retries}}]"
      }
    },
    "B2 Store batch live": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ ($('B2 Mode').first().json.batch==='B2') ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 Store batch": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "__SUPABASE_PROJECT_URL__/rest/v1/rpc/crypto_b2_control",
        "options": {
          "response": {
            "response": {
              "fullResponse": true,
              "neverError": true,
              "responseFormat": "json"
            }
          },
          "timeout": 60000
        },
        "method": "POST",
        "authentication": "genericCredentialType",
        "genericAuthType": "httpCustomAuth",
        "sendBody": true,
        "specifyBody": "json",
        "jsonBody": "={{ JSON.stringify({p:$json}) }}"
      }
    },
    "B2 Store batch preview": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const x=$input.first().json;const body=(()=>{return {processed:x.items.length,requests:x.requests,retries:x.retries,items:x.items}})();return [{json:{statusCode:200,body}}]"
      }
    },
    "B2 Store batch result": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all();"
      }
    },
    "B2 Batch ack": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const rsp=$input.first().json;if(rsp.statusCode!==200||!rsp.body||rsp.body.status==='CONFLICT')throw Error('REGISTRY '+rsp.statusCode+' '+(rsp.body?.message||rsp.body?.status||''));const out=rsp.body;\nreturn [{json:out}];"
      }
    },
    "B2 Done": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const src=$input.all().map(x=>x.json).filter(x=>x.processed);\nconst {T,scan_cycle_id}=$('B2 Context').first().json;\nreturn [{json:{previewItems:src.flatMap(x=>x.items||[]),op:'done',T,scan_cycle_id,metrics:{batches:src.length,done:1,requests:($('B2 Exchange Info').isExecuted?3:1)+src.reduce((a,b)=>a+b.requests,0),retries:src.reduce((a,b)=>a+b.retries,0)}}}]"
      }
    },
    "B2 Fetch cycle live": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ ($('B2 Mode').first().json.batch==='B2') ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 Fetch cycle": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "__SUPABASE_PROJECT_URL__/rest/v1/rpc/crypto_b2_control",
        "options": {
          "response": {
            "response": {
              "fullResponse": true,
              "neverError": true,
              "responseFormat": "json"
            }
          },
          "timeout": 60000
        },
        "method": "POST",
        "authentication": "genericCredentialType",
        "genericAuthType": "httpCustomAuth",
        "sendBody": true,
        "specifyBody": "json",
        "jsonBody": "={{ JSON.stringify({p:$json}) }}"
      }
    },
    "B2 Fetch cycle preview": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const x=$input.first().json;const body=(()=>{const items=x.previewItems;\nreturn {T:x.T,scan_cycle_id:x.scan_cycle_id,rows:items.filter(i=>i.input).map(i=>({...i.input.row,tier:1,input_hash:'PREVIEW_ONLY'})),invalid:items.filter(i=>!i.input)}})();return [{json:{statusCode:200,body}}]"
      }
    },
    "B2 Read cycle": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all();"
      }
    },
    "B2 Restore": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const rsp=$input.first().json;if(rsp.statusCode!==200||!rsp.body||rsp.body.status==='CONFLICT')throw Error('REGISTRY '+rsp.statusCode+' '+(rsp.body?.message||rsp.body?.status||''));const out=rsp.body;\nconst {rows,T,scan_cycle_id}=out;\nif(rows.some(x=>x.scan_cycle_id!==scan_cycle_id||!Number.isInteger(x.rank_position)||x.rank_position<1||x.rank_position>5||!x.input_hash||x.tier!==1||x.median_volume_1h<=0))throw Error('RESTORE_INVALID');\nconst ready=rows.filter(x=>x.candle_volume/x.median_volume_1h>=0.3);return ready.length?ready.map(json=>({json})):[{json:{empty:true,scan_cycle_id,T}}];"
      }
    },
    "B2 Can score": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ (!!$json.symbol) ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 Decisions": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const {T,scan_cycle_id,metrics}=$('B2 Done').first().json;\nconst rows=$('B2 Read cycle').first().json.body.rows;\nconst out=name=>$(name).isExecuted?$(name).all().map(a=>a.json):[];\nconst hard=out('HARD FILTERS ENFORCER'),rank=out('SIGNAL RANKING & TOP 5 SELECTION'),rr=out('RISK-REWARD FILTER');\nconst decisions=rows.map(({symbol,candle_volume,median_volume_1h})=>{\n const find=name=>out(name).find(x=>x.symbol===symbol);\n const pre=find('TP-SL CALCULATOR'),entry=find('Entry Zone Validator'),pass=hard.find(x=>x.symbol===symbol),pick=rank.find(x=>x.symbol===symbol);\n const rej=(hard[0]?.b2_rejected||hard[0]?.rejection_summary||[]).find(x=>x.symbol===symbol);\n let status='REJECTED',stage='volume',reason='VOLUME_RATIO_BELOW_0.3';\n if(candle_volume/median_volume_1h>=0.3){\n if(!pre){stage='score';status='INVALID_DATA';reason='INCOMPLETE_SCORE'}\n else if(!entry){stage='rr';reason=rr[0]?.b2_rr_rejected?.find(x=>x[0]===symbol)?.[1]||'RR_FILTER'}\n else if(!pass){stage='hard_filters';reason=rej?.reasons||'HARD_FILTERS'}\n else {stage='ranking';status=pick?'SELECTED':'NOT_SELECTED';reason=pick?null:'RANK_LIMIT'}\n }\n const x=entry||pre||{};\n return {symbol,status,stage,reason,checks:pass?.filter_checks||rej?.checks||null,...Object.fromEntries(['total_score','signal_direction','entry_price','take_profit_1','take_profit_2','take_profit_3','stop_loss','momentum_score','trend_score','volume_score','price_action_score','volatility_score'].map(k=>[k,x[k]??null]))}\n});\nreturn [{json:{T,scan_cycle_id,op:'finish',metrics,decisions}}];"
      }
    },
    "B2 Finalize only": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ ($('B2 Context').isExecuted) ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 Finish live": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ ($('B2 Mode').first().json.batch==='B2') ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    },
    "B2 Finish": {
      "type": "n8n-nodes-base.httpRequest",
      "typeVersion": 4.2,
      "parameters": {
        "url": "__SUPABASE_PROJECT_URL__/rest/v1/rpc/crypto_b2_control",
        "options": {
          "response": {
            "response": {
              "fullResponse": true,
              "neverError": true,
              "responseFormat": "json"
            }
          },
          "timeout": 60000
        },
        "method": "POST",
        "authentication": "genericCredentialType",
        "genericAuthType": "httpCustomAuth",
        "sendBody": true,
        "specifyBody": "json",
        "jsonBody": "={{ JSON.stringify({p:$json}) }}"
      }
    },
    "B2 Finish preview": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const x=$input.first().json;const body=(()=>{const invalid=$('B2 Read cycle').first().json.body.invalid;\nconst candidates=[...invalid,...x.decisions];\nif(candidates.length!==$('B2 Store selection preview').first().json.body.selection.length||new Set(candidates.map(a=>a.symbol)).size!==candidates.length)throw Error('INCOMPLETE');\nreturn {...x,preview:true,status:!candidates.length?'ERROR':invalid.length||candidates.length<5?'PARTIAL':'COMPLETE',candidates}})();return [{json:{statusCode:200,body}}]"
      }
    },
    "B2 Finish result": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "return $input.all();"
      }
    },
    "B2 Report": {
      "type": "n8n-nodes-base.code",
      "typeVersion": 2,
      "parameters": {
        "jsCode": "const rsp=$input.first().json;if(rsp.statusCode!==200||!rsp.body||rsp.body.status==='CONFLICT')throw Error('REGISTRY '+rsp.statusCode+' '+(rsp.body?.message||rsp.body?.status||''));const out=rsp.body;\nreturn [{json:out}];"
      }
    },
    "B2 Score present": {
      "type": "n8n-nodes-base.if",
      "typeVersion": 2.3,
      "parameters": {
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
              "leftValue": "={{ (!$json.b2_empty) ? \"Y\" : \"N\" }}",
              "rightValue": "Y",
              "operator": {
                "type": "string",
                "operation": "equals"
              }
            }
          ],
          "combinator": "and"
        },
        "options": {}
      }
    }
  },
  "settings": [
    {
      "type": "setNodeSettings",
      "nodeName": "B2 Clock",
      "settings": {
        "onError": "continueRegularOutput"
      }
    },
    {
      "type": "setNodeSettings",
      "nodeName": "B2 Exchange Info",
      "settings": {
        "onError": "continueRegularOutput"
      }
    },
    {
      "type": "setNodeSettings",
      "nodeName": "B2 24h Tickers",
      "settings": {
        "onError": "continueRegularOutput"
      }
    },
    {
      "type": "setNodeSettings",
      "nodeName": "B2 Get 2h",
      "settings": {
        "onError": "continueRegularOutput"
      }
    },
    {
      "type": "setNodeSettings",
      "nodeName": "B2 Get 1h",
      "settings": {
        "onError": "continueRegularOutput"
      }
    },
    {
      "type": "setNodeSettings",
      "nodeName": "B2 Get 15m",
      "settings": {
        "onError": "continueRegularOutput"
      }
    },
    {
      "type": "setNodeSettings",
      "nodeName": "B2 Get 1m",
      "settings": {
        "onError": "continueRegularOutput"
      }
    },
    {
      "type": "setNodeSettings",
      "nodeName": "B2 TAAPI",
      "settings": {
        "onError": "continueRegularOutput"
      }
    }
  ],
  "connections": [
    [
      "When clicking ‘Execute workflow’",
      0,
      "B2 Mode",
      0
    ],
    [
      "B2 Mode",
      0,
      "B2 Enabled",
      0
    ],
    [
      "B2 Enabled",
      1,
      "B1 Run Inputs",
      0
    ],
    [
      "B2 Register live",
      0,
      "B2 Register",
      0
    ],
    [
      "B2 Register live",
      1,
      "B2 Register preview",
      0
    ],
    [
      "B2 Register",
      0,
      "B2 Register result",
      0
    ],
    [
      "B2 Register preview",
      0,
      "B2 Register result",
      0
    ],
    [
      "B2 Enabled",
      0,
      "B2 Clock",
      0
    ],
    [
      "B2 Clock",
      0,
      "B2 Context",
      0
    ],
    [
      "B2 Context",
      0,
      "B2 Register live",
      0
    ],
    [
      "B2 Register result",
      0,
      "B2 Check registration",
      0
    ],
    [
      "B2 Check registration",
      0,
      "B2 New selection",
      0
    ],
    [
      "B2 Store selection live",
      0,
      "B2 Store selection",
      0
    ],
    [
      "B2 Store selection live",
      1,
      "B2 Store selection preview",
      0
    ],
    [
      "B2 Store selection",
      0,
      "B2 Store selection result",
      0
    ],
    [
      "B2 Store selection preview",
      0,
      "B2 Store selection result",
      0
    ],
    [
      "B2 New selection",
      0,
      "B2 Exchange Info",
      0
    ],
    [
      "B2 Exchange Info",
      0,
      "B2 24h Tickers",
      0
    ],
    [
      "B2 24h Tickers",
      0,
      "B2 Select 5",
      0
    ],
    [
      "B2 Select 5",
      0,
      "B2 Store selection live",
      0
    ],
    [
      "B2 Store selection result",
      0,
      "B2 Active contracts",
      0
    ],
    [
      "B2 New selection",
      1,
      "B2 Active contracts",
      0
    ],
    [
      "B2 Active contracts",
      0,
      "B2 Has work",
      0
    ],
    [
      "B2 Has work",
      0,
      "B2 Loop",
      0
    ],
    [
      "B2 Loop",
      1,
      "B2 Requests",
      0
    ],
    [
      "B2 Requests",
      0,
      "B2 Filter 2h",
      0
    ],
    [
      "B2 Filter 2h",
      0,
      "B2 Get 2h",
      0
    ],
    [
      "B2 Get 2h",
      0,
      "B2 Tag 2h",
      0
    ],
    [
      "B2 Tag 2h",
      0,
      "B2 Append",
      0
    ],
    [
      "B2 Requests",
      0,
      "B2 Filter 1h",
      0
    ],
    [
      "B2 Filter 1h",
      0,
      "B2 Get 1h",
      0
    ],
    [
      "B2 Get 1h",
      0,
      "B2 Tag 1h",
      0
    ],
    [
      "B2 Tag 1h",
      0,
      "B2 Append",
      1
    ],
    [
      "B2 Requests",
      0,
      "B2 Filter 15m",
      0
    ],
    [
      "B2 Filter 15m",
      0,
      "B2 Get 15m",
      0
    ],
    [
      "B2 Get 15m",
      0,
      "B2 Tag 15m",
      0
    ],
    [
      "B2 Tag 15m",
      0,
      "B2 Append",
      2
    ],
    [
      "B2 Requests",
      0,
      "B2 Filter 1m",
      0
    ],
    [
      "B2 Filter 1m",
      0,
      "B2 Get 1m",
      0
    ],
    [
      "B2 Get 1m",
      0,
      "B2 Tag 1m",
      0
    ],
    [
      "B2 Tag 1m",
      0,
      "B2 Append",
      3
    ],
    [
      "B2 Append",
      0,
      "B2 Validate candles",
      0
    ],
    [
      "B2 Validate candles",
      0,
      "B2 Candidate valid",
      0
    ],
    [
      "B2 Candidate valid",
      0,
      "B2 Expand TAAPI",
      0
    ],
    [
      "B2 Expand TAAPI",
      0,
      "B2 TAAPI",
      0
    ],
    [
      "B2 TAAPI",
      0,
      "B2 TAAPI status",
      0
    ],
    [
      "B2 TAAPI status",
      0,
      "B2 Retry",
      0
    ],
    [
      "B2 Retry",
      0,
      "B2 Backoff",
      0
    ],
    [
      "B2 Backoff",
      0,
      "B2 Expand TAAPI",
      0
    ],
    [
      "B2 Retry",
      1,
      "B2 Batch summary",
      0
    ],
    [
      "B2 Candidate valid",
      1,
      "B2 Batch summary",
      0
    ],
    [
      "B2 Store batch live",
      0,
      "B2 Store batch",
      0
    ],
    [
      "B2 Store batch live",
      1,
      "B2 Store batch preview",
      0
    ],
    [
      "B2 Store batch",
      0,
      "B2 Store batch result",
      0
    ],
    [
      "B2 Store batch preview",
      0,
      "B2 Store batch result",
      0
    ],
    [
      "B2 Batch summary",
      0,
      "B2 Store batch live",
      0
    ],
    [
      "B2 Store batch result",
      0,
      "B2 Batch ack",
      0
    ],
    [
      "B2 Batch ack",
      0,
      "B2 Loop",
      0
    ],
    [
      "B2 Loop",
      0,
      "B2 Done",
      0
    ],
    [
      "B2 Has work",
      1,
      "B2 Done",
      0
    ],
    [
      "B2 Fetch cycle live",
      0,
      "B2 Fetch cycle",
      0
    ],
    [
      "B2 Fetch cycle live",
      1,
      "B2 Fetch cycle preview",
      0
    ],
    [
      "B2 Fetch cycle",
      0,
      "B2 Read cycle",
      0
    ],
    [
      "B2 Fetch cycle preview",
      0,
      "B2 Read cycle",
      0
    ],
    [
      "B2 Done",
      0,
      "B2 Fetch cycle live",
      0
    ],
    [
      "B2 Read cycle",
      0,
      "B2 Restore",
      0
    ],
    [
      "B2 Restore",
      0,
      "B2 Can score",
      0
    ],
    [
      "B2 Can score",
      0,
      "ASSET TIER CALCULATOR",
      0
    ],
    [
      "B2 Can score",
      1,
      "B2 Decisions",
      0
    ],
    [
      "B2 Finish live",
      0,
      "B2 Finish",
      0
    ],
    [
      "B2 Finish live",
      1,
      "B2 Finish preview",
      0
    ],
    [
      "B2 Finish",
      0,
      "B2 Finish result",
      0
    ],
    [
      "B2 Finish preview",
      0,
      "B2 Finish result",
      0
    ],
    [
      "SIGNAL LOGGER",
      0,
      "B2 Finalize only",
      0
    ],
    [
      "B2 Finalize only",
      0,
      "B2 Decisions",
      0
    ],
    [
      "B2 Decisions",
      0,
      "B2 Finish live",
      0
    ],
    [
      "B2 Finish result",
      0,
      "B2 Report",
      0
    ],
    [
      "SCORE AGGREGATOR",
      0,
      "B2 Score present",
      0
    ],
    [
      "B2 Score present",
      0,
      "VOLUME PENALTY APPLICATOR",
      0
    ],
    [
      "B2 Score present",
      1,
      "B2 Decisions",
      0
    ]
  ],
  "disconnect": [
    [
      "When clicking ‘Execute workflow’",
      0,
      "B1 Run Inputs",
      0
    ],
    [
      "SCORE AGGREGATOR",
      0,
      "VOLUME PENALTY APPLICATOR",
      0
    ]
  ]
};
