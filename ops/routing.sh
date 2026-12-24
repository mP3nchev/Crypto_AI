#!/usr/bin/env bash
# M7-05: who answers on the public address, the old or the new Dashboard. Only labels and running containers change; nothing is deleted.
#   routing.sh show
#   routing.sh switch  [--execute]    old Dashboard stopped, new one public, checked over HTTPS; when the check fails everything goes back
#   routing.sh restore [--execute]    the way back: new one not public, old Dashboard started and checked
# switch --execute needs the decision and the approval of the owner for exactly this stack (ops/gate.mjs permit). restore is the way out and needs neither.
# Without --execute it only says what it would do. Settings (environment):
#   GATE, APPROVAL  the decision of the stage "switch" and the file with the line of the owner      JOURNAL  the journal of the plan (ops/cutover.mjs)
#   ISOLATED=yes  only for a rehearsal: no decision, refused for DATA_CLASS=real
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
decision=''; journal() { [[ -z "${JOURNAL:-}" ]] || printf '{"at":"%s","action":"%s","decision":"%s"}\n' "$(date -u +%FT%T.%3NZ)" "$1" "$decision" >> "$JOURNAL"; }
allowed() { # before the first change: this stack, its files, the images of its settings and those that run are those of the decision
  if [[ "${ISOLATED:-}" == yes ]]; then [[ "$(val DATA_CLASS)" != real ]] || die ISOLATED_WITH_REAL_DATA; return; fi
  [[ -n "${JOURNAL:-}" ]] && : >> "$JOURNAL" || die JOURNAL_MISSING; local s v=("environment=operational" "project=$project" "host=$host") run=("git_sha=$(node ops/release.mjs --checkout)")
  for s in postgres api dashboard backup; do v+=("image_$s=$(val "IMAGE_${s^^}")"); run+=("image_$s=$(docker ps --no-trunc --filter "label=com.docker.compose.project=$project" --filter "label=com.docker.compose.service=$s" --format '{{.Image}}')"); done
  decision=$(node ops/gate.mjs permit switch "${GATE:-}" "${APPROVAL:-}" "${v[@]}") && node ops/gate.mjs permit switch "$GATE" "$APPROVAL" "${run[@]}" >/dev/null || die NOT_ALLOWED; }
state="old=$(old_running && echo running || echo stopped) public=$(val PUBLIC)"
case $mode in
  show) echo "$state answers=$(if shows_old; then echo old; elif shows_new; then echo new; else echo nobody; fi)" ;;
  switch)
    for s in api dashboard; do id=$(dc ps -q "$s"); [[ -n "$id" && "$(docker inspect -f '{{.State.Health.Status}}' "$id")" == healthy ]] || die "NEW_${s^^}_NOT_HEALTHY"; done
    [[ -z "$go" ]] || allowed
    if ! old_running && shows_new; then [[ -z "$go" || "$(grep '"action"' "${JOURNAL:-/dev/null}" | tail -1)" == *'"switch"'* ]] || journal switch; echo 'OK already new'; exit; fi
    [[ -n "$go" ]] || { echo "WOULD stop $OLD_DASHBOARD, set PUBLIC=true, check https ($state)"; exit; }
    docker update --restart unless-stopped "$OLD_DASHBOARD" >/dev/null; docker stop "$OLD_DASHBOARD" >/dev/null || die OLD_DASHBOARD_NOT_STOPPED # one address, one owner: never both
    if public true && waits shows_new; then journal switch; echo 'OK new'; else echo 'the new Dashboard does not answer; going back' >&2; (restore) || die SWITCH_FAILED_AND_NOT_RESTORED; die SWITCH_FAILED_OLD_RESTORED; fi ;;
  restore)
    if old_running && [[ "$(val PUBLIC)" == false ]] && shows_old; then echo 'OK already old'; exit; fi
    [[ -n "$go" ]] || { echo "WOULD set PUBLIC=false, start $OLD_DASHBOARD, check https ($state)"; exit; }
    restore; journal restore; echo 'OK old' ;;
esac
