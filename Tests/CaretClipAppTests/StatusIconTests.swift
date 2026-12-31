import AppKit
@testable import CaretClipApp
import CaretClipCore
import Testing

@Test func captureStateSelectsOnlyItsOwnStatusImage() {
    #expect(StatusIcon(.active) == .active)
    #expect(StatusIcon(.paused(.manual)) == .paused)
    #expect(StatusIcon(.paused(.timed(until: TestClock().now))) == .paused)
    #expect(StatusIcon(.paused(.ignoreNextCopy)) == .ignoreNextCopy)
    #expect(StatusIcon(.accessDenied) == .accessDenied)
}

@MainActor
@Test func statusMenuCollapsesPausesAndKeepsHistoryAvailableWhenAccessIsDenied() {
    let now = TestClock().now
    func menu(_ capture: CaptureState) -> NSMenu {
        StatusMenu(preferences: AppPreferences(), capture: capture, access: .granted, updateVersion: nil, now: now)
    }
    let active = menu(.active)
    #expect(active.items.filter(\.isSeparatorItem).count == 3)
    #expect(active.items.first?.title.contains(L10n.string("menu.showHistory")) == true)
    #expect(active.item(withTitle: L10n.string("menu.pauseFor"))?.submenu?.items.map(\.title) == [
        L10n.string("menu.minutes", 5), L10n.string("menu.minutes", 15), L10n.string("menu.hour"),
    ])
    #expect(active.item(withTitle: L10n.string("menu.clearRecent"))?.submenu?.items.count == 3)
    #expect(active.item(withTitle: L10n.string("menu.settings"))?.keyEquivalent == ",")
    let paused = menu(.paused(.timed(until: now.addingTimeInterval(61))))
    #expect(paused.item(withTitle: L10n.string("menu.resumeTimed", 2)) != nil)
    #expect(paused.item(withTitle: L10n.string("menu.pauseFor")) == nil)
    let denied = menu(.accessDenied)
    #expect(denied.items.first?.title == L10n.string("menu.accessDenied"))
    #expect(denied.items.filter(\.isSeparatorItem).count == 4)
    #expect(denied.items.filter { !$0.isEnabled && !$0.isSeparatorItem }.map(\.title) == [
        L10n.string("menu.pause"), L10n.string("menu.pauseFor"), L10n.string("menu.ignoreNextCopy"),
    ])
}

@MainActor
@Test func releaseNoticeShowsOneVersionPrefixAndPreservesGrantPriority() {
    var preferences = AppPreferences()
    func notice() -> String? {
        StatusMenu(preferences: preferences, capture: .active, access: .pendingRestart,
                   updateVersion: "v1.3.0", now: TestClock().now).items.first?.title
    }
    #expect(notice() == L10n.string("menu.pendingRestart"))
    preferences.defaultPaste = .copyOnly
    #expect(notice() == L10n.string("menu.update", "1.3.0"))
}

@MainActor
@Test func mainMenuRoutesEditAndCloseCommandsThroughTheFirstResponder() {
    let commands = StatusMenu.mainMenu().items.compactMap(\.submenu).flatMap(\.items)
    for (key, action) in ["c": "copy:", "v": "paste:", "a": "selectAll:", "z": "undo:", "w": "performClose:"] {
        #expect(commands.contains {
            $0.target == nil && $0.action == NSSelectorFromString(action)
                && $0.keyEquivalent == key && $0.keyEquivalentModifierMask == .command
        })
    }
}

@MainActor
@Test func statusIconsDescribeCaptureState() throws {
    let chinese = Bundle.module.preferredLocalizations.first?.lowercased() == "zh-hans"
    let descriptions: [(StatusIcon, String, String)] = [
        (.active, "CaretClip", "CaretClip"),
        (.paused, "CaretClip (Capture Paused)", "CaretClip（已暂停记录）"),
        (.ignoreNextCopy, "CaretClip (Ignoring Next Copy)", "CaretClip（将忽略下一次复制）"),
        (.accessDenied, "CaretClip (Clipboard Access Denied)", "CaretClip（剪贴板访问被拒绝）"),
    ]
    for (icon, english, translated) in descriptions {
        let image = try #require(icon.image)
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
        #expect(image.accessibilityDescription == (chinese ? translated : english))
        let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        #expect(Set(bitmaps.map(\.pixelsWide)) == [18, 36])
        #expect(image.representations.count > bitmaps.count)
    }
}
