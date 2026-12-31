#!/bin/bash
set -euo pipefail

source_app=${1:?Pass the archived CaretClip.app}
output=${2:?Pass the release directory}
mode=${SIGNING_MODE:-adhoc}
case "$mode" in
    adhoc) sign=(--force --sign -) ;;
    identity)
        if [[ "${SIGNING_IDENTITY:-}" != "Developer ID Application: "?* ]]; then
            echo "Set SIGNING_IDENTITY to a Developer ID Application certificate name" >&2
            exit 1
        fi
        : "${NOTARY_PROFILE:?Set NOTARY_PROFILE to the notarytool keychain profile}"
        sign=(--force --sign "$SIGNING_IDENTITY" --timestamp --options runtime)
        ;;
    *) echo "SIGNING_MODE must be adhoc or identity" >&2; exit 1 ;;
esac

notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$2"
    xcrun stapler validate "$2"
}

plist="$source_app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
bundle_id=$(plutil -extract CFBundleIdentifier raw "$plist")
config="$(dirname "$0")/../Config/AppIdentity.xcconfig"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$bundle_id" =~ ^[a-zA-Z0-9.-]+$ ]] ||
    ! grep -Fxq "MARKETING_VERSION = $version" "$config" ||
    ! grep -Fxq "PRODUCT_BUNDLE_IDENTIFIER = $bundle_id" "$config"; then
    echo "Expected the release version and bundle identifier from $config" >&2
    exit 1
fi

architectures=$(lipo -archs "$source_app/Contents/MacOS/CaretClip")
case "$architectures" in
    "arm64 x86_64"|"x86_64 arm64") echo "Universal CaretClip: $architectures" ;;
    *) echo "Expected arm64 and x86_64, found $architectures" >&2; exit 1 ;;
esac

mkdir -p "$output"
stage=$(mktemp -d "$output/.stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/image/CaretClip.app"
ditto "$source_app" "$app"

# Nested bundles can themselves contain libraries. Sign in post-order.
find "$app/Contents" -depth \( \
    -type d \( -name '*.framework' -o -name '*.bundle' -o -name '*.app' -o -name '*.appex' -o -name '*.xpc' \) -o \
    -type f \( -name '*.dylib' -o -name '*.so' \) \
\) -print0 > "$stage/components"
while IFS= read -r -d '' component; do
    codesign "${sign[@]}" "$component"
    codesign --verify --strict --all-architectures "$component"
done < "$stage/components"
codesign "${sign[@]}" --entitlements "$(dirname "$0")/../App/CaretClip.entitlements" "$app"
codesign --verify --strict --all-architectures "$app"

name="CaretClip-$version-universal"
if [[ "$mode" == identity ]]; then
    # Staple the app before building both final archives for offline installation.
    ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/notarize.zip"
    notarize "$stage/notarize.zip" "$app"
    spctl --assess --type execute "$app"
fi
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$name.zip"
ln -s /Applications "$stage/image/Applications"
hdiutil create -volname CaretClip -srcfolder "$stage/image" -format UDZO "$stage/$name.dmg"
if [[ "$mode" == identity ]]; then
    codesign --force --timestamp --sign "$SIGNING_IDENTITY" "$stage/$name.dmg"
    notarize "$stage/$name.dmg" "$stage/$name.dmg"
    spctl --assess --type open --context context:primary-signature "$stage/$name.dmg"
fi
(
    cd "$stage"
    shasum -a 256 "$name.dmg" "$name.zip" > SHA256SUMS.txt
)

"$(dirname "$0")/render-cask.sh" "$stage/$name.zip" > "$stage/caretclip.rb"
mkdir -p "$output/Casks"
mv "$stage/caretclip.rb" "$output/Casks/"
mv "$stage/$name.zip" "$stage/$name.dmg" "$stage/SHA256SUMS.txt" "$output/"
