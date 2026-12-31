#!/bin/bash
set -euo pipefail
cd "${1:?Pass the release directory}"

shasum -a 256 -c SHA256SUMS.txt
stage=$(mktemp -d)
mount="$stage/mount"
cleanup() {
    if [[ -n "${mounted:-}" ]]; then
        hdiutil detach "$mount" || exit 1
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
ditto -x -k CaretClip-*-universal.zip "$stage"
app="$stage/CaretClip.app"
codesign --verify --strict --all-architectures "$app"
lipo "$app/Contents/MacOS/CaretClip" -verify_arch arm64 x86_64

version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
name="CaretClip-$version-universal"
cask=Casks/caretclip.rb
ruby -c "$cask"
grep -Fq "version \"$version\"" "$cask"
checksum=$(shasum -a 256 "$name.zip")
grep -Fq "sha256 \"${checksum%% *}\"" "$cask"

[[ "$(hdiutil imageinfo -plist "$name.dmg" | plutil -extract Format raw -)" == UDZO ]]
hdiutil verify -quiet "$name.dmg"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$name.dmg"
mounted=yes
[[ "$(readlink "$mount/Applications")" == /Applications ]]
codesign --verify --strict --all-architectures "$mount/CaretClip.app"
cmp "$app/Contents/MacOS/CaretClip" "$mount/CaretClip.app/Contents/MacOS/CaretClip"
