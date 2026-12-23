-- Lists the kinds of user objects in the current database; prints exactly "empty" when there are none.
-- Everything created after initdb has an oid of 16384 or more (FirstNormalObjectId), in whatever schema it is.
with o as (
 select 'relation' k,oid from pg_class union all select 'function',oid from pg_proc union all select 'type',oid from pg_type union all select 'schema',oid from pg_namespace
 union all select 'extension',oid from pg_extension union all select 'operator',oid from pg_operator union all select 'opclass',oid from pg_opclass union all select 'opfamily',oid from pg_opfamily
 union all select 'collation',oid from pg_collation union all select 'conversion',oid from pg_conversion union all select 'cast',oid from pg_cast union all select 'language',oid from pg_language
 union all select 'text search',oid from pg_ts_config union all select 'text search',oid from pg_ts_dict union all select 'text search',oid from pg_ts_parser union all select 'text search',oid from pg_ts_template
 union all select 'event trigger',oid from pg_event_trigger union all select 'publication',oid from pg_publication union all select 'subscription',oid from pg_subscription where subdbid=(select oid from pg_database where datname=current_database())
 union all select 'foreign data',oid from pg_foreign_data_wrapper union all select 'foreign data',oid from pg_foreign_server union all select 'access method',oid from pg_am
 union all select 'default privilege',oid from pg_default_acl union all select 'large object',oid from pg_largeobject_metadata
), found as (select k,count(*) n from o where oid::bigint>=16384 group by k)
select coalesce(string_agg(k||'='||n,', ' order by k),'empty') as target from found;
