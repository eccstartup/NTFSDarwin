#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-nfs.sh
scripts/build-preview.sh
stage="$(mktemp -d "$PWD/build/.nfs-app.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/NTFS-Darwin.app"
ditto build/Preview/NTFS-Darwin.app "$app"
plutil -replace CFBundleIdentifier -string io.github.eccstartup.NTFSDarwin "$app/Contents/Info.plist"

resources="$app/Contents/Resources"
cp NFS/NTFS-Darwin.command build/NFS/ntfsdarwin-nfs "$resources/"
cp build/NFS/*-LICENSE.txt build/NFS/*-NOTICE.txt build/NFS/*-COPYING.txt "$resources/"
codesign --force --sign - "$resources/ntfsdarwin-nfs"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
if [[ -e "$app/Contents/Extensions" ]]; then
    echo "The NFS build must not contain an extension." >&2
    exit 1
fi

mkdir -p build/NFSApp
rm -rf build/NFSApp/NTFS-Darwin.app
mv "$app" build/NFSApp/
echo "$PWD/build/NFSApp/NTFS-Darwin.app"
