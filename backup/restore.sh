#!/usr/bin/env bash
# Restores one database of a backup set in an EMPTY database and compares it with the manifest.
#   restore.sh <set name|latest> <age identity file> <source database name>
# Takes the set from REMOTE when it is given (the only valid proof of an off-site copy), else from STATE_DIR. Target: PG* variables.
# Roles must exist before the restore; owners and privileges are restored.
. "$(dirname "$0")/lib.sh"
name=${1:-}; identity=${2:-}; db=${3:-}
[[ -n "$name" && -s "$identity" && "$db" =~ ^[a-z0-9_]+$ ]] || die 'usage: restore.sh <set|latest> <identity> <database>' 2
require_empty_target
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
[[ -z "${REMOTE:-}" ]] || rclone_session "$tmp" || die RCLONE_CONFIG_MISSING
if [[ -n "${REMOTE:-}" ]]; then list=$(rclone lsf -R --files-only --include '/*/SHA256SUMS' "$REMOTE" 2>/dev/null | cut -d/ -f1) || die LIST; from=offsite
else list=$(cd "${STATE_DIR:?}/sets" && ls -1); from=local; fi
[[ "$name" != latest ]] || name=$(echo "$list" | grep -E '^[0-9]{8}T[0-9]{6}Z$' | sort | tail -1)
[[ "$name" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] && grep -qx "$name" <<<"$list" || die SET_NOT_FOUND
if [[ $from == offsite ]]; then rclone copy "$REMOTE/$name" "$tmp/set" 2>/dev/null || die DOWNLOAD; else cp -r "$STATE_DIR/sets/$name" "$tmp/set"; fi
[[ -s "$tmp/set/SHA256SUMS" && -s "$tmp/set/$db.dump.age" ]] && (cd "$tmp/set" && sha256sum --quiet -c SHA256SUMS) >/dev/null 2>&1 || die CHECKSUM
age -d -i "$identity" -o "$tmp/dump" "$tmp/set/$db.dump.age" 2>/dev/null || die DECRYPT
age -d -i "$identity" -o "$tmp/manifest" "$tmp/set/$db.manifest.age" 2>/dev/null || die DECRYPT
pg_restore --exit-on-error --single-transaction -d "$PGDATABASE" "$tmp/dump" || die RESTORE
manifest '.' no > "$tmp/actual" || die MANIFEST
cmp -s "$tmp/manifest" "$tmp/actual" || die MANIFEST_DIFFERS
# The number that only the holder of the private key can read from a downloaded set. The owner stores this line on the server (RUNBOOK).
if [[ $from == offsite && -s "$tmp/set/proof.age" ]]; then echo "PROOF $name $(age -d -i "$identity" "$tmp/set/proof.age" 2>/dev/null)"; fi
echo "OK restored set=$name from=$from tables=$(grep -c '^table ' "$tmp/actual" || true) match=yes"
