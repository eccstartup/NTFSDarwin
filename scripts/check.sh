#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
prefix="$root/ThirdParty/ntfs-3g"
include="$prefix/include"
out="$root/build/extension"
target=arm64-apple-macosx26.0
if [[ ! -f "$prefix/lib/libntfs-3g.a" ]]; then
    echo "Run scripts/build-libntfs3g.sh first." >&2
    exit 1
fi

mkdir -p "$out" build/module-cache
objects=()
for source in NTFSExtension/Bridge/*.c; do
    object="$out/$(basename "$source" .c).o"
    xcrun clang -target "$target" -DHAVE_CONFIG_H=1 -I"$include" \
        -I"$include/ntfs-3g" -c "$source" -o "$object"
    objects+=("$object")
done
xcrun swiftc -swift-version 6 -parse-as-library -target "$target" \
    -sdk "$(xcrun --show-sdk-path)" -module-cache-path build/module-cache \
    -import-objc-header NTFSExtension/NTFSExtension-Bridging-Header.h \
    -Xcc -DHAVE_CONFIG_H=1 -I "$include" -I "$include/ntfs-3g" \
    NTFSExtension/*.swift "${objects[@]}" -L "$prefix/lib" -lmkntfs -lntfs-3g \
    -o "$out/NTFSExtension"

make -C Tests/bridge \
    NTFS3G_SRC="$root/build/ntfs-3g/src/ntfs-3g_ntfsprogs-2022.10.3" \
    NTFS3G_BUILD="$root/build/ntfs-3g/build-arm64" NTFS3G_PREFIX="$prefix" check
