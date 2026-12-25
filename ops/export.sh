#!/usr/bin/env bash
# M7-01: the final export of a finished period from the old system. Reads the source, changes nothing in it, closes no position and decides nothing.
#   export.sh check   <period>                                             is the period finished; exit 1 when not
#   export.sh run     <period> <private directory> [--decision <file>]     the check, then backup/source_archive.sh (Source and Portable, one snapshot)
#   export.sh confirm <result.json> <key> <copy 1> <copy 2>                two downloaded copies, from two places: the same files, whole, readable with the key
# Connection: PG* or a libpq service of the old database. For "run" also AGE_RECIPIENTS and ARCHIVE_DIR_TOKEN (backup/host_check.sh).
# The time and the dates come from db/archived_periods.txt: nothing runs before the end of the drain and 15 minutes.
# When something is left (an open position, a pause, a gap) only the owner decides. The file has three lines: the line LEFT that "check" printed,
# "DECISION <what is done, at least 20 characters>" and "OWNER <date>". It is copied to the result; no number changes.
# SIMULATION=yes with NOW and DRAIN_END is for tests; the result then says "synthetic": true and no gate accepts it.
set -Eeuo pipefail
cd "$(dirname "$0")/.."; . backup/lib.sh; mode=${1:-}
utc() { date -u -d "$1" +%FT%TZ; }
if [[ "$mode" == confirm ]]; then
  [[ $# == 5 && -s "$2" && -s "$3" && -d "$4" && -d "$5" ]] || die 'usage: export.sh confirm <result.json> <key> <copy 1> <copy 2>' 2
  a=$(cd "$4" && pwd -P); b=$(cd "$5" && pwd -P); [[ "$a" != "$b" && "$(stat -c %d:%i "$a/SHA256SUMS")" != "$(stat -c %d:%i "$b/SHA256SUMS")" ]] || die THE_SAME_COPY_TWICE
  want=$(sed -n 's/.*"sums": "\([0-9a-f]\{64\}\)".*/\1/p' "$2"); [[ -n "$want" ]] || die RESULT_FILE
  for d in "$a" "$b"; do (cd "$d" && sha256sum --quiet -c SHA256SUMS) >/dev/null 2>&1 || die "CHECKSUM_$([[ $d == "$a" ]] && echo 1 || echo 2)"; [[ "$(sha256sum < "$d/SHA256SUMS" | cut -d' ' -f1)" == "$want" ]] || die ANOTHER_ARCHIVE
    for f in source.dump portable.dump manifest.txt inventory.txt; do [[ -s "$d/$f.age" ]] && age -d -i "$3" "$d/$f.age" >/dev/null 2>&1 || die "NOT_READABLE_$f"; done; done
  tmp=$(mktemp "$2.XXXXXX"); sed "s/\"copies\": [0-9]*/\"copies\": 2/; s/\"confirmed_at\": [^,]*/\"confirmed_at\": \"$(date -u +%FT%TZ)\"/" "$2" > "$tmp"; mv "$tmp" "$2"; echo 'OK two whole copies'; exit; fi
name=${2:-}; [[ "$mode" =~ ^(check|run)$ && "$name" =~ ^[a-z][a-z0-9_]+$ ]] || die 'usage: export.sh check|run|confirm …' 2
now=$(date -u +%s); drain=$(awk -v n="$name" '$1==n {print $5}' db/archived_periods.txt); [[ -n "$drain" ]] || die PERIOD_NOT_IN_ARCHIVED_PERIODS; synthetic=false
if [[ "${SIMULATION:-}" == yes ]]; then synthetic=true; now=$(date -u -d "${NOW:?}" +%s); drain=$(utc "${DRAIN_END:?}"); else [[ -z "${NOW:-}${DRAIN_END:-}" ]] || die TIME_ONLY_IN_SIMULATION; fi
[[ $now -ge $(( $(date -u -d "$drain" +%s) + 900 )) ]] || die "TOO_EARLY not before $(utc "$drain 15 minutes")"
state() { psql -XqAt -v ON_ERROR_STOP=1 -v drain="$drain" -f ops/export.sql; }
read=$(state) || die SOURCE_NOT_READ; facts=$(sed -n 1p <<<"$read"); left=$(sed -n 2p <<<"$read"); [[ "$facts" == '{'* ]] || die SOURCE_NOT_READ
[[ "$left" != NOT_DRAINED ]] || die 'NOT_DRAINED the last Monitor of the main portfolio or of SKIPPED has not passed the end of the drain'
if [[ -z "$left" ]]; then echo "OK finished $name"; else echo "LEFT $name $left"; fi
[[ "$mode" == run ]] || { [[ -z "$left" ]]; exit; }
out=${3:-}; [[ -d "$out" ]] || die OUTPUT_DIRECTORY 2; decision=''
if [[ -n "$left" ]]; then
  [[ "${4:-}" == --decision && -s "${5:-}" ]] || die OWNER_DECISION_REQUIRED
  grep -qxF "LEFT $name $left" "$5" || die DECISION_IS_ABOUT_ANOTHER_STATE; grep -qE '^DECISION .{20,}$' "$5" && grep -qE '^OWNER [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$5" || die DECISION_INCOMPLETE
  decision=$(grep '^DECISION ' "$5" | head -1 | cut -c10-); elif [[ -n "${4:-}" ]]; then die NOTHING_TO_DECIDE; fi
made=$(backup/source_archive.sh crypto_ai "$out") || die ARCHIVE; set_name=${made##*set=}
# The facts are read again: a change during the export means that somebody still writes in the finished period.
[[ "$(state)" == "$read" ]] || die SOURCE_CHANGED_DURING_EXPORT
umask 077; [[ ! -e "$out/$set_name.json" ]] || die RESULT_EXISTS
psql -XqAt -v ON_ERROR_STOP=1 -v f="$facts" -v p="$name" -v s="$set_name" -v x="$(sha256sum < "$out/$set_name/SHA256SUMS" | cut -d' ' -f1)" -v l="$left" -v d="$decision" -v a="$(date -u +%FT%TZ)" -v g="${GIT_SHA:-$(git rev-parse HEAD 2>/dev/null || true)}" -v y=$synthetic > "$out/$set_name.json" <<'S'
select jsonb_pretty(jsonb_build_object('kind','export','period',:'p','at',:'a','synthetic',:'y'::boolean,'git_sha',:'g','set',:'s','sums',:'x','left',:'l','decision',:'d','facts',:'f'::jsonb,'copies',0,'confirmed_at',null));
S
echo "OK exported $set_name.json"
