begin;
set local search_path=crypto_b7,pg_catalog;
create or replace view paper_positions_v with (security_invoker=true) as
 select p.run_id,p.signal_id,p.scan_cycle_id,p.symbol,p.version,p.config_version,p.status,p.data_status,p.reason,
 p.source->>'timeframe' as timeframe,p.source->>'signal_direction' as direction,p.source->>'tier' as tier,
 p.source->>'market_condition' as regime,(p.source->>'total_score')::numeric score,
 case when q.s>=85 and q.s<=100 then '[85,100]' when q.s>=75 and q.s<85 then '[75,85)' when q.s>=65 and q.s<75 then '[65,75)' when q.s>=0 and q.s<65 then '[0,65)' else 'UNKNOWN' end as band,
 case when q.adx is null then 'UNKNOWN' when q.adx<15 then 'RANGE' else 'OTHER' end as structure,
 case when btc.n<>361 or btc.start_price<=0 or btc.end_price is null then 'UNKNOWN'
 when btc.end_price>1.10*btc.start_price then 'BULL' when btc.end_price<0.90*btc.start_price then 'BEAR' else 'INTERMEDIATE' end as cycle,
 case when a.n<>720 or q.atr is null then 'UNKNOWN' when q.atr<a.bounds[1] then 'LOW' when q.atr>a.bounds[2] then 'HIGH' else 'NORMAL' end volatility,
 p.available_at,p.entry_expires_at,p.model_entry_ms,p.entry_lo,p.entry_hi,p.closed_ms,p.e,p.sl,p.tp1,
 (p.source->>'tp2')::numeric tp2,(p.source->>'tp3')::numeric tp3,
 array[p.source->>'tp1_allocation',p.source->>'tp2_allocation',p.source->>'tp3_allocation'] allocations,
 p.x,p.qty,p.remaining,p.gross,coalesce(p.entry_fee,0)+p.exit_fees fees,p.funding_usd,p.other_costs,p.pnl,p.net_r,p.book_review,
 (p.status='CLOSED' and p.data_status='OK' and p.pnl is not null and p.closed_ms is not null) as clear,
 (p.status in ('OPEN','CLOSED','EXPIRED') and p.data_status='OK' and p.entry_expires_at<=to_timestamp(greatest(cfg.cursor_ms, (select max(j.until_ms) from crypto_b5.paper_monitor_runs j where j.run_id=cfg.run_id and not j.probe and j.status in ('EMPTY','OK') and j.errors=0 and j.finished_at is not null))/1000.0)
 and (p.model_entry_ms is not null or p.status='EXPIRED')) as eligible,
 p.source->>'estimated_net_rr' as estimated_net_rr
 from crypto_b5.paper_positions p join crypto_b5.paper_config cfg using(run_id)
 cross join lateral (select (p.source->>'total_score')::numeric s,(p.source#>>'{score_snapshot,adx_2h}')::numeric adx,
 100*(p.source#>>'{score_snapshot,atr_1h}')::numeric/nullif(p.e,0) atr) q
 cross join lateral (select count(*) n,
 max((z.ohlcv->>4)::numeric) filter(where z.open_time=p.boundary_ms-2592000000-7200000) start_price,
 max((z.ohlcv->>4)::numeric) filter(where z.open_time=p.boundary_ms-7200000) end_price
 from crypto_b4.raw_candles_data z where z.symbol='BTCUSDT' and z."interval"='2h'
 and z.open_time between p.boundary_ms-2592000000-7200000 and p.boundary_ms-7200000 and z.open_time%7200000=0) btc
 cross join lateral (select count(atr_pct) n,percentile_cont(array[0.2,0.8]) within group(order by atr_pct) bounds
 from observations o where o.symbol=p.symbol and o.t>=p.boundary_ms-7776000000 and o.t<p.boundary_ms) a
 where p.available_at is not null;


create or replace function report(rid text,ver text,sym text,dir text,day1 date,day2 date,tz text,dim text,page int,detail_id text)
returns jsonb language plpgsql stable set search_path=crypto_b7,pg_catalog as $$
declare lo bigint;hi bigint;ans jsonb;
begin
 if rid is null or not exists(select from crypto_b5.paper_config where run_id=rid) then raise exception 'INVALID_RUN';end if;
 if tz not in ('UTC','Europe/Sofia') or tz is null or day1>day2 or page<0 or page>100000 or page is null
 or dim not in ('symbol','version','direction','tier','timeframe','band','regime','cycle','structure','volatility') or dim is null then raise exception 'BAD_FILTER';end if;
 lo:=coalesce(crypto_b5.ms(day1::timestamp at time zone tz),0);
 hi:=coalesce(crypto_b5.ms((day2+1)::timestamp at time zone tz),9223372036854775807);
 with filtered as materialized (
 select p.*,coalesce(to_jsonb(p)->>dim,'UNKNOWN') bucket,crypto_b5.ms(p.available_at)>=lo and crypto_b5.ms(p.available_at)<hi issued,
 (p.clear and p.closed_ms>=lo and p.closed_ms<hi) settled
 from paper_positions_v p where p.run_id=rid and (ver is null or p.version=ver)
 and (sym is null or p.symbol=sym) and (dir is null or p.direction=dir)
 ), stats as (
 select case when grouping(bucket)=1 then null else bucket end label,
 count(*) filter(where issued) signals,count(*) filter(where issued and eligible) qualified,
 count(*) filter(where issued and eligible is not true) excluded,
 count(*) filter(where issued and eligible and model_entry_ms is not null) activated,
 100.0*count(*) filter(where issued and eligible and model_entry_ms is not null)/nullif(count(*) filter(where issued and eligible),0) activation,
 count(*) filter(where issued and status in ('REJECTED','SKIPPED')) refusals,
 count(*) filter(where issued and data_status='DATA_GAP') gaps,
 count(*) filter(where settled) trades,
 count(*) filter(where settled and pnl>0.01) wins,count(*) filter(where settled and pnl< -0.01) losses,
 count(*) filter(where settled and abs(pnl)<=0.01) neutral,
 100.0*count(*) filter(where settled and pnl>0.01)/nullif(count(*) filter(where settled),0) win_rate,
 coalesce(sum(pnl) filter(where settled and pnl>0),0)/nullif(-sum(pnl) filter(where settled and pnl<0),0) pf,
 avg(pnl) filter(where settled) expectancy,avg(net_r) filter(where settled) expectancy_r,
 sum(net_r) filter(where settled) total_r,sum(pnl) filter(where settled) net,
 sum(gross) filter(where settled) gross,sum(fees) filter(where settled) fees,sum(funding_usd) filter(where settled) funding
 from filtered group by grouping sets((),(bucket))
 ), cash as (
 select (to_timestamp(e.at_ms/1000.0) at time zone tz)::date as day,sum(e.net) net,sum(e.fees) fees,sum(e.gross) gross,sum(e.funding) funding
 from cash_events e join filtered f using(signal_id) where e.at_ms>=lo and e.at_ms<hi
 and (e.event_key in ('OPENED','TP1','TP2','TP3','STOP','TIMEOUT') or e.event_key like 'FUNDING:%') group by 1
 ), closes as (
 select (to_timestamp(closed_ms/1000.0) at time zone tz)::date as day,sum(pnl) closed_net,count(*) trades from filtered where settled group by 1
 ), daily as (select day,net,fees,gross,funding,closed_net,trades from cash full join closes using(day)),
 durations as (
 select 'ENTRY' kind,(model_entry_ms-crypto_b5.ms(available_at))/1000.0 seconds,
 case when model_entry_ms<entry_hi then 'TRADE' else '1m' end resolution from filtered where issued and model_entry_ms is not null
 union all select e.event_key,greatest(0,e.at_ms-f.model_entry_ms)/1000.0,
 case when f.model_entry_ms=f.entry_hi or e.at_ms%60000 in (0,59999) then '1m' else 'TRADE' end
 from filtered f join cash_events e using(signal_id) where f.issued and f.model_entry_ms is not null and e.event_key in ('TP1','TP2','TP3','STOP')
 ), times as (
 select kind,resolution,count(*) n,avg(seconds) mean,percentile_cont(.5) within group(order by seconds) median from durations group by kind,resolution
 ), curve as (
 select e.as_of,e.balance,e.equity,100*(1-e.equity/greatest(c.initial_capital,max(e.equity) over(order by e.as_of))) dd
 from crypto_b5.paper_equity e join crypto_b5.paper_config c using(run_id) where e.run_id=rid
 ), visible as (select * from filtered where issued or settled)
 select jsonb_build_object(
 'run',rid,'stats',(select to_jsonb(s) from stats s where label is null),
 'groups',coalesce((select jsonb_agg(s order by label) from stats s where label is not null and (signals>0 or trades>0)),'[]'),
 'states',(select jsonb_object_agg(k,n) from (select k,count(f.status) n from unnest(array['QUEUED','PENDING','OPEN','CLOSED','EXPIRED','SKIPPED','REJECTED','AMBIGUOUS']) k left join filtered f on f.status=k and f.issued group by k) z),
 'daily',coalesce((select jsonb_agg(d order by day) from daily d),'[]'),
 'times',coalesce((select jsonb_agg(u order by kind,resolution) from times u),'[]'),
 'portfolio',(select to_jsonb(z) from crypto_b5.paper_portfolio_summary z where z.run_id=rid),
 'curve',coalesce((select jsonb_agg(c order by as_of) from curve c where as_of>=lo and as_of<hi),'[]'),
 'health',(select to_jsonb(z) from paper_health_v z where z.run_id=rid),
 'jobs',coalesce((select jsonb_agg(j) from (select * from schedule_log order by due desc limit 32) j where rid='b4'),'[]'),
 'runs',(select jsonb_agg(run_id order by run_id) from crypto_b5.paper_config),
 'versions',coalesce((select jsonb_agg(distinct version) from crypto_b5.paper_positions where run_id=rid and version is not null),'[]'),
 'symbols',coalesce((select jsonb_agg(distinct symbol) from crypto_b5.paper_positions where run_id=rid),'[]'),
 'count',(select count(*) from visible),
 'positions',coalesce((select jsonb_agg(z order by available_at desc,signal_id) from (select * from visible order by available_at desc,signal_id limit 50 offset page*50) z),'[]'),
 'detail',(select to_jsonb(z)||jsonb_build_object('events',coalesce((select jsonb_agg(ev.* order by ev.at_ms,case ev.event_key when 'CLOSED' then 2 when 'OPENED' then 0 else 1 end,ev.event_key) from cash_events ev where ev.signal_id=detail_id),'[]')) from visible z where z.signal_id=detail_id)
 ) into ans;
 return ans;
end $$;
commit;
