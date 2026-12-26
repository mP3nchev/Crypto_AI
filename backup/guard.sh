#!/usr/bin/env bash
# Stops an environment that could hold real data without a recoverable off-site backup.
#   guard.sh config   the settings: no test key, off-site target, owner key that age accepts. Every real backup runs it first.
#   guard.sh ready [database …]    config and the owner's proof, of a set that holds all of these databases: a downloaded set was decrypted with the private key. Required before real data.
# DATA_CLASS=real is the default. DATA_CLASS=test skips the conditions, must be written explicitly and is refused for production names.
# Prints one reason per line. Exit code 1 when anything is missing. Prints no key, token or target.
set -euo pipefail
mode=${1:-config}; shift || true; [[ "$mode" == config || "$mode" == ready ]] || { echo 'usage: guard.sh config|ready' >&2; exit 2; }
class=${DATA_CLASS:-real}; bad=0
no() { echo "REFUSED $1" >&2; bad=1; }
names="${INSTANCE:-} ${DATABASE:-} ${DATABASES:-}"
case $class in
test)
  if grep -qiE 'prod|tech3|crypto_app|(^| )main( |$)' <<<"$names"; then no TEST_CLASS_IN_PRODUCTION; fi
  [[ "$mode" != ready ]] || no TEST_CLASS_IS_NEVER_READY ;;
real)
  dir=${BACKUP_SECRETS:-/secrets}
  [[ "${TEST_KEY:-no}" == no ]] || no TEST_KEY_ENABLED
  if [[ -e "$dir/test.key" || -L "$dir/test.key" ]]; then no TEST_KEY_LEFT; fi
  [[ "${REQUIRE_OFFSITE:-true}" == true ]] || no OFFSITE_NOT_REQUIRED
  rcpt=${AGE_RECIPIENTS:-$dir/recipients}
  if [[ ! -s "$rcpt" ]]; then no RECIPIENT_MISSING
  elif grep -q 'AGE-SECRET-KEY' "$rcpt"; then no PRIVATE_KEY_AS_RECIPIENT
  # age checks the checksum of the key; a regular expression would not.
  elif ! age -R "$rcpt" </dev/null >/dev/null 2>&1; then no RECIPIENT_INVALID; fi
  if [[ -z "${REMOTE:-}" ]]; then no REMOTE_MISSING
  elif [[ ! "$REMOTE" =~ ^[A-Za-z0-9_-]+:.*crypto-ai[A-Za-z0-9._-]*/[A-Za-z0-9._-]+$ ]]; then no REMOTE_NOT_A_PROJECT_DIRECTORY; fi
  if [[ ! -s "${RCLONE_CONFIG:-}" ]]; then no RCLONE_CONFIG_MISSING
  elif [[ -n "${REMOTE:-}" ]] && ! grep -qxF "[${REMOTE%%:*}]" "$RCLONE_CONFIG"; then no REMOTE_NOT_CONFIGURED; fi
  if [[ "$mode" == ready ]]; then
    # backup.sh encrypts a random number in every off-site set and keeps only its hash. The number can come only from a set that was decrypted.
    read -r word set number < <(grep -h '^PROOF ' "$dir/restore_proof" 2>/dev/null | tail -1) || true
    if [[ "${word:-}" != PROOF || ! "${set:-}" =~ ^[A-Za-z0-9]+$ || ! "${number:-}" =~ ^[0-9a-f]{64}$ ]]; then no OWNER_RESTORE_PROOF_MISSING
    else
      row=$( [[ ! -s "$rcpt" ]] || grep -E "^$set $(sha256sum <<<"$number" | cut -d' ' -f1) $(sha256sum < "$rcpt" | cut -d' ' -f1)( |$)" "${STATE_DIR:-/state}/proofs" 2>/dev/null | tail -1) || true
      if [[ -z "$row" ]]; then no OWNER_RESTORE_PROOF_INVALID; else held=" $(cut -s -d' ' -f4- <<<"$row") "; for d in "$@"; do [[ "$held" == *" $d "* ]] || no "PROVEN_SET_WITHOUT $d"; done; fi
    fi
  fi ;;
*) no DATA_CLASS_UNKNOWN ;;
esac
[[ $bad == 0 ]] || exit 1
echo "OK $mode class=$class"
