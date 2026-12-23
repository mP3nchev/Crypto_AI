-- Read-only. Prints the fingerprint of the crypto_* schemas and the public RPC of the running system.
\pset tuples_only on
\pset format unaligned
\pset fieldsep ' '
select n.nspname||'.'||p.proname||' '||md5(p.prosrc) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname like 'crypto\_%' or n.nspname='public' and p.proname in ('crypto_b2_control','crypto_b4_receipts','crypto_b7_report','crypto_skip_report')
order by n.nspname collate "C",p.proname collate "C";
select k||' '||h||' '||count from (select 'col' k, md5(string_agg(format('%s.%s.%s %s %s %s',n.nspname,c.relname,a.attname,format_type(a.atttypid,a.atttypmod),a.attnotnull,coalesce(pg_get_expr(d.adbin,d.adrelid),'')),E'\n' order by n.nspname collate "C",c.relname collate "C",a.attname collate "C")) h,count(*) from pg_attribute a join pg_class c on c.oid=a.attrelid join pg_namespace n on n.oid=c.relnamespace left join pg_attrdef d on d.adrelid=c.oid and d.adnum=a.attnum where n.nspname like 'crypto%' and relkind='r' and a.attnum>0 and not attisdropped
union all select 'con', md5(string_agg(format('%s.%s %s',n.nspname,c.relname,pg_get_constraintdef(o.oid)),E'\n' order by n.nspname collate "C",c.relname collate "C",pg_get_constraintdef(o.oid) collate "C")),count(*) from pg_constraint o join pg_class c on c.oid=o.conrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname like 'crypto%' and contype<>'n'
union all select 'idx', md5(string_agg(indexdef,E'\n' order by indexdef collate "C")),count(*) from pg_indexes where schemaname like 'crypto%'
union all select 'view', md5(string_agg(schemaname||viewname||definition,E'\n' order by schemaname collate "C",viewname collate "C")),count(*) from pg_views where schemaname like 'crypto%'
union all select 'trg', md5(string_agg(pg_get_triggerdef(t.oid),E'\n' order by pg_get_triggerdef(t.oid) collate "C")),count(*) from pg_trigger t join pg_class c on c.oid=t.tgrelid join pg_namespace n on n.oid=c.relnamespace where not tgisinternal and n.nspname like 'crypto%'
) x order by k collate "C";
