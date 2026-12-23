-- One line per security fact of the source: roles, extensions, owners, privileges, RLS, policies, and hashes of the code.
-- Variable: schemas (regular expression). Holds no password, password hash, key, setting value, function text or user row.
-- Order independent. The last line carries the number of lines, so a truncated file is detected.
\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned
set timezone='UTC'; set search_path='pg_catalog'; set quote_all_identifiers=off;
with ns as (select oid,nspname s,nspowner,nspacl from pg_namespace where nspname ~ :'schemas' and nspname !~ '^(pg_|information_schema)'),
who as (select oid,rolname::text r from pg_roles union all select 0,'PUBLIC'),
obj as ( -- kind, name, owner, acl (the built-in default when no privilege was ever changed)
 select 'schema' k,s name,nspowner own,coalesce(nspacl,acldefault('n',nspowner)) acl from ns
 union all select case relkind when 'S' then 'sequence' when 'v' then 'view' when 'm' then 'matview' when 'f' then 'foreign' else 'table' end,
  format('%I.%I',s,relname),relowner,coalesce(relacl,acldefault(case relkind when 'S' then 's'::"char" else 'r'::"char" end,relowner)) from pg_class c join ns on ns.oid=relnamespace where relkind in ('r','p','v','m','S','f')
 union all select 'function',format('%I.%I(%s)',s,proname,pg_get_function_identity_arguments(p.oid)),proowner,coalesce(proacl,acldefault('f',proowner)) from pg_proc p join ns on ns.oid=pronamespace
 union all select 'type',format('%I.%I',s,typname),typowner,coalesce(typacl,acldefault('T',typowner)) from pg_type t join ns on ns.oid=typnamespace
  where typtype in ('e','d','r') or typtype='c' and exists(select from pg_class c where c.oid=typrelid and relkind='c')
), lines as (
 select 'role '||rolname||format(' super=%s inherit=%s createrole=%s createdb=%s login=%s replication=%s bypassrls=%s',rolsuper,rolinherit,rolcreaterole,rolcreatedb,rolcanlogin,rolreplication,rolbypassrls) l from pg_roles where rolname !~ '^pg_'
 union all select format('member %s of %s admin=%s inherit=%s set=%s',m.r,g.r,admin_option,inherit_option,set_option) from pg_auth_members a join who m on m.oid=a.member join who g on g.oid=a.roleid
 union all select 'extension '||extname||' '||extversion||' schema='||nspname from pg_extension e join pg_namespace n on n.oid=extnamespace
 -- Only the names of settings: their values can hold secrets.
 union all select format('setting %s %s',coalesce(w.r,'ALL'),split_part(c,'=',1)) from pg_db_role_setting x left join who w on w.oid=x.setrole and x.setrole<>0 cross join lateral unnest(setconfig) c where setdatabase in (0,(select oid from pg_database where datname=current_database()))
 union all select format('owner %s %s %s',k,name,r) from obj join who on who.oid=own
 union all select format('grant %s %s %s=%s grantable=%s by=%s',k,name,e.r,privilege_type,is_grantable,g.r) from obj cross join lateral aclexplode(acl) a join who e on e.oid=a.grantee join who g on g.oid=a.grantor
 union all select format('grant column %I.%I.%I %s=%s grantable=%s by=%s',s,relname,attname,e.r,privilege_type,is_grantable,g.r) from pg_attribute t join pg_class c on c.oid=attrelid join ns on ns.oid=relnamespace cross join lateral aclexplode(attacl) a join who e on e.oid=a.grantee join who g on g.oid=a.grantor
 union all select format('default %s in %s %s %s=%s grantable=%s',o.r,ns.s,defaclobjtype,e.r,privilege_type,is_grantable) from pg_default_acl d join ns on ns.oid=defaclnamespace join who o on o.oid=defaclrole cross join lateral aclexplode(defaclacl) a join who e on e.oid=a.grantee
 union all select format('rls %I.%I enabled=%s forced=%s',s,relname,relrowsecurity,relforcerowsecurity) from pg_class c join ns on ns.oid=relnamespace where relkind in ('r','p')
 union all select format('policy %I.%I %I %s %s roles=%s using=%s check=%s',s,relname,polname,polcmd,case when polpermissive then 'permissive' else 'restrictive' end,(select string_agg(r,',' order by r collate "C") from who where who.oid=any(polroles)),
  md5(coalesce(pg_get_expr(polqual,polrelid),'')),md5(coalesce(pg_get_expr(polwithcheck,polrelid),''))) from pg_policy p join pg_class c on c.oid=polrelid join ns on ns.oid=relnamespace
 union all select format('code %I.%I(%s) definer=%s config=%s body=%s',s,proname,pg_get_function_identity_arguments(p.oid),prosecdef,coalesce(array_to_string(proconfig,';'),'-'),md5(prosrc)) from pg_proc p join ns on ns.oid=pronamespace
 union all select format('view %I.%I options=%s body=%s',s,relname,coalesce(array_to_string(reloptions,','),'-'),
  -- A dump and restore moves this cast from the array to its elements; the two forms are the same expression.
  md5(regexp_replace(pg_get_viewdef(c.oid),'\(ARRAY\[([0-9.]+), ([0-9.]+)\]\)::double precision\[\]','ARRAY[(\1)::double precision, (\2)::double precision]','g'))) from pg_class c join ns on ns.oid=relnamespace where relkind in ('v','m')
 union all select format('trigger %I.%I %I %s %s',s,relname,tgname,tgenabled,md5(pg_get_triggerdef(t.oid))) from pg_trigger t join pg_class c on c.oid=tgrelid join ns on ns.oid=relnamespace where not tgisinternal
), out as (select l,0 z from lines union all select 'end '||count(*),1 from lines)
select l from out order by z,l collate "C";
