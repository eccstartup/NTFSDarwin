#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
revision=f3176af45881fbdc3fcb4de81769096806188d07
upstream="$root/build/openmacfuse-src"
output="$root/build/NFS"
prefix="$root/ThirdParty/ntfs-3g"
source="$root/build/ntfs-3g/src/ntfs-3g_ntfsprogs-2022.10.3"

if [[ ! -f "$prefix/lib/libntfs-3g.a" || ! -f "$source/src/ntfs-3g.c" ]]; then
    echo "Run scripts/build-libntfs3g.sh first." >&2
    exit 1
fi
if [[ ! -d "$upstream/.git" ]]; then
    mkdir -p "$upstream"
    git -C "$upstream" init -q
fi
if ! git -C "$upstream" cat-file -e "$revision^{commit}" 2>/dev/null; then
    git -C "$upstream" fetch --depth 1 https://github.com/ntfstool/openmacfuse.git "$revision"
fi
git -C "$upstream" checkout -q --detach "$revision"
make -C "$upstream" -j 4 MINVER=26.0 ARCHFLAGS="-arch arm64" lib
mkdir -p "$output"

# Link patched objects before the archives so their originals are unused.
patch -s -o "$output/volume.c" "$source/libntfs-3g/volume.c" NFS/volume.patch
patch -s -o "$output/ntfs-3g.c" "$source/src/ntfs-3g.c" NFS/ntfs-3g.patch
patch -s -o "$output/fuse_lib.c" "$upstream/src/fuse_lib.c" NFS/openmacfuse-unix.patch
include="$prefix/include"
flags=(-target arm64-apple-macosx26.0 -DFUSE_USE_VERSION=26 -DHAVE_CONFIG_H
    -I"$include" -I"$include/ntfs-3g" -I"$upstream/include" -I"$source/src")
xcrun clang "${flags[@]}" -c "$output/volume.c" -o "$output/volume.o"
xcrun clang -target arm64-apple-macosx26.0 -std=c11 -D_DARWIN_C_SOURCE -O2 \
    -I"$upstream/include" -I"$upstream/src" -c "$output/fuse_lib.c" -o "$output/fuse_lib.o"
xcrun clang "${flags[@]}" "$output/ntfs-3g.c" "$source/src/ntfs-3g_common.c" \
    "$output/volume.o" "$output/fuse_lib.o" \
    "$upstream/build/libopenmacfuse.a" "$prefix/lib/libntfs-3g.a" \
    -framework CoreFoundation -framework IOKit -o "$output/ntfsdarwin-nfs"
cp "$upstream/LICENSE" "$output/OpenMacFUSE-LICENSE.txt"
cp "$upstream/NOTICE" "$output/OpenMacFUSE-NOTICE.txt"
cp "$prefix/COPYING" "$output/NTFS-3G-COPYING.txt"
