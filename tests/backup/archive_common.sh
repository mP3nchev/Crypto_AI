# Shared by archive.sh and source.sh.
arch() { TOKEN=$token run src backup/source_archive.sh "$@"; } # arch <kind> <directory>
prepare() { mkdir -p "$work/$1"; chmod 0777 "$work/$1"; token=$(backup/host_check.sh "$work/$1" | sed 's/.*=//'); } # what the owner does on the host
state_of() { DB=$1 run dst pg_dump --no-sync | grep -vE '^\\(un)?restrict ' | sha256sum; }
edit() { # edit <set> <copy> <file> <sed script>: a consistent archive with one changed fact
  run src bash -c "rm -rf /w/$2; cp -r $1 /w/$2; cd /w/$2; age -d -i /w/key $3.age > p; sed '$4' p > q; ! cmp -s p q && age -R /w/key.pub -o m q; mv m $3.age; rm p q; sha256sum *.age > SHA256SUMS"; }
echo '== Source and portable archives (M0-03)'
prepare arch
