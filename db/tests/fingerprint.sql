-- One line per object of the crypto_* schemas, sorted. Read-only. A dump and restore gives the same lines.
\set ON_ERROR_STOP on
set search_path=pg_catalog;
with n as (select oid,nspname from pg_namespace where nspname in ('crypto_b2','crypto_b4','crypto_b5','crypto_b7','crypto_skip')),
c as (select c.*,n.nspname||'.'||relname nm from pg_class c join n on n.oid=relnamespace)
select line from (
select 'schema '||nspname line from n
union all select format('function %s.%s(%s) returns %s %s volatile=%s definer=%s strict=%s parallel=%s set=%s body=%s',nspname,proname,pg_get_function_arguments(p.oid),pg_get_function_result(p.oid),lanname,provolatile,prosecdef,proisstrict,proparallel,coalesce(array_to_string(proconfig,';'),'-'),md5(prosrc)) from pg_proc p join n on n.oid=pronamespace join pg_language l on l.oid=prolang
union all select format('table %s kind=%s persistence=%s',nm,relkind,relpersistence) from c where relkind in ('r','p','f','m')
union all select format('rls %s enabled=%s forced=%s',nm,relrowsecurity,relforcerowsecurity) from c where relkind='r'
union all select format('column %s.%s position=%s type=%s notnull=%s identity=%s generated=%s',nm,attname,row_number() over(partition by c.oid order by attnum),format_type(atttypid,atttypmod),attnotnull,coalesce(nullif(attidentity,''),'-'),coalesce(nullif(attgenerated,''),'-')) from pg_attribute a join c on c.oid=attrelid where attnum>0 and not attisdropped and relkind in ('r','v')
union all select format('default %s.%s = %s',nm,attname,pg_get_expr(adbin,adrelid)) from pg_attrdef d join c on c.oid=adrelid join pg_attribute a on a.attrelid=c.oid and a.attnum=d.adnum
union all select format('constraint %s %s valid=%s %s',nm,conname,convalidated,pg_get_constraintdef(o.oid)) from pg_constraint o join c on c.oid=conrelid
union all select format('index %s.%s valid=%s %s',nspname,i.relname,indisvalid,pg_get_indexdef(i.oid)) from pg_index x join pg_class i on i.oid=indexrelid join n on n.oid=i.relnamespace
union all select format('trigger %s enabled=%s %s',nm,tgenabled,pg_get_triggerdef(t.oid)) from pg_trigger t join c on c.oid=tgrelid where not tgisinternal
-- A dump rewrites one array literal in paper_positions_v. Both spellings are the same value and get the same text here.
union all select format('view %s options=%s md5=%s',nm,coalesce(array_to_string(reloptions,','),'-'),md5(regexp_replace(pg_get_viewdef(c.oid),'\(ARRAY\[([0-9.]+), ([0-9.]+)\]\)::double precision\[\]','ARRAY[(\1)::double precision, (\2)::double precision]','g'))) from c where relkind='v'
union all select format('sequence %s type=%s start=%s increment=%s min=%s max=%s cycle=%s owned=%s',nm,format_type(seqtypid,null),seqstart,seqincrement,seqmin,seqmax,seqcycle,coalesce((select refobjid::regclass||'.'||attname from pg_depend d join pg_attribute a on a.attrelid=refobjid and a.attnum=refobjsubid where d.objid=c.oid and deptype in ('a','i') and d.classid='pg_class'::regclass),'-')) from pg_sequence s join c on c.oid=seqrelid
union all select format('policy %s %s',nm,polname) from pg_policy join c on c.oid=polrelid
union all select format('type %s.%s kind=%s',nspname,typname,typtype) from pg_type t join n on n.oid=typnamespace where typtype in ('d','e','r')
union all select distinct format('depends view %s on %s',nm,refobjid::regclass) from c join pg_rewrite r on r.ev_class=c.oid join pg_depend d on d.objid=r.oid and d.classid='pg_rewrite'::regclass and d.refclassid='pg_class'::regclass where relkind='v' and refobjid<>c.oid
union all select distinct format('depends view %s on function %s',nm,refobjid::regprocedure) from c join pg_rewrite r on r.ev_class=c.oid join pg_depend d on d.objid=r.oid and d.classid='pg_rewrite'::regclass and d.refclassid='pg_proc'::regclass where relkind='v'
) x order by line collate "C";
