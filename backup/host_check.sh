#!/usr/bin/env bash
# Run on the HOST before the archive directory is mounted in a container:
#   host_check.sh <new or existing private directory>
# A container sees only the mounted directory, so it cannot tell whether that directory lies inside a Git checkout.
# This check sees the real path. It leaves a one-day token that source_archive.sh requires. Changes nothing else.
set -euo pipefail
die() { echo "ERROR $1" >&2; exit 2; }
[[ $# == 1 && -n "$1" ]] || die 'usage: host_check.sh <directory>'
parent=$(cd -P -- "$(dirname -- "$1")" 2>/dev/null && pwd -P) || die OUTPUT_PARENT_MISSING
[[ -e "$1" || -L "$1" ]] || { umask 077; mkdir -- "$parent/$(basename -- "$1")"; created=1; }
real=$(cd -P -- "$1" 2>/dev/null && pwd -P) || die OUTPUT_NOT_A_DIRECTORY
bad() { [[ -z "${created:-}" ]] || rmdir -- "$real"; die "$1"; }
d=$real
while :; do # .git is a directory in a checkout and a file in a worktree or submodule; HEAD+objects+refs is a bare repository
  [[ ! -e "$d/.git" && ! -L "$d/.git" ]] && [[ ! ( -e "$d/HEAD" && -d "$d/objects" && -d "$d/refs" ) ]] || bad OUTPUT_INSIDE_GIT
  [[ "$d" != / && -n "$d" ]] || break
  d=$(dirname -- "$d")
done
[[ "$real" != / && "$real" != "${HOME:-/}" ]] || bad OUTPUT_NOT_SEPARATE
token=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
(umask 022; echo "$token" > "$real/.crypto-ai-archive")
echo "ARCHIVE_DIR_TOKEN=$token"
