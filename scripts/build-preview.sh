#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app="build/Preview/NTFS-Darwin.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/module-cache
cp App/Resources/AppIcon.icns "$app/Contents/Resources/"
xcrun clang -target arm64-apple-macosx26.0 -isysroot "$(xcrun --show-sdk-path)" \
    -c App/AuthorizationBridge.c -o build/AuthorizationBridge.o
xcrun swiftc -swift-version 6 -parse-as-library -target arm64-apple-macosx26.0 \
    -sdk "$(xcrun --show-sdk-path)" -module-cache-path build/module-cache \
    -import-objc-header App/AuthorizationBridge.h \
    App/*.swift build/AuthorizationBridge.o -o "$app/Contents/MacOS/NTFSDarwin"
sed -e 's/$(EXECUTABLE_NAME)/NTFSDarwin/g' \
    -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/io.github.eccstartup.NTFSDarwin.preview/g' \
    -e 's/$(PRODUCT_NAME)/NTFSDarwin/g' -e 's/$(PRODUCT_BUNDLE_PACKAGE_TYPE)/APPL/g' \
    -e 's/$(MARKETING_VERSION)/0.1.0/g' -e 's/$(CURRENT_PROJECT_VERSION)/1/g' \
    -e 's/$(MACOSX_DEPLOYMENT_TARGET)/26.0/g' App/Info.plist > "$app/Contents/Info.plist"
codesign --force --sign - "$app"
echo "$app"
