#!/usr/bin/env bash
# First start. Never overwrites an existing value and never prints one.
#   init.sh secrets   as root, without network: creates the files under /secrets
#   init.sh roles     as uid 999: creates the database and the backup role
set -Eeuo pipefail
umask 077
put() { # put <file> <uid>; value on stdin
  # An unread pipe would end a second start with SIGPIPE, so an existing file still drains stdin.
  if [[ -s "$1" ]]; then cat >/dev/null; return; fi
  { cat > "$1.new"; chown "$2:$2" "$1.new"; chmod 0400 "$1.new"; mv "$1.new" "$1"; echo "created $(basename "$1")"; }
}
rnd() { head -c 32 /dev/urandom | base64 | tr -d '=+/\n' | cut -c1-40; }
case ${1:-} in
secrets)
  cd /secrets
  # The conditions that do not depend on files of the owner are checked before anything is created.
  class=${DATA_CLASS:-real}
  if [[ "$class" == real ]]; then
    [[ "${TEST_KEY:-no}" == no ]] || { echo 'ERROR TEST_KEY_ENABLED' >&2; exit 1; }
    [[ ! -e backup/test.key && ! -L backup/test.key ]] || { echo 'ERROR TEST_KEY_LEFT' >&2; exit 1; }
  elif [[ "$class" != test ]]; then echo 'ERROR DATA_CLASS_UNKNOWN' >&2; exit 1; fi
  chmod 0711 .
  for d in "postgres 999" "backup 999" "api 1000"; do set -- $d; mkdir -p "$1"; chown "$2:$2" "$1"; chmod 0700 "$1"; done
  rnd | put postgres/superuser 999
  rnd | put api/internal_token 1000
  # The passwords of the two database roles: one copy for the step "roles", one for the API.
  for r in crypto_api crypto_report; do rnd | put "postgres/$r" 999; put "api/$r" 1000 < "postgres/$r"; done
  # The owner puts this file here once, see api/tools/hash-password.mjs. The API does not start without it.
  [[ ! -f api/login || -L api/login ]] || { chown 1000:1000 api/login; chmod 0400 api/login; }
  [[ -s backup/pgpass ]] || printf 'postgres:5432:*:crypto_backup:%s\n' "$(rnd)" | put backup/pgpass 999
  if [[ -n "${AGE_RECIPIENT:-}" ]]; then
    [[ "$AGE_RECIPIENT" =~ ^age1[a-z0-9]{50,}$ ]] && age -r "$AGE_RECIPIENT" </dev/null >/dev/null 2>&1 || { echo 'ERROR AGE_RECIPIENT' >&2; exit 1; }
    echo "$AGE_RECIPIENT" > backup/recipients.new; chown 999:999 backup/recipients.new; chmod 0400 backup/recipients.new; mv backup/recipients.new backup/recipients
  elif [[ "${TEST_KEY:-}" == yes ]]; then # test environment only: the private key stays on the same server
    [[ -s backup/test.key ]] || { age-keygen 2>/dev/null | put backup/test.key 999; age-keygen -y backup/test.key | put backup/recipients 999; }
  else echo 'ERROR AGE_RECIPIENT_MISSING' >&2; exit 1; fi
  if [[ "$class" == real ]]; then BACKUP_SECRETS=/secrets/backup RCLONE_CONFIG=/secrets/backup/rclone.conf "$(dirname "$0")/guard.sh" config >/dev/null; fi
  echo 'OK secrets' ;;
roles)
  export PGHOST=postgres PGUSER=postgres PGDATABASE=postgres PGPASSWORD; PGPASSWORD=$(cat /secrets/postgres/superuser)
  pw=$(cut -d: -f5 /secrets/backup/pgpass); api=$(cat /secrets/postgres/crypto_api); report=$(cat /secrets/postgres/crypto_report)
  # The password goes through stdin, and logging of this session is off, so it reaches neither the process list nor the log.
  psql -Xq -v ON_ERROR_STOP=1 <<S
set log_statement='none'; set log_min_error_statement='panic'; set log_min_duration_statement=-1;
select 'create role crypto_backup' where not exists(select from pg_roles where rolname='crypto_backup') \gexec
alter role crypto_backup login bypassrls nosuperuser nocreatedb nocreaterole connection limit 5 password '$pw';
alter role crypto_backup set default_transaction_read_only=on;
grant pg_read_all_data to crypto_backup;
-- The other attributes and all rights of these two come from db/roles.sql and the migrations.
select format('create role %I nosuperuser noinherit',r) from unnest(array['crypto_api','crypto_report']) r where not exists(select from pg_roles where rolname=r) \gexec
alter role crypto_api login password '$api';
alter role crypto_report login password '$report';
select 'create database ${DATABASE:?}' where not exists(select from pg_database where datname='${DATABASE}') \gexec
revoke connect on database ${DATABASE} from public;
grant connect on database ${DATABASE} to crypto_backup;
S
  echo 'OK roles' ;;
*) echo 'usage: init.sh secrets|roles' >&2; exit 2 ;;
esac
