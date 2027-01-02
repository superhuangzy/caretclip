#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

fixtures=$(mktemp -d)
trap 'rm -rf "$fixtures"' EXIT
mkdir -p "$fixtures/Sources/CaretClipApp" "$fixtures/Tests"
source="$fixtures/Sources/CaretClipApp/QuickPanel.swift"

lint() {
    printf '%s\n' "$1" > "$source"
    swiftlint lint --config .swiftlint.yml --no-cache --strict --quiet "$source"
}

reject() {
    local output
    if output=$(lint "$2" 2>&1) || [[ "$output" != *"($1)"* ]]; then
        echo "Expected $1 for $2" >&2
        echo "$output" >&2
        exit 1
    fi
}

lint 'import Testing'
reject no_xctest 'import X''CTest'

lint 'logger.info("Ready")'
reject no_production_print 'print("plain")'
reject no_production_print 'debugPrint("plain")'
source="$fixtures/Tests/Example.swift" lint 'print("test output")'

lint 'logger.info("\(query, privacy: .private(mask: .hash)) \(count, privacy: .public)")'
reject no_public_clip_data 'logger.info("\(clip.payload, privacy: .public)")'
reject no_public_clip_data 'logger.error("\(fileURL.path, privacy: .public)")'
reject no_public_clip_data 'logger.debug("\(String(describing: searchTerm), privacy: .public)")'
lint 'logger.info("\(sourceName, privacy: .private) \(sourceShortcut, privacy: .public)")'
reject no_public_clip_data 'logger.info("\(sourceName, privacy: .public)")'
reject no_public_clip_data 'logger.info("\(sourceDisplayName, privacy: .public)")'
reject no_public_clip_data 'logger.info("\(source.panelName, privacy: .public)")'
reject no_public_clip_data 'logger.info("\(source.bundleID, privacy: .public)")'
reject no_public_clip_data 'logger.info("\(appName, privacy: .public)")'
reject no_public_clip_data 'logger.info("\(binding.carbonKeyCode, privacy: .public)")'

lint 'Button("Pin") {}.keyboardShortcut("p", modifiers: .option)'
reject no_panel_key_equivalent 'Button("Paste") {}.keyboardShortcut(.return)'
reject no_panel_key_equivalent 'Button("Close") {}.keyboardShortcut(.escape, modifiers: [])'

lint 'let layout = textView.textLayoutManager'
lint 'let diagnostic = ".layoutManager" // textView.layoutManager'
source="$fixtures/Tests/Example.swift" lint 'let layout = textView.layoutManager'
reject no_textkit1_layout_manager 'let layout = textView.layoutManager'
reject no_textkit1_layout_manager 'let layout = textView?.layoutManager'

lint '@MainActor
func layout() {
    let source = TISCopyCurrentKeyboardLayoutInputSource()
}'
reject tis_main_actor 'func layout() { TISCopyCurrentKeyboardLayoutInputSource() }'
reject tis_main_actor '@MainActor func layout() {
    Task.detached { TISCopyCurrentKeyboardLayoutInputSource() }
}'
