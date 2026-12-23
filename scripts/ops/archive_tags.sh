#!/usr/bin/env bash
# M0-02: the six annotated archive tags. Needs gh (GH_TOKEN with "contents: write" only for create).
#   archive_tags.sh check    reads only; exit code 0 when all six tags exist and are correct, 3 when some are missing
#   archive_tags.sh create   checks all sources and all existing tags first, then creates only what is missing
# Never moves, deletes or overwrites a tag: only the "create reference" call is used, and GitHub refuses it for an existing name.
set -Eeuo pipefail
mode=${1:-check}; repo=${GITHUB_REPOSITORY:-mP3nchev/Crypto_AI}; day=2026-12-23
[[ "$mode" == check || "$mode" == create ]] || { echo 'usage: archive_tags.sh check|create' >&2; exit 2; }
list='claude-check-crypto-ai-folders-D5PML 8df1ddfe529495b6e4b732095814cca85a61a45d
claude-debug-crypto-signals-h4p9v 6219008c1df6dec6322e89d57b3cb50b5d7d321c
claude-debug-trading-system-n6pg9 efc6a6d3e4fa959ad865a2bb3d0b6add42c5b121
claude-laughing-pasteur-rvkegj bb8767ab23f94b87f37d4e61e3cb8c6798479281
live-b10 3d7df01b8fb1102edae4ba3df6f6f5fa0e23fb48
main 41f61f9ba74414c979a79514a5cfa9cb4f7f0657'
die() { echo "STOP $1" >&2; exit 1; }
# All tags at once: a missing name is an answer and not an error, so a failed request cannot be taken for "missing".
tags() { gh api "repos/$repo/git/matching-refs/tags/vps-archive-$day-" -q '.[]|.ref+" "+.object.type+" "+.object.sha'; }
verify() { # sets missing; stops at the first difference
  local all name want got type sha; all=$(tags) || die 'cannot read tags'; missing=''
  while read -r name want; do
    got=$(gh api "repos/$repo/git/ref/heads/archive/$day/$name" -q .object.sha) || die "archive branch $name is missing"
    [[ "$got" == "$want" ]] || die "archive branch $name is $got, expected $want"
    read -r type sha < <(awk -v r="refs/tags/vps-archive-$day-$name" '$1==r{print $2,$3}' <<<"$all") || { missing+="$name $want"$'\n'; continue; }
    [[ "$type" == tag ]] || die "tag of $name is not annotated"
    got=$(gh api "repos/$repo/git/tags/$sha" -q '.object.type+" "+.object.sha') || die "cannot read tag of $name"
    [[ "$got" == "commit $want" ]] || die "tag of $name points to $got, expected $want"
    echo "ok vps-archive-$day-$name -> $want"
  done <<<"$list"
}
verify
[[ -n "$missing" ]] || { echo 'ALL 6 TAGS CORRECT'; exit 0; }
[[ "$mode" == create ]] || { printf 'missing:\n%s' "$missing"; exit 3; }
while read -r name want; do
  [[ -n "$name" ]] || continue
  tag=vps-archive-$day-$name
  sha=$(gh api -X POST "repos/$repo/git/tags" -f tag="$tag" -f message="Archive before the VPS migration, branch archive/$day/$name" -f object="$want" -f type=commit -q .sha) || die "create $tag"
  gh api -X POST "repos/$repo/git/refs" -f ref="refs/tags/$tag" -f sha="$sha" -q .ref || die "publish $tag"
done <<<"$missing"
for i in 1 2 3 4 5; do verify; [[ -n "$missing" ]] || { echo 'ALL 6 TAGS CORRECT'; exit 0; }; sleep 3; done
die 'tags are not visible after creation'
