import AppKit
@testable import CaretClipApp
import CaretClipCore
import Testing

@MainActor @Test func mainThreadResolvesPasteKeyInActiveLayout() throws {
    MainActor.assertIsolated()
    let key = try #require(SystemKeyboardLayoutKeyCodeResolver().pasteKeyCode())
    #expect(key < 128)
}

@Test func recordingPrivacyShortcutsRejectsConflictsAndSupportsClearing() throws {
    var preferences = AppPreferences()
    let primary = try #require(preferences.showHistoryShortcut)
    #expect(!AppShortcut.togglePause.record(primary, in: &preferences))
    #expect(preferences.pauseShortcut == nil)
    #expect(preferences.showHistoryShortcut == primary)
    #expect(AppShortcut.showHistory.record(nil, in: &preferences))
    #expect(AppShortcut.togglePause.record(primary, in: &preferences))
    #expect(!AppShortcut.ignoreNextCopy.record(primary, in: &preferences))
    #expect(preferences.ignoreNextShortcut == nil)
    #expect(preferences.pauseShortcut == primary)
}
