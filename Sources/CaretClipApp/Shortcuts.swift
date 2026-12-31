import CaretClipCore
import SwiftUI
#if canImport(KeyboardShortcutsCLT)
    import KeyboardShortcutsCLT
#else
    import KeyboardShortcuts
#endif

enum AppShortcut: String, CaseIterable {
    case showHistory, togglePause, ignoreNextCopy

    fileprivate var binding: WritableKeyPath<AppPreferences, HotKeyBinding?> {
        switch self {
        case .showHistory: \.showHistoryShortcut
        case .togglePause: \.pauseShortcut
        case .ignoreNextCopy: \.ignoreNextShortcut
        }
    }

    @MainActor fileprivate var name: KeyboardShortcuts.Name {
        .init(rawValue, default: self == .showHistory ? .init(.v, modifiers: [.shift, .command]) : nil)
    }

    @MainActor static func removePanelConflicts(in preferences: inout AppPreferences) {
        for action in allCases where preferences[keyPath: action.binding]?.isPanelCommand == true {
            preferences[keyPath: action.binding] = nil
        }
    }

    @MainActor func record(_ value: HotKeyBinding?, in preferences: inout AppPreferences) -> Bool {
        if let value {
            guard !value.isPanelCommand else { return false }
            if Self.allCases.contains(where: { $0 != self && preferences[keyPath: $0.binding] == value }) { return false }
        }
        preferences[keyPath: binding] = value
        return true
    }
}

extension HotKeyBinding {
    @MainActor fileprivate var isPanelCommand: Bool {
        guard let code = CGKeyCode(exactly: carbonKeyCode) else { return false }
        return SystemKeyboardLayoutKeyCodeResolver().panelShortcut(code: code, flags: shortcut.modifiers) != nil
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
        let value = shortcut.map { HotKeyBinding(carbonKeyCode: $0.carbonKeyCode, carbonModifiers: $0.carbonModifiers) }
        if !action.record(value, in: &preferences) {
            action.name.shortcut = preferences[keyPath: action.binding]?.shortcut
            KeyboardShortcuts.enable(AppShortcut.allCases.map(\.name))
            conflict = true
        }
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
