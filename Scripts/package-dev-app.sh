#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

setting() {
    awk -v key="$1" '$1 == key && $2 == "=" && NF == 3 { print $3; count++ }
        END { exit count != 1 }' Config/AppIdentity.xcconfig
}

product=$(setting PRODUCT_NAME)
bundle_id=$(setting PRODUCT_BUNDLE_IDENTIFIER)
suffix=$(setting DEV_BUNDLE_SUFFIX)
version=$(setting MARKETING_VERSION)
build=$(setting CURRENT_PROJECT_VERSION)
minimum=$(setting MACOSX_DEPLOYMENT_TARGET)
[[ "$product" =~ ^[A-Za-z][A-Za-z0-9]*$ ]]

swift build "$@" --arch arm64 --product CaretClipDev
bin=$(swift build "$@" --arch arm64 --show-bin-path)
stage=$(mktemp -d .build/dev.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
app="$stage/$product-Dev.app"
resources="$app/Contents/Resources"
plist="$app/Contents/Info.plist"

mkdir -p "$app/Contents/MacOS" "$resources"
cp "$bin/CaretClipDev" "$app/Contents/MacOS/"
cp App/Info.plist "$plist"
plutil -replace CFBundleExecutable -string CaretClipDev "$plist"
plutil -replace CFBundleName -string "$product Dev" "$plist"
plutil -replace CFBundleDisplayName -string "$product Dev" "$plist"
plutil -replace CFBundleIdentifier -string "$bundle_id$suffix" "$plist"
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "$build" "$plist"
plutil -replace LSMinimumSystemVersion -string "$minimum" "$plist"
swift Scripts/GenerateIcons.swift "$stage/AppIcon-Dev.iconset"
iconutil --convert icns "$stage/AppIcon-Dev.iconset" --output "$resources/AppIcon-Dev.icns"
plutil -insert CFBundleIconFile -string AppIcon-Dev.icns "$plist"

for bundle in "$bin"/*.bundle; do
    cp -R "$bundle" "$resources/"
    codesign --force --sign - "$resources/${bundle##*/}"
done
codesign --force --sign - --entitlements App/CaretClip.entitlements "$app"
codesign --verify --deep --strict "$app"

destination=".build/$product-Dev.app"
rm -rf "$destination"
mv "$app" "$destination"
echo "$PWD/$destination"
