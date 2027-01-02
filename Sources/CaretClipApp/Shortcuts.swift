import Carbon
import CaretClipCore
import SwiftUI
#if canImport(KeyboardShortcutsCLT)
    import KeyboardShortcutsCLT
#else
    import KeyboardShortcuts
#endif

enum SourceShortcutError: Error {
    case missingModifier, conflict
}

enum AppShortcut: String, CaseIterable {
    case showHistory, togglePause, ignoreNextCopy

    fileprivate var binding: WritableKeyPath<AppPreferences, HotKeyBinding?> {
        switch self {
        case .showHistory: \.showHistoryShortcut
        case .togglePause: \.pauseShortcut
        case .ignoreNextCopy: \.ignoreNextShortcut
        }
    }

    @MainActor var name: KeyboardShortcuts.Name { .init(rawValue) }

    @MainActor func applyRecording(_ shortcut: KeyboardShortcuts.Shortcut?, in preferences: inout AppPreferences) -> Bool {
        let value = shortcut.map(HotKeyBinding.init)
        if record(value, in: &preferences) { return true }
        // Restoring a duplicate also unregisters the action that already owned that key.
        name.shortcut = preferences[keyPath: binding]?.shortcut
        KeyboardShortcuts.enable(Self.allCases.map(\.name))
        return false
    }

    @MainActor func record(_ value: HotKeyBinding?, in preferences: inout AppPreferences,
                           keyboard: SystemKeyboardLayoutKeyCodeResolver = .init()) -> Bool
    {
        if let value {
            guard !Self.isTaken(value, in: preferences, keyboard: keyboard, excluding: self),
                  keyboard.sourceBinding(for: preferences.sourceShortcut) != value else { return false }
        }
        preferences[keyPath: binding] = value
        return true
    }

    @MainActor static func recordSource(_ shortcut: SourceShortcut, in preferences: inout AppPreferences,
                                        keyboard: SystemKeyboardLayoutKeyCodeResolver = .init()) -> SourceShortcutError?
    {
        if let value = keyboard.sourceBinding(for: shortcut) {
            let flags = value.shortcut.modifiers
            guard !flags.isDisjoint(with: [.command, .option, .control]) else { return .missingModifier }
            if isTaken(value, in: preferences, keyboard: keyboard) || keyboard.isInputKey(value) { return .conflict }
        }
        preferences.sourceShortcut = shortcut
        return nil
    }

    @MainActor private static func isTaken(_ value: HotKeyBinding, in preferences: AppPreferences,
                                           keyboard: SystemKeyboardLayoutKeyCodeResolver, excluding action: AppShortcut? = nil) -> Bool
    {
        guard let code = CGKeyCode(exactly: value.carbonKeyCode) else { return true }
        let flags = value.shortcut.modifiers
        return keyboard.panelShortcut(code: code, flags: flags) != nil || keyboard.previewShortcut(code: code, flags: flags) != nil
            || allCases.contains { $0 != action && preferences[keyPath: $0.binding] == value }
    }
}

extension SystemKeyboardLayoutKeyCodeResolver {
    fileprivate func isInputKey(_ binding: HotKeyBinding) -> Bool {
        let key = binding.carbonKeyCode
        switch key {
        case kVK_ANSI_0, kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape,
             kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow,
             kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
             kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9:
            return true
        default:
            return Self.slotKeys.contains(key) || (binding.shortcut.modifiers == .command &&
                "acvxz".contains { keyCode(for: $0) == CGKeyCode(exactly: key) })
        }
    }

    func sourceBinding(for shortcut: SourceShortcut) -> HotKeyBinding? {
        switch shortcut {
        case .default:
            keyCode(for: "a", command: false).map { HotKeyBinding(carbonKeyCode: Int($0), carbonModifiers: optionKey) }
        case let .custom(binding): binding
        case .disabled: nil
        }
    }
}

extension HotKeyBinding {
    fileprivate init(_ shortcut: KeyboardShortcuts.Shortcut) {
        self.init(carbonKeyCode: shortcut.carbonKeyCode, carbonModifiers: shortcut.carbonModifiers)
    }

    @MainActor init?(event: NSEvent) {
        guard event.type == .keyDown, let shortcut = KeyboardShortcuts.Shortcut(event: event) else { return nil }
        self.init(shortcut)
    }

    fileprivate var shortcut: KeyboardShortcuts.Shortcut {
        .init(carbonKeyCode: carbonKeyCode, carbonModifiers: carbonModifiers)
    }

    @MainActor var displayName: String { shortcut.description }
}

@MainActor
final class GlobalShortcuts {
    private var monitor: Any?
    private var cancelTimer: Cancellation?

    func start(_ app: AppContainer) {
        for action in AppShortcut.allCases {
            let name = action.name
            let binding = app.preferences[keyPath: action.binding]?.shortcut
            if name.shortcut != binding { name.shortcut = binding }
            KeyboardShortcuts.onKeyDown(for: name) { [weak self, weak app] in
                guard let app else { return }
                switch action {
                case .showHistory:
                    app.sendPanelEvent(.hotKeyDown)
                    if app.preferences.holdToCycle {
                        self?.watchRelease(name.shortcut?.modifiers ?? [], in: app)
                    }
                case .togglePause: Task { await app.togglePause() }
                case .ignoreNextCopy: Task { await app.ignoreNextCopy() }
                }
            }
        }
    }

    private func watchRelease(_ modifiers: NSEvent.ModifierFlags, in app: AppContainer) {
        guard cancelTimer == nil else { return }
        let required = modifiers.intersection([.command, .shift, .option, .control])
        guard !required.isEmpty else {
            app.sendPanelEvent(.modifiersReleased)
            return
        }
        let check: @MainActor @Sendable (NSEvent.ModifierFlags) -> Void = { [weak self, weak app] flags in
            guard let self, cancelTimer != nil, !flags.isSuperset(of: required) else { return }
            stopWatching()
            app?.sendPanelEvent(.modifiersReleased)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            check(event.modifierFlags)
            return event
        }
        // A short press can end before the panel becomes key. Sample only while held, without a global key monitor.
        cancelTimer = app.scheduler.schedule(after: 0, repeating: 0.02, tolerance: 0) {
            check(NSEvent.modifierFlags)
        }
    }

    func stopWatching() {
        cancelTimer?()
        cancelTimer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func stop() {
        stopWatching()
        for action in AppShortcut.allCases { KeyboardShortcuts.removeHandler(for: action.name) }
    }
}

struct ShortcutRecorder: View {
    let action: AppShortcut
    @Binding var preferences: AppPreferences
    @State private var conflict = false

    var body: some View {
        Group {
            #if canImport(KeyboardShortcutsCLT)
                CocoaRecorder(name: action.name, changed: changed)
            #else
                KeyboardShortcuts.Recorder(for: action.name, onChange: changed)
            #endif
        }
        .alert(L10n.string("behavior.shortcutConflict"), isPresented: $conflict) {
            Button(L10n.string("action.ok")) {}
        }
    }

    private func changed(_ shortcut: KeyboardShortcuts.Shortcut?) {
        conflict = !action.applyRecording(shortcut, in: &preferences)
    }
}

@MainActor @Observable
final class SourceShortcutRecorder {
    private var monitor: Any?
    private var suspended: [KeyboardShortcuts.Name] = []
    var isRecording: Bool { monitor != nil }
    var error: SourceShortcutError?

    func start(in app: AppContainer) {
        guard !isRecording else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            guard event.type == .keyDown else {
                stop()
                return event
            }
            if event.isARepeat { return nil }
            if event.keyCode == kVK_Escape, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) {
                stop()
            } else if let binding = HotKeyBinding(event: event) {
                save(.custom(binding), in: app)
            }
            return nil
        }
        guard isRecording else { return }
        // Let a conflicting global key reach this local recorder instead of running its action.
        suspended = AppShortcut.allCases.map(\.name).filter(KeyboardShortcuts.isEnabled(for:))
        KeyboardShortcuts.disable(suspended)
    }

    func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        KeyboardShortcuts.enable(suspended)
        suspended = []
    }

    func save(_ value: SourceShortcut, in app: AppContainer) {
        stop()
        error = AppShortcut.recordSource(value, in: &app.preferences)
    }
}

#if canImport(KeyboardShortcutsCLT)
    private struct CocoaRecorder: NSViewRepresentable {
        let name: KeyboardShortcuts.Name
        let changed: (KeyboardShortcuts.Shortcut?) -> Void

        func makeNSView(context _: Context) -> KeyboardShortcuts.RecorderCocoa {
            KeyboardShortcuts.RecorderCocoa(for: name, onChange: changed)
        }

        func updateNSView(_ view: KeyboardShortcuts.RecorderCocoa, context _: Context) {
            view.shortcutName = name
        }
    }
#endif
