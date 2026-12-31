import AppKit
import CaretClipCore

@MainActor
final class StatusMenu: NSMenu {
    enum Command {
        case general, restart, about, showHistory
        case pause, pauseFor(Int), ignoreNextCopy, resume
        case clear(ClearScope), settings, checkUpdates, quit
    }

    var onSelect: ((Command) -> Void)?

    static func mainMenu() -> NSMenu {
        let root = NSMenu()
        func group(_ name: String) -> NSMenu {
            let menu = NSMenu(title: name)
            root.addItem(withTitle: name, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        let app = group(AppIdentity.productName)
        app.addItem(withTitle: L10n.string("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = group(L10n.string("menu.edit"))
        edit.addItem(withTitle: L10n.string("menu.undo"), action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        edit.addItem(withTitle: L10n.string("menu.redo"), action: NSSelectorFromString("redo:"), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L10n.string("menu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L10n.string("menu.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L10n.string("menu.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L10n.string("menu.selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = group(L10n.string("menu.window"))
        window.addItem(withTitle: L10n.string("menu.closeWindow"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: L10n.string("menu.minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: L10n.string("menu.zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        return root
    }

    init(preferences: AppPreferences, capture: CaptureState, access: AccessibilityAccessState, updateVersion: String?, now: Date) {
        super.init(title: AppIdentity.productName)
        autoenablesItems = false
        if let notice = preferences.statusNotice(capture: capture, access: access, updateAvailable: updateVersion != nil) {
            switch notice {
            case .recoverClipboard: add(.general, L10n.string("menu.accessDenied"))
            case .restart: add(.restart, L10n.string("menu.pendingRestart"))
            case .authorize: add(.general, L10n.string("menu.notGranted"))
            case .update: add(.about, L10n.string("menu.update", updateVersion?.replacing(/^v/, with: "") ?? ""))
            }
            addItem(.separator())
        }

        let shortcut = preferences.showHistoryShortcut.map { "    \($0.displayName)" } ?? ""
        add(.showHistory, L10n.string("menu.showHistory") + shortcut)
        addItem(.separator())
        switch capture {
        case .paused(.manual):
            add(.resume, L10n.string("menu.resume"))
        case .paused(.ignoreNextCopy):
            add(.resume, L10n.string("menu.resumeIgnoring"))
        case let .paused(.timed(until)):
            let minutes = max(0, Int(ceil(until.timeIntervalSince(now) / 60)))
            add(.resume, L10n.string("menu.resumeTimed", minutes))
        case .active, .accessDenied:
            let enabled = capture == .active
            add(.pause, L10n.string("menu.pause"), enabled: enabled)
            let timed = submenu("menu.pauseFor", enabled: enabled)
            add(.pauseFor(5), L10n.string("menu.minutes", 5), to: timed)
            add(.pauseFor(15), L10n.string("menu.minutes", 15), to: timed)
            add(.pauseFor(60), L10n.string("menu.hour"), to: timed)
            add(.ignoreNextCopy, L10n.string("menu.ignoreNextCopy"), enabled: enabled)
        }

        addItem(.separator())
        let recent = submenu("menu.clearRecent")
        add(.clear(.last15Minutes), L10n.string("menu.last15Minutes"), to: recent)
        add(.clear(.lastHour), L10n.string("menu.lastHour"), to: recent)
        add(.clear(.today), L10n.string("menu.today"), to: recent)
        add(.clear(.history), L10n.string("menu.clearHistory"))

        addItem(.separator())
        add(.settings, L10n.string("menu.settings"), key: ",")
        add(.checkUpdates, L10n.string("menu.checkUpdates"))
        add(.quit, L10n.string("menu.quit"), key: "q")
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) { fatalError() }

    private func submenu(_ key: String, enabled: Bool = true) -> NSMenu {
        let title = L10n.string(key)
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        let item = addItem(withTitle: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        item.isEnabled = enabled
        return menu
    }

    private func add(_ command: Command, _ title: String, key: String = "", to menu: NSMenu? = nil, enabled: Bool = true) {
        let item = (menu ?? self).addItem(withTitle: title, action: #selector(choose), keyEquivalent: key)
        item.target = self
        item.representedObject = command
        item.isEnabled = enabled
    }

    @objc private func choose(_ sender: NSMenuItem) {
        if let command = sender.representedObject as? Command { onSelect?(command) }
    }
}
