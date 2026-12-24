#!/usr/bin/env bash
# M7-05: who answers on the public address, the old or the new Dashboard. Only labels and running containers change; nothing is deleted.
#   routing.sh show
#   routing.sh switch  [--execute]    old Dashboard stopped, new one public, checked over HTTPS; when the check fails everything goes back
#   routing.sh restore [--execute]    the way back: new one not public, old Dashboard started and checked
# Without --execute it only says what it would do. Settings (environment):
#   COMPOSE_ENV  the .env file of the new stack; only its line PUBLIC= is changed      COMPOSE_FILE_NEW  default deploy/compose.yaml
#   OLD_DASHBOARD  name of the container of the old Dashboard      OLD_TEXT  a text that only its first page has
#   PROBE  optional host:port of Traefik, for a check that does not depend on DNS      PROBE_CA  optional CA file, for tests
set -Eeuo pipefail
die() { echo "ERROR $1" >&2; exit "${2:-1}"; }
cd "$(dirname "$0")/.."; mode=${1:-}; go=${2:-}; file=${COMPOSE_FILE_NEW:-deploy/compose.yaml}
[[ "$mode" =~ ^(show|switch|restore)$ && ( -z "$go" || "$go" == --execute ) ]] || die 'usage: routing.sh show|switch|restore [--execute]' 2
[[ -f "${COMPOSE_ENV:-}" && -n "${OLD_DASHBOARD:-}" && -n "${OLD_TEXT:-}" ]] || die SETTINGS_MISSING 2
val() { sed -n "s/^$1=//p" "$COMPOSE_ENV" | tail -1; }
host=$(val PUBLIC_HOST); project=$(val COMPOSE_PROJECT_NAME); [[ "$host" =~ ^[a-z0-9.-]+$ && -n "$project" && $(grep -c '^PUBLIC=' "$COMPOSE_ENV") == 1 ]] || die BAD_ENV_FILE 2
unset PUBLIC; dc() { docker compose -f "$file" --env-file "$COMPOSE_ENV" "$@"; }
port=443; at=(); [[ -z "${PROBE:-}" ]] || { port=${PROBE##*:}; at=(--resolve "$host:$port:${PROBE%:*}"); }; [[ -z "${PROBE_CA:-}" ]] || at+=(--cacert "$PROBE_CA")
get() { curl --noproxy '*' -sS -m 10 "${at[@]}" "$@" 2>/dev/null || true; }
code() { get -o /dev/null -w '%{http_code}' "https://$host:$port$1"; }
old_running() { [[ "$(docker inspect -f '{{.State.Running}}' "$OLD_DASHBOARD" 2>/dev/null)" == true ]]; }
shows_old() { [[ "$(get "https://$host:$port/")" == *"$OLD_TEXT"* ]]; }
# The page, a guarded report, and no way to the internal API.
shows_new() { local p; p=$(get "https://$host:$port/"); [[ "$p" == *'id="root"'* && "$p" != *"$OLD_TEXT"* && "$(code /api/session)" == 401 && "$(code /api/report)" == 401 ]] && [[ "$(get "https://$host:$port/internal/v1/period")" != *NO_LIVE_PERIOD* && "$(code /internal/v1/period)" != 409 ]]; }
waits() { local i; for i in $(seq 30); do ! "$1" || return 0; sleep 1; done; return 1; }
public() { local t; t=$(mktemp "$COMPOSE_ENV.XXXXXX"); sed "s/^PUBLIC=.*/PUBLIC=$1/" "$COMPOSE_ENV" > "$t"; chmod --reference="$COMPOSE_ENV" "$t"; mv "$t" "$COMPOSE_ENV"; dc up -d --no-deps --wait --wait-timeout 90 api dashboard >/dev/null 2>&1; }
# A new one that cannot start again is stopped: the old one needs the address.
restore() { public false || dc stop api dashboard >/dev/null 2>&1 || die NEW_DASHBOARD_NOT_CLOSED; old_running || docker start "$OLD_DASHBOARD" >/dev/null || die OLD_DASHBOARD_NOT_STARTED; waits shows_old || die OLD_DASHBOARD_DOES_NOT_ANSWER; }
docker inspect "$OLD_DASHBOARD" >/dev/null 2>&1 || die OLD_DASHBOARD_NOT_FOUND
state="old=$(old_running && echo running || echo stopped) public=$(val PUBLIC)"
case $mode in
  show) echo "$state answers=$(if shows_old; then echo old; elif shows_new; then echo new; else echo nobody; fi)" ;;
  switch)
    for s in api dashboard; do id=$(dc ps -q "$s"); [[ -n "$id" && "$(docker inspect -f '{{.State.Health.Status}}' "$id")" == healthy ]] || die "NEW_${s^^}_NOT_HEALTHY"; done
    if ! old_running && shows_new; then echo 'OK already new'; exit; fi
    [[ -n "$go" ]] || { echo "WOULD stop $OLD_DASHBOARD, set PUBLIC=true, check https ($state)"; exit; }
    docker update --restart unless-stopped "$OLD_DASHBOARD" >/dev/null; docker stop "$OLD_DASHBOARD" >/dev/null || die OLD_DASHBOARD_NOT_STOPPED # one address, one owner: never both
    if public true && waits shows_new; then echo 'OK new'; else echo 'the new Dashboard does not answer; going back' >&2; (restore) || die SWITCH_FAILED_AND_NOT_RESTORED; die SWITCH_FAILED_OLD_RESTORED; fi ;;
  restore)
    if old_running && [[ "$(val PUBLIC)" == false ]] && shows_old; then echo 'OK already old'; exit; fi
    [[ -n "$go" ]] || { echo "WOULD set PUBLIC=false, start $OLD_DASHBOARD, check https ($state)"; exit; }
    restore; echo 'OK old' ;;
esac
