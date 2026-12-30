#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app="${1:-$PWD/build/NFSApp/NTFS-Darwin.app}"
driver="$app/Contents/Resources/ntfsdarwin-nfs"
tools="$PWD/ThirdParty/ntfs-3g/bin"
[[ -x "$driver" && -x "$tools/mkntfs" && -x "$tools/ntfscat" ]]
[[ ! -e "$app/Contents/Extensions" ]]
test_dir="$(mktemp -d /private/tmp/ntfsdarwin-test.XXXXXX)"
point="$test_dir/mount"
image="$test_dir/test.img"
mkdir "$point"

mounted() { /sbin/mount | /usr/bin/awk -v path="$point" '$3 == path && $4 ~ /^\(nfs[,)]/ { found=1 } END { exit !found }'; }
cleanup() {
    if mounted; then /sbin/umount "$point" || return; fi
    rm -rf "$test_dir"
}
trap cleanup EXIT

/usr/sbin/mkfile -n 64m "$image"
"$tools/mkntfs" -F -Q -L NTFS-Darwin-Test "$image" > "$test_dir/mkntfs.log" 2>&1
OPENMACFUSE_TRANSPORT=unix OPENMACFUSE_LOG="$test_dir/server.log" "$driver" "$image" "$point" \
    -o rw,no_detach,norecover,windows_names,no_def_opts,silent,nosuid,nodev,noexec,openmacfuse_xattr=appledouble,openmacfuse_adclean=0,volname=NTFS-Darwin-Smoke \
    > "$test_dir/driver.log" 2>&1 &
driver_pid=$!
for ((attempt=0; attempt<180; attempt++)); do
    if mounted; then break; fi
    if ! kill -0 "$driver_pid" 2>/dev/null; then break; fi
    sleep 1
done
if ! mounted; then
    cat "$test_dir/driver.log" "$test_dir/server.log" >&2
    echo "NFS smoke mount failed." >&2
    exit 1
fi
/sbin/mount | /usr/bin/awk -v path="$point" '
    $3 == path && $1 ~ /^<.*\/openmacfuse\.[[:alnum:]]+\/s>:\/NTFS-Darwin-Smoke$/ && $0 !~ /read-only/ {
        print
        found=1
    }
    END { exit !found }
'
printf 'NTFS-Darwin data and metadata smoke test\n' > "$test_dir/original.txt"
/usr/bin/ditto "$test_dir/original.txt" "$point/written.txt"
/bin/mv "$point/written.txt" "$point/renamed.txt"
/usr/bin/ditto "$point/renamed.txt" "$test_dir/readback.txt"
/usr/bin/cmp "$test_dir/original.txt" "$test_dir/readback.txt"
/sbin/umount "$point"
wait "$driver_pid"
"$tools/ntfscat" "$image" /renamed.txt > "$test_dir/persisted.txt"
/usr/bin/cmp "$test_dir/original.txt" "$test_dir/persisted.txt"
echo "Local NFS write, rename, readback and NTFS persistence passed."
