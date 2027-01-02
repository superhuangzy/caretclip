# CaretClip

[简体中文](README.zh-CN.md)

CaretClip keeps clipboard history on your Mac. Press **⇧⌘V** to open the Quick Panel near the text cursor, search by text, source app or Pinyin, and paste into the app you were using. It runs in the menu bar on **macOS 14 Sonoma or later**, on Apple silicon and Intel.

<p align="center">
  <img src="docs/screenshots/quick-panel-en.png" width="748" alt="Quick Panel with a pinned travel note, recent Clips and a side preview of the selected sailboat illustration">
</p>

Copy text, rich text, images or files. Type `zsyh` or `zhaoshangyinhang` to find `招商银行`. Separate search terms with spaces to match them in any order.

<details>
  <summary>See a Pinyin search example</summary>
  <p align="center">
    <img src="docs/screenshots/pinyin-en.png" width="392" alt="The Pinyin initials zsyh match four Clips containing 招商银行 in the Quick Panel">
  </p>
</details>

| Key | Action |
| --- | --- |
| ↑ / ↓ or Tab | Select a Clip or cycle through filters |
| ⌘↑ / ⌘↓ or Home / End | Jump to the first or last Clip |
| Space with an empty search | Tap to toggle preview, hold to peek |
| Enter / ⇧Enter | Paste as copied or as plain text. For files, ⇧Enter inserts the original paths |
| ⌘C | Copy the selected Clip, or selected text if highlighted |
| ⌥P / ⌥⌫ | Pin, unpin, or delete the selected Clip (pinned Clips ask for confirmation) |
| Esc | Cancel composition or a pending deletion, close the preview, clear the search, then dismiss the panel |

## Planned for v1.1

- **Filter by app.** Try `app:safari invoice`, choose a source from the menu, or click the app name in the footer. Press **⌥A** to filter by the app you were using when you opened the panel. Press it again to clear that filter.
- **Jump to a match.** Results highlight matching text, Pinyin, paths and app names. Press **⌘Y** while searching to preview the first match, then **⌘G** or **⇧⌘G** to move forward or back.
- **Read screenshots.** Choose **Images** for larger thumbnails. Tall screenshots open at the top. Double-click, use the zoom buttons, press **⌘= / ⌘- / ⌘0**, or hold **⌘** while scrolling. Drag to pan. Pinch gestures stay with the active app.

With a source selected, **Esc** clears the search text before it clears the source. **⌫** in an empty search field removes the source. Closing the panel resets both filters. You can change **⌥A** in **Settings → Behavior & Shortcuts**. [v1.1.0 release notes draft](docs/releases/v1.1.0.md)

## Install

**DMG** — Download `CaretClip-<version>-universal.dmg` and `SHA256SUMS.txt` from the same release. Run `shasum -a 256` on the DMG and compare its digest with the matching line. Drag CaretClip to Applications, eject the disk image and open the installed app. [GitHub Releases](https://github.com/superhuangzy/caretclip/releases/latest)

**Homebrew** — Install from the project’s [tap](https://github.com/superhuangzy/homebrew-tap).

```sh
brew install --cask superhuangzy/tap/caretclip
```

### First launch on macOS 15 Sequoia

The initial release is ad-hoc signed and lacks Apple notarization. If macOS blocks the first launch, confirm you trust the download, then go to **System Settings → Privacy & Security → Open Anyway** for CaretClip and confirm **Open**. [Apple’s instructions](https://support.apple.com/en-us/102445)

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
