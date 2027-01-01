#!/bin/bash
set -euo pipefail
zip=${1:?Pass the Universal ZIP}
config="$(dirname "$0")/../Config/AppIdentity.xcconfig"
version=$(awk '$1 == "MARKETING_VERSION" { print $3 }' "$config")
bundle_id=$(awk '$1 == "PRODUCT_BUNDLE_IDENTIFIER" { print $3 }' "$config")
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$bundle_id" =~ ^[a-zA-Z0-9.-]+$ ||
      "${zip##*/}" != "CaretClip-$version-universal.zip" ]]; then
    echo "Expected a Universal ZIP matching Config/AppIdentity.xcconfig" >&2
    exit 1
fi
checksum=$(shasum -a 256 "$zip")
zip_sha=${checksum%% *}

cat <<CASK
cask "caretclip" do
  version "$version"
  sha256 "$zip_sha"

  url "https://github.com/superhuangzy/caretclip/releases/download/v#{version}/CaretClip-#{version}-universal.zip"
  name "CaretClip"
  desc "Clipboard history with a keyboard-driven panel and Pinyin search"
  homepage "https://github.com/superhuangzy/caretclip"

  depends_on macos: :sonoma

  app "CaretClip.app"

  uninstall quit: "$bundle_id"

  zap trash: [
    "~/Library/Application Support/$bundle_id",
    "~/Library/Caches/$bundle_id",
    "~/Library/Preferences/$bundle_id.plist",
  ]
CASK
if [[ "${SIGNING_MODE:-adhoc}" == adhoc ]]; then
    cat <<'CASK'

  caveats <<~EOS
    CaretClip uses an ad-hoc signature. On macOS 15 Sequoia, try opening the app first.
    If you trust this build, use System Settings > Privacy & Security > Open Anyway.
    After upgrading you may need to grant Accessibility access again.
  EOS
CASK
fi
echo 'end'
