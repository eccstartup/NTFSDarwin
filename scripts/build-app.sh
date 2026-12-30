#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
    "") sign_extension=1 ;;
    --unsigned) sign_extension=0 ;;
    *) echo "Usage: $0 [--unsigned]" >&2; exit 2 ;;
esac

app_id="${APP_BUNDLE_ID:-io.github.eccstartup.NTFSDarwin}"
extension_id="$app_id.NTFSExtension"
if [[ ! "$app_id" =~ ^[A-Za-z0-9.-]+$ ]]; then
    echo "Invalid APP_BUNDLE_ID." >&2
    exit 2
fi

prefix="$PWD/ThirdParty/ntfs-3g"
include="$prefix/include"
target=arm64-apple-macosx26.0
if [[ ! -f "$prefix/lib/libntfs-3g.a" ]]; then
    echo "Run scripts/build-libntfs3g.sh first." >&2
    exit 1
fi
if [[ "$sign_extension" == 1 ]]; then
    : "${SIGN_IDENTITY:?Set SIGN_IDENTITY to your Apple Development identity}"
    : "${EXTENSION_PROFILE:?Set EXTENSION_PROFILE to the extension provisioning profile}"
fi

mkdir -p build/module-cache
stage="$(mktemp -d "$PWD/build/.app-stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/NTFS-Darwin.app"
extension="$app/Contents/Extensions/NTFSExtension.appex"
mkdir -p "$app/Contents/MacOS" "$extension/Contents/MacOS"
mkdir -p "$app/Contents/Resources"
cp App/Resources/AppIcon.icns "$app/Contents/Resources/"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
swift_flags=(-swift-version 6 -parse-as-library -target "$target" -sdk "$sdk"
    -module-cache-path "$PWD/build/module-cache")

render_info_plist() {
    local source="$1" destination="$2" executable="$3" bundle_id="$4" package_type="$5"
    sed -e "s/\$(EXECUTABLE_NAME)/$executable/g" \
        -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$bundle_id/g" \
        -e "s/\$(PRODUCT_NAME)/$executable/g" \
        -e "s/\$(PRODUCT_BUNDLE_PACKAGE_TYPE)/$package_type/g" \
        -e 's/$(MARKETING_VERSION)/0.1.0/g' -e 's/$(CURRENT_PROJECT_VERSION)/1/g' \
        -e 's/$(MACOSX_DEPLOYMENT_TARGET)/26.0/g' "$source" > "$destination"
    plutil -lint "$destination"
}

render_info_plist App/Info.plist "$app/Contents/Info.plist" NTFSDarwin "$app_id" APPL
render_info_plist NTFSExtension/Info.plist "$extension/Contents/Info.plist" \
    NTFSExtension "$extension_id" 'XPC!'

if [[ "$sign_extension" == 1 ]]; then
    security cms -D -i "$EXTENSION_PROFILE" > "$stage/profile.plist"
    profile_id="$(plutil -extract 'Entitlements.com\.apple\.application-identifier' raw -o - "$stage/profile.plist" 2>/dev/null || true)"
    allowed="$(plutil -extract 'Entitlements.com\.apple\.developer\.fskit\.fsmodule' raw -o - "$stage/profile.plist" 2>/dev/null || true)"
    if [[ "${profile_id#*.}" != "$extension_id" || "$allowed" != true ]]; then
        echo "The profile must authorize FSKit Module for $extension_id." >&2
        exit 1
    fi
    cp NTFSExtension/NTFSExtension.entitlements "$stage/extension.entitlements"
    /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $profile_id" \
        "$stage/extension.entitlements"
fi

xcrun clang -target "$target" -isysroot "$sdk" -c App/AuthorizationBridge.c -o "$stage/AuthorizationBridge.o"
xcrun swiftc "${swift_flags[@]}" -import-objc-header App/AuthorizationBridge.h \
    App/*.swift "$stage/AuthorizationBridge.o" -o "$app/Contents/MacOS/NTFSDarwin"

objects=()
for source in NTFSExtension/Bridge/*.c; do
    object="$stage/$(basename "$source" .c).o"
    xcrun clang -target "$target" -isysroot "$sdk" -DHAVE_CONFIG_H=1 \
        -I"$include" -I"$include/ntfs-3g" -c "$source" -o "$object"
    objects+=("$object")
done
xcrun swiftc "${swift_flags[@]}" \
    -import-objc-header NTFSExtension/NTFSExtension-Bridging-Header.h \
    -Xcc -DHAVE_CONFIG_H=1 -I "$include" -I "$include/ntfs-3g" \
    NTFSExtension/*.swift "${objects[@]}" -L "$prefix/lib" -lmkntfs -lntfs-3g \
    -o "$extension/Contents/MacOS/NTFSExtension"

if [[ "$sign_extension" == 1 ]]; then
    cp "$EXTENSION_PROFILE" "$extension/Contents/embedded.provisionprofile"
    codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp=none \
        --entitlements "$stage/extension.entitlements" "$extension"
    codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp=none "$app"
    destination="$PWD/build/Signed"
else
    codesign --force --sign - "$extension"
    codesign --force --sign - "$app"
    destination="$PWD/build/Unsigned"
fi

codesign --verify --strict --deep "$app"
mkdir -p "$destination"
# Replace the previous build without merging bundle contents.
rm -rf "$destination/NTFS-Darwin.app"
mv "$app" "$destination/"
echo "$destination/NTFS-Darwin.app"
