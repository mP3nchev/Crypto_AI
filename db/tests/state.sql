-- One line for every table of the engine: name and hash of its rows.
select c.oid::regclass||' '||md5(coalesce((xpath('/row/s/text()',query_to_xml(format('select string_agg(x::text,chr(10) order by x::text collate "C") s from %s x',c.oid::regclass),false,true,'')))[1]::text,'')) from pg_class c join pg_namespace n on n.oid=relnamespace where relkind='r' and nspname ~ '^crypto_' order by 1;
