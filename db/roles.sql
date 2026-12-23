-- Roles of the server, applied by a superuser. Safe to repeat. No passwords here: they are set outside Git.
\set ON_ERROR_STOP on
select format('create role %I nologin',r) from unnest(array['crypto_owner','crypto_api','crypto_report','crypto_backup']) r where not exists(select from pg_roles where rolname=r) \gexec
-- crypto_owner owns every object and runs migrations. The other two only call functions. crypto_backup gets its rights from backup/init.sh.
alter role crypto_owner nosuperuser nocreatedb nocreaterole noreplication nobypassrls noinherit;
alter role crypto_api login nosuperuser nocreatedb nocreaterole noreplication nobypassrls noinherit connection limit 10;
alter role crypto_report login nosuperuser nocreatedb nocreaterole noreplication nobypassrls noinherit connection limit 10;
alter role crypto_api set statement_timeout='55s'; -- below the 60 s timeout of n8n
alter role crypto_report set statement_timeout='55s';
alter role crypto_api set idle_in_transaction_session_timeout='60s';
alter role crypto_report set idle_in_transaction_session_timeout='60s';
-- No role may act as another one.
select format('revoke %I from %I',g.rolname,m.rolname) from pg_auth_members a join pg_roles g on g.oid=a.roleid join pg_roles m on m.oid=a.member
 where m.rolname in ('crypto_owner','crypto_api','crypto_report') or g.rolname='crypto_owner' and not m.rolsuper \gexec
