# CaretClip

[简体中文](README.zh-CN.md)

CaretClip keeps clipboard history on your Mac. Press **⇧⌘V** to open the Quick Panel near the text cursor, search by text, source app or Pinyin, and paste into the app you were using. It runs in the menu bar on **macOS 14 Sonoma or later**, on Apple silicon and Intel.

<p align="center">
  <img src="docs/screenshots/quick-panel-en.png" width="748" alt="Quick Panel with the source filter beside the result count, a pinned travel note and a sailboat illustration previewed at 61% zoom">
</p>

Copy text, rich text, images or files. Type `zsyh` or `zhaoshangyinhang` to find `招商银行`. Separate search terms with spaces to match them in any order.

<details>
  <summary>See a Pinyin search example</summary>
  <p align="center">
    <img src="docs/screenshots/pinyin-en.png" width="392" alt="Searching for the Pinyin initials zsyh highlights 招商银行 in four Clips. The footer shows ⌘Y for preview.">
  </p>
</details>

| Key | Action |
| --- | --- |
| ↑ / ↓ or ⌃P / ⌃N | Select the previous or next Clip |
| ⌘↑ / ⌘↓ or Home / End | Jump to the first or last Clip |
| Tab / ⇧Tab | Cycle forward or backward through All, Text, Images, Files and Pinned |
| ⌥A | Toggle the source filter for the app you were using when the panel opened |
| ⌘Y | Toggle the side preview, even while searching |
| Space with an empty search | Tap to toggle preview, hold to peek |
| ⌘G / ⇧⌘G | Jump to the next or previous match in a text or file preview |
| ⌥↑ / ⌥↓ or Page Up / Page Down | Scroll the preview by a step or a page |
| ⌘= or ⇧⌘= / ⌘- / ⌘0 | Zoom in, zoom out or switch between Fit and detail in an image preview |
| Enter / ⇧Enter | Paste as copied or as plain text. For files, ⇧Enter inserts the original paths |
| ⌘1–9 / ⇧⌘1–9 | Use the numbered Clip as copied or as plain text |
| ⌘Enter | Paste once when the default action is Copy Only |
| ⌘C | Copy selected text in the search field or preview, otherwise copy the selected Clip |
| ⌥P / ⌥⌫ | Pin, unpin, or delete the selected Clip (pinned Clips ask for confirmation) |
| ⌘, | Open Settings |
| ⌫ with an empty search | Remove the source chip |
| Esc | Step back one layer at a time through text composition or the character picker, deletion confirmation, preview, search text, source chip and panel |

## Filter by app

Try `app:safari invoice`, `app:"Visual Studio Code" error` or `app:unknown`. A name, Pinyin, initials or part of a bundle identifier can match several apps. The last `app:` wins. To pick one app, open **Filter by Source** beside the result count, click the selected Clip’s app name in the footer, or press **⌥A**. Duplicate Clips keep their first source.

Picking a source replaces typed `app:` filters and keeps the other words. Typing a new, nonempty `app:` value replaces the chip. Choose **All Sources** to clear the source. You can combine a source with a category. Closing the panel resets the search and both filters.

With the default shortcut, hold **⇧⌘** and press **V** repeatedly to cycle through Clips. Release the modifiers to paste. Changing the search or a filter while cycling cancels that paste.

## Preview a match or screenshot

Results highlight text, Pinyin matches, paths and app names. Long Clips show the surrounding text. Press **⌘Y** to open a locked preview at the first match. It follows the selection. **⌘G** and **⇧⌘G** wrap through up to 1,000 matches. Space inserts a space whenever the field contains text, even just `app:`. To turn off hover previews, choose **Settings → Behavior & Shortcuts → Side Preview → Keyboard Only (Space / ⌘Y)**.

Choose **Images** for wider thumbnails. Long screenshots open at the top, fitted to the width. Scroll or drag to pan. Use the toolbar, keyboard or **⌘** with a scroll wheel or two-finger scroll to zoom up to 400%. Double-click, click the percentage or press **⌘0** to switch between Fit and 100% (200% when Fit is already near 100%). Trackpad pinch and smart zoom stay with the active app.

## Install

**DMG** — Download `CaretClip-<version>-universal.dmg` and `SHA256SUMS.txt` from the same release. Run `shasum -a 256` on the DMG and compare its digest with the matching line. Drag CaretClip to Applications, eject the disk image and open the installed app. [GitHub Releases](https://github.com/superhuangzy/caretclip/releases/latest)

**Homebrew** — Install from the project’s [tap](https://github.com/superhuangzy/homebrew-tap).

```sh
brew install --cask superhuangzy/tap/caretclip
```

### First launch on macOS 15 Sequoia

CaretClip uses an ad-hoc signature and lacks Apple notarization. If macOS blocks the first launch, confirm you trust the download, then go to **System Settings → Privacy & Security → Open Anyway** for CaretClip and confirm **Open**. [Apple’s instructions](https://support.apple.com/en-us/102445)

### Upgrading from v1.0.x

Your history, pins and global shortcuts carry over, including shortcuts you cleared. An existing global shortcut can still take precedence over **⌥A**, **⌘Y** or **⌘G**. To resolve a conflict, change the binding in **Settings → Behavior & Shortcuts**. Under **Panel Shortcuts**, record, clear or reset **Filter to Current App**. It works only while the panel is open. CaretClip checks for conflicts when you set or reset a shortcut and keeps the previous binding if the new one conflicts. [v1.1.0 release notes](docs/releases/v1.1.0.md)

To update, replace the app from a new DMG or run `brew upgrade --cask superhuangzy/tap/caretclip`. A new local signature can invalidate Accessibility access. If auto-paste stops working, use **CaretClip → Settings → General → Reset & Open System Settings**, enable CaretClip again under Accessibility, then choose **Restart Now** if prompted.

## Permissions and privacy

- **Accessibility is optional.** It enables cursor positioning and auto-paste. With it off, the hotkey opens the panel near the pointer. Choose a Clip and press ⌘V in the destination app. Reusing a Clip makes it the current clipboard contents.
- **Clipboard access is separate.** On macOS 15.4 or later, if recording is blocked, allow CaretClip under **System Settings → Privacy & Security → Paste from Other Apps**. Existing history stays searchable. Copies made during a denial or pause stay out of history.
- **History stays local, in plaintext.** The app runs outside the App Sandbox. It keeps text, images and file paths in `~/Library/Application Support/io.github.superhuangzy.caretclip/` and thumbnails in `~/Library/Caches/io.github.superhuangzy.caretclip/`. Both directories are excluded from Time Machine. File Clips reference the original files.
- **Control what gets saved.** CaretClip skips concealed, transient and remote clipboard entries, and excludes common password apps by default. Adjust exclusions in **Settings → Privacy**. Browser password extensions, the macOS 15 Passwords menu and the macOS 14 password pane can omit privacy markers or source details. Prefer autofill, ⌥-click the menu bar icon to pause capture, or choose **Ignore Next Copy** before copying a secret.
- **Retention** defaults to 1,000 unpinned Clips and 1 GB, with no time limit. Pinned Clips survive automatic eviction and regular history clearing. Use **Settings → Storage** to change limits or erase all history including pins.
- **Updates** check GitHub Releases daily, starting at least 30 seconds after launch. The request carries the app version and excludes clipboard contents. Turn automatic checks off in **Settings → About & Diagnostics**.

<p align="center">
  <img src="docs/screenshots/storage-en.png" width="628" alt="Storage settings showing the 1,000-Clip limit, unlimited retention time, 1 GB disk budget and separate usage for pinned Clips">
</p>

## Develop without Xcode

On Apple silicon, install Command Line Tools with Swift 6.1.2. From the repository root, use SwiftPM’s default `.build` directory. The CLT build reads the pinned KeyboardShortcuts sources from `.build/checkouts` and uses its AppKit recorder. Keep `.build` in place while running the development app so SwiftPM can find its resource bundles.

```sh
swift build
swift test
./Scripts/package-dev-app.sh
open .build/CaretClip-Dev.app
swift run -c release CaretClipBench
```

CaretClip Dev uses a separate `.dev` bundle identifier, data directory and permission records. For a Universal dry run with Xcode 16.4 and XcodeGen, run `SIGNING_MODE=adhoc ./Scripts/release-archive.sh .build/release`. The release workflow’s manual run produces verified packages, a Cask and a benchmark report. [Release checklist](docs/qa/release-checklist.md) · [MIT license](LICENSE)
