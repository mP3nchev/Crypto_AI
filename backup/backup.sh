#!/usr/bin/env bash
# One backup: dump, encrypt, upload, verify, clean up. Always updates the status file.
# Environment: DATABASES (space separated), AGE_RECIPIENTS, STATE_DIR, and for off-site copies REMOTE (rclone path of this project only) with RCLONE_CONFIG.
. "$(dirname "$0")/lib.sh"
: "${DATABASES:?}" "${AGE_RECIPIENTS:?}" "${STATE_DIR:?}"
remote=${REMOTE:-}; now=$(date -u +%s); stamp=$(date -u -d "@$now" +%Y%m%dT%H%M%SZ)
sets="$STATE_DIR/sets"; work="$sets/.$stamp"; mkdir -p "$sets"
exec 9>"$STATE_DIR/.lock"; flock -n 9 || die ALREADY_RUNNING 4
state() { sed -n "s/.*\"$1\":\([0-9]*\).*/\1/p" "$STATE_DIR/status.json" 2>/dev/null || true; }
write_status() { # write_status <error or empty> <last success> <last off-site>
  printf '{"last_attempt":%s,"last_success":%s,"last_offsite":%s,"error":"%s","set":"%s"}\n' "$now" "${2:-0}" "${3:-0}" "$1" "$stamp" > "$STATE_DIR/.status" && mv "$STATE_DIR/.status" "$STATE_DIR/status.json"
}
ok=$(state last_success); off=$(state last_offsite); ok=${ok:-0}; off=${off:-0}
fail() { write_status "$1" "$ok" "$off"; echo "ERROR $1" >&2; rm -rf "$work"; exit 1; }
trap 'fail UNEXPECTED' ERR
private=$(mktemp -d); trap 'rm -rf "$private"' EXIT
rm -rf "$sets"/.2*; mkdir "$work"
[[ -s "$AGE_RECIPIENTS" ]] || fail RECIPIENT_MISSING
! grep -q 'AGE-SECRET-KEY' "$AGE_RECIPIENTS" || fail PRIVATE_KEY_AS_RECIPIENT
if [[ -n "$remote" ]]; then # refuse the root of a drive: retention must stay inside this project's directory
  [[ "$remote" =~ ^[A-Za-z0-9_-]+:.*crypto-ai[A-Za-z0-9._-]*/[A-Za-z0-9._-]+$ ]] || fail REMOTE_NOT_A_PROJECT_DIRECTORY
fi
"$backup_dir/guard.sh" config >/dev/null || fail GUARD
if [[ -n "$remote" ]]; then rclone_session "$private" || fail RCLONE_CONFIG_MISSING; fi
# The register names every period, also the archived and the aborted ones. All of them are in each set, whatever the settings say (F67-08).
if [[ " $DATABASES " == *' crypto_app '* ]]; then
  periods=$(PGDATABASE=crypto_app psql -XqAt -v ON_ERROR_STOP=1 -c "select database from crypto_app.periods where status<>'DISCARDED' and prepared_at is not null order by 1") || fail REGISTER_NOT_READ
  DATABASES=$(printf '%s\n' $DATABASES $periods | awk '!x[$0]++' | xargs)
fi
for db in $DATABASES; do
  export PGDATABASE=$db
  # Chained with && on purpose: errexit is off inside a command that is followed by ||.
  ( snapshot_open "$work/.err" && dump_encrypted "$work/$db.dump.age" --snapshot="$SNAPSHOT" \
    && manifest '.' no "$SNAPSHOT" | age -R "$AGE_RECIPIENTS" -o "$work/$db.manifest.age" && snapshot_close ) || fail "DUMP_$db"
done
rm -f "$work/.err"
if [[ -n "$remote" ]]; then # guard.sh: only the owner's private key can read this number back from a downloaded set
  number=$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'); [[ ${#number} == 64 ]] || fail PROOF
  echo "$number" | age -R "$AGE_RECIPIENTS" -o "$work/proof.age" || fail PROOF
  proof="$stamp $(sha256sum <<<"$number" | cut -d' ' -f1) $(sha256sum < "$AGE_RECIPIENTS" | cut -d' ' -f1) $(xargs <<<"$DATABASES")"; unset number
fi
(cd "$work" && sha256sum -- *.age > SHA256SUMS) || fail CHECKSUM
mv "$work" "$sets/$stamp"; work="$sets/$stamp"
if [[ -z "$remote" ]]; then
  ok=$now; write_status '' "$ok" "$off"
  ls -1 "$sets" | grep -E '^[0-9]{8}T[0-9]{6}Z$' | sort -r | tail -n +9 | while read -r s; do rm -rf "${sets:?}/$s"; done
  echo "OK set=$stamp offsite=no"; exit 0
fi
rc() { rclone --retries 2 --low-level-retries 3 --contimeout 20s --timeout 5m "$@"; }
upload() { # SHA256SUMS goes last: a set without it is incomplete. Every file is read back.
  local f a b
  for f in $(cd "$work" && ls -1 -- *.age) SHA256SUMS; do
    rc copyto "$work/$f" "$remote/$stamp/$f" 2>>"$private/err" || return 1
    a=$(sha256sum < "$work/$f"); b=$(rc cat "$remote/$stamp/$f" 2>>"$private/err" | sha256sum) || return 1
    [[ "$a" == "$b" ]] || return 1
  done
}
reason() { # one word: the text of rclone may hold names and is not printed
  if grep -qi 'x509\|certificate' "$1"; then echo TLS_CERTIFICATE
  elif grep -qi 'invalid_grant\|invalid_client\|unauthorized\|token' "$1"; then echo ACCESS
  elif grep -qi 'quota\|rateLimit\|storageQuota' "$1"; then echo QUOTA
  elif grep -qi 'no such host\|dial tcp\|timeout\|connection re' "$1"; then echo NETWORK
  elif [[ -s "$1" ]]; then echo OTHER; else echo READ_BACK_DIFFERS; fi 2>/dev/null
}
if ! upload; then
  rc purge "$remote/$stamp" >/dev/null 2>&1 || true
  # The local copy stays for the next attempt or a manual restore; only the newest eight are kept.
  ls -1 "$sets" | grep -E '^[0-9]{8}T[0-9]{6}Z$' | sort -r | tail -n +9 | while read -r s; do rm -rf "${sets:?}/$s"; done
  write_status UPLOAD "$now" "$off"; echo 'ERROR UPLOAD' >&2; echo "REASON $(reason "$private/err")" >&2; exit 1
fi
{ cat "$STATE_DIR/proofs" 2>/dev/null || true; echo "$proof"; } | tail -n 5000 > "$STATE_DIR/.proofs"; mv "$STATE_DIR/.proofs" "$STATE_DIR/proofs"
ok=$now; off=$now; write_status '' "$ok" "$off"
# Retention runs only after a verified new copy and only on names this script creates.
warn=''
complete=$(rc lsf -R --files-only --include '/*/SHA256SUMS' "$remote" 2>/dev/null | cut -d/ -f1) && grep -qxF "$stamp" <<<"$complete" || warn=RETENTION
if [[ -z "$warn" ]]; then
  while read -r s; do [[ -z "$s" ]] || rc purge "$remote/$s" >/dev/null 2>&1 || warn=RETENTION; done < <(echo "$complete" | "$backup_dir/retention.sh" "$now")
  # Sets without SHA256SUMS are left by a killed upload. They are never restored; after a day they are removed.
  old=$(date -u -d "@$((now-86400))" +%Y%m%dT%H%M%SZ)
  while read -r s; do [[ ! "$s" =~ ^[0-9]{8}T[0-9]{6}Z$ || ! "$s" < "$old" ]] || grep -qxF "$s" <<<"$complete" || rc purge "$remote/$s" >/dev/null 2>&1 || warn=RETENTION; done \
    < <(rc lsf --dirs-only "$remote" 2>/dev/null | tr -d /)
fi
ls -1 "$sets" | grep -E '^[0-9]{8}T[0-9]{6}Z$' | sort -r | tail -n +3 | while read -r s; do rm -rf "${sets:?}/$s"; done
[[ -z "$warn" ]] || write_status "$warn" "$ok" "$off"
echo "OK set=$stamp offsite=yes${warn:+ warning=$warn}"
