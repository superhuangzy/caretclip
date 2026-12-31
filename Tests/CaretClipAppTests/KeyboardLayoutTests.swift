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

@MainActor @Test func panelShortcutsUseLayoutAndLeaveFieldEditorCommandsToTheIME() throws {
    let keyboard = SystemKeyboardLayoutKeyCodeResolver()
    let input = QuickPanelInput(panel: QuickPanelState(clock: TestClock(), scheduler: SystemScheduler()), keyboard: keyboard)
    let copy = try #require(keyboard.keyCode(for: "c"))
    let pin = try #require(keyboard.keyCode(for: "p", command: false))
    let next = try #require(keyboard.keyCode(for: "n", command: false))
    #expect(input.shortcut(code: copy, flags: .command, hasSelection: true) == .copy(hasSelection: true))
    #expect(input.shortcut(code: pin, flags: .option) == .togglePin)
    #expect(input.shortcut(code: pin, flags: .control) == .controlP)
    #expect(input.shortcut(code: next, flags: .control) == .controlN)
    #expect(input.shortcut(code: 25, flags: [.command, .shift]) == .slot(9, plainText: true))
    #expect(input.shortcut(code: 36, flags: []) == nil)
    #expect(input.shortcut(code: 53, flags: []) == nil)
    #expect(input.shortcut(code: 36, flags: .command) == .commandEnter)
    #expect(input.command(#selector(NSResponder.insertNewline(_:)), flags: .shift) == .shiftEnter)
    #expect(input.command(#selector(NSResponder.insertBacktab(_:)), flags: .shift) == .backTab)
    #expect(input.command(#selector(NSResponder.cancelOperation(_:)), flags: []) == .escape)
    #expect(input.command(#selector(NSResponder.moveLeft(_:)), flags: []) == nil)
}

@MainActor @Test func searchFieldEditorKeepsMarkedTextAndOnlyCommitsUnmarkedCommands() throws {
    let panel = QuickPanelState(clock: TestClock(), scheduler: SystemScheduler())
    panel.open()
    let input = QuickPanelInput(panel: panel, keyboard: SystemKeyboardLayoutKeyCodeResolver())
    let field = input.makeField()
    #expect(!field.isBordered)
    #expect(field.contentType != nil)
    #expect(field.acceptsFirstMouse(for: nil))
    let editor = NSTextView(usingTextLayoutManager: true)
    editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    try #require(editor.hasMarkedText())
    let tab = #selector(NSResponder.insertTab(_:))
    #expect(!input.control(field, textView: editor, doCommandBy: tab))
    #expect(panel.filter == .all)
    editor.unmarkText()
    #expect(input.control(field, textView: editor, doCommandBy: tab))
    #expect(panel.filter == .text)
}
