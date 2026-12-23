-- Prints one line per fact about the data. Variables: schemas (regular expression of schema names) and reports (yes or no;
-- the scheduled backup role may read tables but may not call functions).
-- Order independent and free of secrets: counts, key ranges and hashes only.
\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned
set timezone='UTC'; set datestyle='ISO'; set intervalstyle='postgres'; set extra_float_digits=1; set bytea_output='hex';
select set_config('manifest.schemas',:'schemas',false) \g /dev/null
-- Tables: row count, hash of all rows, first and last primary key.
select format('select %L||'' rows=''||count(*)||'' hash=''||coalesce(sum(hashtextextended(t::text,0)::numeric),0)||%s from %I.%I t;',
  'table '||n.nspname||'.'||c.relname,
  case when k.cols is null then '''''' else format(''' keys=''||md5(coalesce(min((%1$s)::text collate "C"),'''')||''|''||coalesce(max((%1$s)::text collate "C"),''''))',k.cols) end,
  n.nspname,c.relname)
from pg_class c join pg_namespace n on n.oid=c.relnamespace
left join lateral (select 'row('||string_agg(format('t.%I',a.attname),',' order by o.i)||')' cols
  from pg_index i cross join lateral unnest(i.indkey::int[]) with ordinality o(num,i) join pg_attribute a on a.attrelid=i.indrelid and a.attnum=o.num
  where i.indrelid=c.oid and i.indisprimary) k on true
where c.relkind='r' and n.nspname ~ current_setting('manifest.schemas') and n.nspname !~ '^(pg_|information_schema)'
order by n.nspname collate "C",c.relname collate "C" \gexec
-- Sequences.
select format('select %L||'' last=''||last_value||'' called=''||is_called from %I.%I;','sequence '||n.nspname||'.'||c.relname,n.nspname,c.relname)
from pg_class c join pg_namespace n on n.oid=c.relnamespace where c.relkind='S' and n.nspname ~ current_setting('manifest.schemas')
order by n.nspname collate "C",c.relname collate "C" \gexec
-- Financial totals and reports, when the paper trading schemas exist.
select format($q$select 'money %1$s '||run_id||' balance='||balance||' initial='||initial_capital||' paused='||coalesce(paused,'-') from %1$s.paper_config order by run_id collate "C";
select 'positions %1$s '||run_id||' '||status||' n='||count(*)||' pnl='||coalesce(sum(pnl),0)||' gross='||coalesce(sum(gross),0)||' funding='||coalesce(sum(funding_usd),0)||' net_r='||coalesce(sum(net_r),0) from %1$s.paper_positions group by run_id,status order by run_id collate "C",status collate "C";$q$,s)
from unnest(array['crypto_b5','crypto_skip']) s where to_regclass(s||'.paper_config') is not null \gexec
-- health and jobs depend on the clock and are left out.
select format($q$select 'report '||run_id||' %1$s '||md5((crypto_b7.report(run_id,null,null,null,null,null,%2$L,%1$L,0,null)-'health'-'jobs')::text) from crypto_b5.paper_config order by run_id collate "C";$q$,d,z)
from unnest(array['symbol','version','direction','regime']) d, unnest(array['UTC','Europe/Sofia']) z where :'reports'='yes' and to_regproc('crypto_b7.report') is not null order by d,z \gexec
