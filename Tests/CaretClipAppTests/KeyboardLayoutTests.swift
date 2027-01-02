import AppKit
import Carbon
@testable import CaretClipApp
import CaretClipCore
import Testing
#if canImport(KeyboardShortcutsCLT)
    import KeyboardShortcutsCLT
#else
    import KeyboardShortcuts
#endif

@MainActor @Test func mainThreadResolvesPasteKeyInActiveLayout() throws {
    MainActor.assertIsolated()
    let resolver = SystemKeyboardLayoutKeyCodeResolver()
    let key = try #require(resolver.pasteKeyCode())
    #expect(key == resolver.keyCode(for: "v"))
    #expect(key < 128)
}

@MainActor @Test func onlyTheDefaultSourceShortcutFollowsTheKeyboardLayout() throws {
    let physical = HotKeyBinding(carbonKeyCode: kVK_ANSI_A, carbonModifiers: optionKey)
    let french = HotKeyBinding(carbonKeyCode: kVK_ANSI_Q, carbonModifiers: optionKey)
    for (layout, expected) in [("US", physical), ("French", french)] {
        let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout.\(layout)"] as CFDictionary
        let layouts = TISCreateInputSourceList(filter, true).takeRetainedValue() as? [TISInputSource]
        let keyboard = try SystemKeyboardLayoutKeyCodeResolver(layout: #require(layouts?.first))
        #expect(keyboard.sourceBinding(for: .default) == expected)
        #expect(keyboard.sourceBinding(for: .custom(physical)) == physical)
        #expect(keyboard.sourceBinding(for: .disabled) == nil)
    }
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

@MainActor @Test func rejectedGlobalRecordingRestoresBothRegistrationsAndSourceChangesStayLocal() {
    let action = AppShortcut.togglePause
    let other = AppShortcut.ignoreNextCopy
    let pause = KeyboardShortcuts.Shortcut(.k, modifiers: [.option, .control])
    let ignore = KeyboardShortcuts.Shortcut(.j, modifiers: [.option, .control])
    let priorPause = action.name.shortcut
    let priorIgnore = other.name.shortcut
    defer {
        action.name.shortcut = priorPause
        other.name.shortcut = priorIgnore
    }
    var preferences = AppPreferences()
    preferences.pauseShortcut = HotKeyBinding(carbonKeyCode: kVK_ANSI_K, carbonModifiers: optionKey | controlKey)
    preferences.ignoreNextShortcut = HotKeyBinding(carbonKeyCode: kVK_ANSI_J, carbonModifiers: optionKey | controlKey)
    let original = preferences
    action.name.shortcut = pause
    other.name.shortcut = ignore

    // KeyboardShortcuts writes the proposed value before calling the recorder's onChange.
    action.name.shortcut = ignore
    #expect(!action.applyRecording(ignore, in: &preferences))
    #expect(preferences == original)
    #expect(action.name.shortcut == pause)
    #expect(KeyboardShortcuts.isEnabled(for: action.name))
    #expect(KeyboardShortcuts.isEnabled(for: other.name))

    let local = HotKeyBinding(carbonKeyCode: kVK_ANSI_B, carbonModifiers: optionKey | controlKey)
    #expect(AppShortcut.recordSource(.custom(local), in: &preferences) == nil)
    #expect(AppShortcut.allCases == [.showHistory, .togglePause, .ignoreNextCopy])
    #expect(action.name.shortcut == pause)
    #expect(other.name.shortcut == ignore)
    action.name.shortcut = nil
    #expect(action.applyRecording(nil, in: &preferences))
    #expect(preferences.pauseShortcut == nil)
    #expect(!KeyboardShortcuts.isEnabled(for: action.name))
    #expect(KeyboardShortcuts.isEnabled(for: other.name))
}

@MainActor @Test func globalShortcutsAndSourceFilterRejectOnlyNewConflictsInEitherDirection() throws {
    let keyboard = SystemKeyboardLayoutKeyCodeResolver()
    let code = try #require(keyboard.keyCode(for: "a", command: false))
    let defaultKey = HotKeyBinding(carbonKeyCode: Int(code), carbonModifiers: optionKey)
    let custom = HotKeyBinding(carbonKeyCode: kVK_ANSI_K, carbonModifiers: controlKey | optionKey)
    for action in AppShortcut.allCases {
        var preferences = AppPreferences()
        #expect(!action.record(defaultKey, in: &preferences))
        #expect(preferences == AppPreferences())
        #expect(AppShortcut.recordSource(.disabled, in: &preferences) == nil)
        #expect(action.record(defaultKey, in: &preferences))
        let occupied = preferences
        #expect(AppShortcut.recordSource(.default, in: &preferences) == .conflict)
        #expect(AppShortcut.recordSource(.custom(defaultKey), in: &preferences) == .conflict)
        #expect(preferences == occupied)

        #expect(AppShortcut.recordSource(.custom(custom), in: &preferences) == nil)
        #expect(!action.record(custom, in: &preferences))
        #expect(preferences.sourceShortcut == .custom(custom))
        #expect(action.record(nil, in: &preferences))
        #expect(preferences.sourceShortcut == .custom(custom))
        #expect(AppShortcut.recordSource(.default, in: &preferences) == nil)
        #expect(preferences.sourceShortcut == .default)
    }
}

@MainActor @Test func recordingTheSourceShortcutUsesOnlyPhysicalKeyDownAndModifiers() throws {
    func event(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: "Ω", charactersIgnoringModifiers: "z", isARepeat: false,
                                      keyCode: CGKeyCode(kVK_ANSI_W)))
    }
    let key = try #require(HotKeyBinding(event: event(.keyDown, [.control, .option, .capsLock])))
    #expect(key == HotKeyBinding(carbonKeyCode: kVK_ANSI_W, carbonModifiers: controlKey | optionKey))
    #expect(try HotKeyBinding(event: event(.keyDown, [.control, .option, .shift])) != key)
    #expect(try HotKeyBinding(event: event(.keyUp, [.control, .option])) == nil)
}

@MainActor @Test func panelShortcutRecordingRollsBackConflictsAndRestoresGlobalHandling() async throws {
    try await AppServicesTests().withApp { app in
        let application = NSApplication.shared
        let window = PanelWindow()
        let recorder = SourceShortcutRecorder()
        let pause = AppShortcut.togglePause.name
        let previous = pause.shortcut
        defer {
            recorder.stop()
            pause.shortcut = previous
        }
        pause.shortcut = KeyboardShortcuts.Shortcut(.j, modifiers: [.option, .control])
        KeyboardShortcuts.enable(pause)
        app.preferences.pauseShortcut = HotKeyBinding(carbonKeyCode: kVK_ANSI_J, carbonModifiers: optionKey | controlKey)
        @MainActor func record(_ code: Int, _ flags: NSEvent.ModifierFlags) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                                      windowNumber: window.windowNumber, context: nil, characters: "",
                                                      charactersIgnoringModifiers: "", isARepeat: false, keyCode: CGKeyCode(code)))
            recorder.start(in: app)
            application.sendEvent(event)
            #expect(!recorder.isRecording)
            #expect(KeyboardShortcuts.isEnabled(for: pause))
        }
        try record(kVK_ANSI_K, [.option, .control])
        let original = app.preferences
        #expect(original.sourceShortcut == .custom(HotKeyBinding(carbonKeyCode: kVK_ANSI_K, carbonModifiers: optionKey | controlKey)))
        try record(kVK_ANSI_J, [.option, .control])
        #expect(recorder.error == .conflict && app.preferences == original)
        try record(kVK_ANSI_B, [])
        #expect(recorder.error == .missingModifier && app.preferences == original)
        recorder.save(.disabled, in: app)
        #expect(recorder.error == nil && app.preferences.sourceShortcut == .disabled)
        app.preferences.pauseShortcut = app.keyboard.sourceBinding(for: .default)
        recorder.save(.default, in: app)
        #expect(recorder.error == .conflict && app.preferences.sourceShortcut == .disabled)
        app.preferences.pauseShortcut = nil
        recorder.save(.default, in: app)
        #expect(recorder.error == nil && app.preferences.sourceShortcut == .default)
    }
}

@MainActor @Test func sourceShortcutRequiresAModifierAndLeavesTextEditingToTheField() throws {
    var preferences = AppPreferences()
    for code in [kVK_ANSI_J, kVK_ANSI_5, kVK_ANSI_Keypad5, kVK_Space, kVK_LeftArrow, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape] {
        for flags in [0, shiftKey] {
            let binding = HotKeyBinding(carbonKeyCode: code, carbonModifiers: flags)
            #expect(AppShortcut.recordSource(.custom(binding), in: &preferences) == .missingModifier)
        }
    }
    let keyboard = SystemKeyboardLayoutKeyCodeResolver()
    for key in "acvxz" {
        let code = try #require(keyboard.keyCode(for: key))
        let binding = HotKeyBinding(carbonKeyCode: Int(code), carbonModifiers: cmdKey)
        #expect(AppShortcut.recordSource(.custom(binding), in: &preferences) == .conflict)
    }
    #expect(preferences == AppPreferences())
}

@MainActor @Test func recordingSourceLeavesNavigationAndInputKeysAvailable() {
    var preferences = AppPreferences()
    for code in [kVK_ANSI_0, kVK_ANSI_5, kVK_ANSI_Keypad5, kVK_Space, kVK_LeftArrow, kVK_RightArrow,
                 kVK_UpArrow, kVK_DownArrow, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape]
    {
        let binding = HotKeyBinding(carbonKeyCode: code, carbonModifiers: optionKey)
        #expect(AppShortcut.recordSource(.custom(binding), in: &preferences) == .conflict)
    }
    #expect(preferences.sourceShortcut == .default)
}

@MainActor @Test func dvorakZoomCommandsFollowTheLayoutWhenRoutingAndRecording() async throws {
    let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout.Dvorak"] as CFDictionary
    let layouts = TISCreateInputSourceList(filter, true).takeRetainedValue() as? [TISInputSource]
    let keyboard = try SystemKeyboardLayoutKeyCodeResolver(layout: #require(layouts?.first))
    try await AppServicesTests().withApp { app in
        try await app.store.save(CapturedClip(payload: .plainText("test"), source: .unknown, copiedAt: .now))
        app.panel.open()
        try await app.panel.refresh(in: app.store)
        app.panel.handle(.togglePreview)
        let input = QuickPanelInput(panel: app.panel, keyboard: keyboard)
        let commands: [(Int, NSEvent.ModifierFlags, PreviewShortcut)] = [
            (kVK_ANSI_RightBracket, .command, .zoomIn), (kVK_ANSI_RightBracket, [.command, .shift], .zoomIn),
            (kVK_ANSI_Quote, .command, .zoomOut), (kVK_ANSI_0, .command, .resetZoom),
            (kVK_ANSI_KeypadPlus, .command, .zoomIn), (kVK_ANSI_KeypadMinus, .command, .zoomOut),
        ]
        for (code, flags, expected) in commands {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                                      windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                                      isARepeat: false, keyCode: CGKeyCode(code)))
            var command: PreviewShortcut?
            #expect(input.handle(event, onShortcut: { command = $0 }))
            #expect(command == expected)
            var preferences = AppPreferences()
            let binding = try #require(HotKeyBinding(event: event))
            #expect(!AppShortcut.togglePause.record(binding, in: &preferences, keyboard: keyboard))
            #expect(AppShortcut.recordSource(.custom(binding), in: &preferences, keyboard: keyboard) == .conflict)
        }
        for code in [kVK_ANSI_Equal, kVK_ANSI_Minus] {
            #expect(keyboard.previewShortcut(code: CGKeyCode(code), flags: .command) == nil)
            var preferences = AppPreferences()
            let binding = HotKeyBinding(carbonKeyCode: code, carbonModifiers: cmdKey)
            #expect(AppShortcut.togglePause.record(binding, in: &preferences, keyboard: keyboard))
        }
    }
}

@MainActor @Test func sourceAndGlobalBindingsCannotOverridePanelCommands() throws {
    let keyboard = SystemKeyboardLayoutKeyCodeResolver()
    let comma = try #require(keyboard.keyCode(for: ","))
    let pin = try #require(keyboard.keyCode(for: "p", command: false))
    let next = try #require(keyboard.keyCode(for: "n", command: false))
    let preview = try #require(keyboard.keyCode(for: "y"))
    let match = try #require(keyboard.keyCode(for: "g"))
    let minus = try #require(keyboard.keyCode(for: "-"))
    let equal = try #require(keyboard.keyCode(for: "="))
    let zero = try #require(keyboard.keyCode(for: "0"))
    let commandOnly = [
        Int(comma), kVK_Return, kVK_ANSI_KeypadEnter, kVK_UpArrow, kVK_DownArrow, Int(preview),
        Int(minus), kVK_ANSI_KeypadMinus, Int(zero), kVK_ANSI_Keypad0,
    ]
    let withOrWithoutShift = [
        kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
        Int(match), Int(equal), kVK_ANSI_KeypadEquals, kVK_ANSI_KeypadPlus,
    ]
    for (codes, flags) in [(commandOnly + withOrWithoutShift, cmdKey), (withOrWithoutShift, cmdKey | shiftKey),
                           ([Int(next), Int(pin)], controlKey), ([Int(pin), kVK_Delete, kVK_UpArrow, kVK_DownArrow], optionKey),
                           ([kVK_Home, kVK_End, kVK_Space, kVK_PageUp, kVK_PageDown], 0)]
    {
        for code in codes {
            var preferences = AppPreferences()
            let shortcut = HotKeyBinding(carbonKeyCode: code, carbonModifiers: flags)
            for action in AppShortcut.allCases {
                #expect(!action.record(shortcut, in: &preferences))
            }
            let error = AppShortcut.recordSource(.custom(shortcut), in: &preferences)
            #expect(error == (flags == 0 ? .missingModifier : .conflict))
            #expect(preferences == AppPreferences())
        }
    }
}

@MainActor @Test func loadingShortcutsPreservesConflictsWithoutRewritingPreferences() throws {
    let suite = "CaretClip.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for fixture in ["v1.0.3-cleared", "v1.0.3-command-g"] {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../Fixtures/\(fixture).plist")
        let data = try Data(contentsOf: url)
        defaults.set(data, forKey: "preferences")
        var preferences = try AppContainer.loadPreferences(from: defaults)
        #expect(try preferences == PropertyListDecoder().decode(AppPreferences.self, from: data))
        #expect(try AppContainer.loadPreferences(from: defaults) == preferences)
        #expect(defaults.data(forKey: "preferences") == data)

        preferences.sourceShortcut = .disabled
        preferences.ignoreNextShortcut = HotKeyBinding(carbonKeyCode: kVK_ANSI_1, carbonModifiers: cmdKey)
        try defaults.set(PropertyListEncoder().encode(preferences), forKey: "preferences")
        #expect(try AppContainer.loadPreferences(from: defaults) == preferences)
    }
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
