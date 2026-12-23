#!/usr/bin/env bash
# F01-02 and F01-03: source.sh <backup image>
. "$(dirname "$0")/common.sh"; . tests/backup/archive_common.sh
arch crypto_ai /w/arch | grep -q '^OK crypto_ai'; set=$(run src bash -c 'ls -d /w/arch/crypto_ai-*')
echo '== Source archive: owners, privileges, RLS, policies (F01-02)'
secret=$(sql src "select string_agg(digest,'|') from crypto_b2.access_guard")
inv=$(run src age -d -i /w/key "$set/inventory.txt.age")
[[ -n "$secret" && -z "$(grep -E "$secret|SCRAM|synthetic-secret|00000000-0000" <<<"$inv" || true)" ]]; grep -q '^setting authenticated app.token$' <<<"$inv"; pass 'the inventory holds the name of a setting but no secret value'
for k in 'role anon' 'extension plpgsql' 'owner table crypto_b5.paper_positions' 'grant function public.crypto_b7_report' 'rls crypto_b7.reader enabled=t' 'policy crypto_b7.reader own_reader' 'trigger crypto_' 'default ' 'member '; do grep -q "^$k" <<<"$inv" || { echo "FAIL: no $k"; exit 1; }; done; pass 'the inventory holds every kind of fact'
src_check() { run dst backup/source_restore.sh "$@" /w/key; }
fresh b8_test; src_check crypto_ai "$set" | tee /dev/stderr | grep -q 'match=yes'; pass 'source of the current project: data, owners, privileges and code restored'
fresh b8_test; edit "$set" e1 inventory.txt 's/^\(grant function public.crypto_b7_report.*\) authenticated=/\1 anon=/'
expect INVENTORY_DIFFERS 'one different privilege' src_check crypto_ai /w/e1
fresh b8_test; edit "$set" e2 inventory.txt '/^rls crypto_b5.paper_positions /d;s/^end .*/end '"$(($(wc -l <<<"$inv")-2))/"
expect INVENTORY_INCOMPLETE 'missing RLS of one table' src_check crypto_ai /w/e2
edit "$set" e3 inventory.txt '/^policy /d'
expect INVENTORY_INCOMPLETE 'cut inventory' src_check crypto_ai /w/e3
edit "$set" e4 inventory.txt '/^policy /d;s/^end .*/end '"$(($(wc -l <<<"$inv")-1-$(grep -c '^policy ' <<<"$inv")))/"
expect INVENTORY_DIFFERS 'missing policy with a corrected length' src_check crypto_ai /w/e4
run src bash -c "cp -r $set /w/e5; cd /w/e5; rm inventory.txt.age; sha256sum *.age > SHA256SUMS"
fresh b8_test; expect MISSING_inventory 'archive without inventory' src_check crypto_ai /w/e5
DB=legacy; export DB; prepare old; arch legacy /w/old | grep -q '^OK legacy'; old=$(run src bash -c 'ls -d /w/old/legacy-*')
[[ "$(run src bash -c "ls $old | LC_ALL=C sort | tr '\n' ' '")" == 'SHA256SUMS inventory.txt.age manifest.txt.age source.dump.age ' ]]; pass 'old project: archive without a portable copy'
fresh legacy; src_check legacy "$old" | tee /dev/stderr | grep -q 'match=yes'; pass 'old project: restored and equal'
edit "$old" o1 inventory.txt 's/^\(grant table public.signals anon=\)SELECT/\1INSERT/'
fresh legacy; expect INVENTORY_DIFFERS 'old project: one different privilege' src_check legacy /w/o1
edit "$old" o2 manifest.txt 's/^\(table public.signals rows=\)2/\13/'
fresh legacy; expect MANIFEST_DIFFERS 'old project: one row difference' src_check legacy /w/o2
unset DB

echo '== Output directory (F01-03), in the unmodified image'
run src bash -c '! command -v git' >/dev/null; pass 'the image has no git'
mkdir -p "$work/co/.git" "$work/co/in/deep" "$work/wt/in" "$work/bare/objects" "$work/bare/refs" "$work/plain"; echo 'gitdir: /x' > "$work/wt/.git"; touch "$work/bare/HEAD"; ln -s "$work/co/in" "$work/hostlink"; ln -s /w/co/in "$work/link"; ln -s /w/nowhere "$work/dangling"; chmod -R 0777 "$work"/{co,wt,bare,plain}
good=$token
for d in co/in co/in/deep wt/in bare link; do expect OUTPUT_INSIDE_GIT "container: $d" arch crypto_ai "/w/$d"; done
for d in nothing nothing/deeper dangling; do expect OUTPUT_NOT_A_DIRECTORY "container: $d" arch crypto_ai "/w/$d"; done
expect OUTPUT_NOT_VERIFIED_ON_HOST 'container: directory that the host did not check' arch crypto_ai /w/plain
TOKEN=$good expect OUTPUT_NOT_VERIFIED_ON_HOST 'container: only the inside of a checkout is mounted' docker run --rm --network $p -v "$work/co/in:/out" -v "$work/key.pub:/k:ro" -e AGE_RECIPIENTS=/k -e ANY_MINUTE=1 -e ARCHIVE_DIR_TOKEN="$good" "$img" /opt/backup/source_archive.sh crypto_ai /out
for d in co/in co/in/deep wt/in bare hostlink co/new; do expect OUTPUT_INSIDE_GIT "host: $d" backup/host_check.sh "$work/$d"; done
[[ ! -e "$work/co/new" && -z "$(find "$work/co" "$work/wt" "$work/bare" "$work/plain" -name '.crypto-ai-archive' -o -name 'crypto_ai-*')" ]]; pass 'a refused path is left as it was'
expect OUTPUT_PARENT_MISSING 'host: missing parent' backup/host_check.sh "$work/nothing/deeper"
expect OUTPUT_INSIDE_GIT 'host: this checkout' backup/host_check.sh "$PWD/archives"
prepare arch2; touch -d '2 days ago' "$work/arch2/.crypto-ai-archive"; expect OUTPUT_NOT_VERIFIED_ON_HOST 'container: old host check' arch crypto_ai /w/arch2
prepare arch2
RCPT=/w/key expect PRIVATE_KEY_AS_RECIPIENT 'private key as recipient' arch crypto_ai /w/arch2
DB=nope expect DB_CONNECT 'database missing' arch crypto_ai /w/arch2
sql src 'alter table cron.job rename to job2'; expect 'relation "cron.job"\|CSV_cron.job' 'incomplete source' arch crypto_ai /w/arch2; sql src 'alter table cron.job2 rename to job'
[[ "$(ls -A "$work/arch2")" == .crypto-ai-archive ]]; pass 'a failed archive leaves nothing behind'
echo "ALL PASS $n"
