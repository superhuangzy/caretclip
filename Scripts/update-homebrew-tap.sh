#!/bin/bash
set -euo pipefail
cask=${1:?Pass the verified Cask}
tap=${2:?Pass the homebrew-tap checkout}
version_of() {
    awk -F '"' '/^  version / { print $2 }' "$1"
}
version=$(version_of "$cask")
event_ref="${GITHUB_EVENT_NAME:-}:${GITHUB_REF:-}"
if [[ "${GITHUB_REPOSITORY:-}" != superhuangzy/caretclip || ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ||
      ( "$event_ref" != "push:refs/tags/v$version" && "$event_ref" != workflow_dispatch:refs/heads/master ) ]]; then
    echo "Tap updates require a matching release tag push or a manual sync from master" >&2
    exit 1
fi

# A rerun of an older release must not downgrade the tap.
if [[ -f "$tap/Casks/caretclip.rb" ]]; then
    current=$(version_of "$tap/Casks/caretclip.rb")
    if [[ "$(printf '%s\n' "$version" "$current" | sort -V | tail -1)" != "$version" ]]; then
        echo "Keeping newer CaretClip $current"
        exit 0
    fi
fi

origin=$(git -C "$tap" remote get-url --push --all origin)
if [[ "${origin%.git}" != https://github.com/superhuangzy/homebrew-tap &&
      "${origin%.git}" != git@github.com:superhuangzy/homebrew-tap ]]; then
    echo "Unexpected Homebrew tap push URL" >&2
    exit 1
fi
mkdir -p "$tap/Casks"
cp "$cask" "$tap/Casks/caretclip.rb"
git -C "$tap" add -- Casks/caretclip.rb
if git -C "$tap" diff --cached --quiet -- Casks/caretclip.rb; then
    exit 0
fi
git -C "$tap" -c user.name='github-actions[bot]' \
    -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
    commit -m "Update CaretClip to $version" -- Casks/caretclip.rb
git -C "$tap" push origin HEAD
