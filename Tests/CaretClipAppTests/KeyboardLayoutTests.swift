import AppKit
@testable import CaretClipApp
import CaretClipCore
import Testing

@MainActor @Test func mainThreadResolvesPasteKeyInActiveLayout() throws {
    MainActor.assertIsolated()
    let resolver = SystemKeyboardLayoutKeyCodeResolver()
    let key = try #require(resolver.pasteKeyCode())
    #expect(key == resolver.keyCode(for: "v"))
    #expect(key < 128)
}

@Test func pasteWaitRestoresFocusThenOnlyWaitsForInterferingModifiers() async throws {
    let clear = AdvancingClock()
    try await SystemPasteEventPoster.waitForRelease(clock: clear) { .maskCommand }
    #expect(clear.now == clear.origin + .milliseconds(30))
    let released = AdvancingClock()
    try await SystemPasteEventPoster.waitForRelease(clock: released) {
        released.now < released.origin + .milliseconds(44) ? [.maskCommand, .maskShift] : .maskCommand
    }
    #expect(released.now == released.origin + .milliseconds(45))
    for flags in [CGEventFlags.maskShift, .maskAlternate, .maskControl] {
        let held = AdvancingClock()
        try await SystemPasteEventPoster.waitForRelease(clock: held) { flags }
        #expect(held.now == held.origin + .milliseconds(210))
    }
    let cancelled = AdvancingClock()
    let wait = Task {
        try await SystemPasteEventPoster.waitForRelease(clock: cancelled) {
            withUnsafeCurrentTask { $0?.cancel() }
            return []
        }
    }
    await #expect(throws: CancellationError.self) { try await wait.value }
    #expect(cancelled.now == cancelled.origin + .milliseconds(30))
}

@MainActor @Test func recordingPrivacyShortcutsRejectsConflictsAndSupportsClearing() throws {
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

@MainActor @Test func globalBindingsCannotOverridePanelCommands() throws {
    let keyboard = SystemKeyboardLayoutKeyCodeResolver()
    let comma = try #require(keyboard.keyCode(for: ","))
    let pin = try #require(keyboard.keyCode(for: "p", command: false))
    let reserved = [
        HotKeyBinding(carbonKeyCode: Int(comma), carbonModifiers: 0x0100),
        HotKeyBinding(carbonKeyCode: 18, carbonModifiers: 0x0100),
        HotKeyBinding(carbonKeyCode: 18, carbonModifiers: 0x0300),
        HotKeyBinding(carbonKeyCode: 36, carbonModifiers: 0x0100),
        HotKeyBinding(carbonKeyCode: 126, carbonModifiers: 0x0100),
        HotKeyBinding(carbonKeyCode: 125, carbonModifiers: 0x0100),
        HotKeyBinding(carbonKeyCode: Int(pin), carbonModifiers: 0x0800),
    ]
    for action in AppShortcut.allCases {
        for shortcut in reserved {
            var preferences = AppPreferences()
            #expect(!action.record(shortcut, in: &preferences))
            #expect(preferences == AppPreferences())
        }
    }
}

@MainActor @Test func loadingShortcutsDisablesOnlyConflictingLegacyBindings() {
    var preferences = AppPreferences()
    preferences.pauseShortcut = HotKeyBinding(carbonKeyCode: 18, carbonModifiers: 0x0100)
    AppShortcut.removePanelConflicts(in: &preferences)
    #expect(preferences == AppPreferences())
}

@MainActor @Test func panelShortcutsUseLayoutAndLeaveFieldEditorCommandsToTheIME() throws {
    let keyboard = SystemKeyboardLayoutKeyCodeResolver()
    let input = QuickPanelInput(panel: QuickPanelState(clock: TestClock(), scheduler: SystemScheduler()), keyboard: keyboard)
    let copy = try #require(keyboard.keyCode(for: "c"))
    let pin = try #require(keyboard.keyCode(for: "p", command: false))
    let next = try #require(keyboard.keyCode(for: "n", command: false))
    #expect(keyboard.panelShortcut(code: copy, flags: .command) == .copy(hasSelection: false))
    #expect(keyboard.panelShortcut(code: pin, flags: .option) == .togglePin)
    #expect(keyboard.panelShortcut(code: pin, flags: .control) == .controlP)
    #expect(keyboard.panelShortcut(code: next, flags: .control) == .controlN)
    #expect(keyboard.panelShortcut(code: 126, flags: .command) == .first)
    #expect(keyboard.panelShortcut(code: 125, flags: .command) == .last)
    #expect(keyboard.panelShortcut(code: 115, flags: []) == .first)
    #expect(keyboard.panelShortcut(code: 119, flags: []) == .last)
    #expect(keyboard.panelShortcut(code: 126, flags: [.command, .shift]) == nil)
    #expect(keyboard.panelShortcut(code: 125, flags: [.command, .shift]) == nil)
    #expect(keyboard.panelShortcut(code: 115, flags: .shift) == nil)
    #expect(keyboard.panelShortcut(code: 119, flags: .shift) == nil)
    #expect(keyboard.panelShortcut(code: 25, flags: [.command, .shift]) == .slot(9, plainText: true))
    #expect(keyboard.panelShortcut(code: 36, flags: []) == nil)
    #expect(keyboard.panelShortcut(code: 53, flags: []) == nil)
    #expect(keyboard.panelShortcut(code: 36, flags: .command) == .commandEnter)
    #expect(input.command(#selector(NSResponder.insertNewline(_:)), flags: .shift, keyCode: 36) == .shiftEnter)
    #expect(input.command(#selector(NSResponder.insertBacktab(_:)), flags: .shift) == .backTab)
    #expect(input.command(#selector(NSResponder.cancelOperation(_:)), flags: []) == .escape)
    #expect(input.command(#selector(NSResponder.moveLeft(_:)), flags: []) == nil)
}

@MainActor @Test func copyPrefersTheFocusedSelectionThenTheOtherVisibleEditor() {
    let field = NSTextView(usingTextLayoutManager: true)
    field.isFieldEditor = true
    field.string = "query"
    let preview = NSTextView(usingTextLayoutManager: true)
    preview.isEditable = false
    preview.isSelectable = true
    preview.string = "abc xyz"
    preview.setSelectedRange(NSRange(location: 4, length: 3))
    #expect(QuickPanelInput.copyTarget(responder: field, editor: field, preview: preview) === preview)
    #expect(QuickPanelInput.copyTarget(responder: field, editor: field, preview: nil) == nil)
    field.setSelectedRange(NSRange(location: 0, length: 2))
    #expect(QuickPanelInput.copyTarget(responder: field, editor: field, preview: preview) === field)
    #expect(QuickPanelInput.copyTarget(responder: preview, editor: field, preview: preview) === preview)
    preview.setSelectedRange(NSRange(location: 0, length: 0))
    #expect(QuickPanelInput.copyTarget(responder: preview, editor: field, preview: preview) === field)
}

@MainActor @Test func editingCommandsCannotConfirmDeletionOrPaste() {
    let input = QuickPanelInput(panel: QuickPanelState(clock: TestClock(), scheduler: SystemScheduler()),
                                keyboard: SystemKeyboardLayoutKeyCodeResolver())
    let newline = #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
    #expect(input.command(newline, flags: .control, keyCode: 31) == nil)
    #expect(input.command(newline, flags: [], keyCode: 31) == nil)
    #expect(input.command(newline, flags: .option, keyCode: 36) == nil)
    #expect(input.command(#selector(NSResponder.insertLineBreak(_:)), flags: .control, keyCode: 36) == nil)
    #expect(input.command(newline, flags: .shift, keyCode: 36) == .shiftEnter)
    #expect(input.command(newline, flags: [], keyCode: 76) == .enter)
}

@MainActor @Test func escapeWithTriggerModifiersCancelsCycleBeforeRelease() throws {
    let panel = QuickPanelState(clock: TestClock(), scheduler: SystemScheduler())
    let input = QuickPanelInput(panel: panel, keyboard: SystemKeyboardLayoutKeyCodeResolver())
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .command],
                                               timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}",
                                               charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    panel.hotKeyDown()
    panel.hotKeyDown()
    #expect(panel.phase == .cycling)
    #expect(input.handle(escape))
    #expect(!panel.isVisible)
    #expect(panel.modifiersReleased() == .handled)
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
