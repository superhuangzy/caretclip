#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:?Pass the release directory}

./Scripts/generate-icons.sh
git diff --exit-code -- App/Icons App/Assets.xcassets Sources/CaretClipApp/Resources/StatusIcons

xcodegen generate --spec App/project.yml
archive="$PWD/.build/CaretClip.xcarchive"
xcodebuild archive -project App/CaretClip.xcodeproj -scheme CaretClip \
    -configuration Release -destination 'generic/platform=macOS' \
    -archivePath "$archive" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=NO ARCHS="arm64 x86_64"

./Scripts/release-package.sh "$archive/Products/Applications/CaretClip.app" "$output"
./Scripts/verify-release.sh "$output"
