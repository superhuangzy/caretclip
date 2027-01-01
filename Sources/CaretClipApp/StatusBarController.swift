import AppKit
import CaretClipCore

@MainActor
final class StatusBarController: NSObject, NSWindowDelegate, NSMenuDelegate {
    private let app: AppContainer
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let storage: StorageControls
    private var settings: SettingsWindowController?
    private var welcome: WelcomeWindowController?
    private var activeMenu: StatusMenu?
    private var cancelAccess: Cancellation?
    private var cancelStorage: Cancellation?

    init(app: AppContainer) {
        self.app = app
        storage = StorageControls(app: app)
        super.init()
        NSApp.mainMenu = StatusMenu.mainMenu()
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        observeIcon()
        app.statusItemFrame = { [weak item] in
            guard let button = item?.button else { return nil }
            return button.window?.convertToScreen(button.convert(button.bounds, to: nil))
        }
        app.showSettings = { [weak self] in self?.showSettings() }
        app.showGeneralSettings = { [weak self] in self?.showSettings(.general) }
        app.showWelcome = { [weak self] in
            guard let self else { return }
            let controller = WelcomeWindowController(app: self.app)
            welcome = controller
            present(controller)
        }
    }

    private func observeIcon() {
        let icon = withObservationTracking {
            StatusIcon(app.capture.state)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeIcon() }
        }
        item.button?.image = icon.image
        item.button?.setAccessibilityLabel(item.button?.image?.accessibilityDescription)
    }

    @objc private func clicked(_ button: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .leftMouseDown, event.modifierFlags.contains(.option) {
            Task { await app.togglePause() }
            return
        }

        app.refreshAccessibilitySync()
        showMenu(at: button)
    }

    private func showMenu(at button: NSStatusBarButton) {
        let menu = StatusMenu(preferences: app.preferences, capture: app.capture.state, access: app.access,
                              updateVersion: app.updates.availableUpdate?.version, now: app.clock.now)
        menu.delegate = self
        menu.onSelect = { [weak self] command in
            self?.perform(command)
        }
        activeMenu = menu
        item.menu = menu
        button.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        if item.menu === menu { item.menu = nil }
        Task { @MainActor [weak self] in
            if self?.activeMenu === menu { self?.activeMenu = nil }
        }
    }

    private func perform(_ command: StatusMenu.Command) {
        switch command {
        case .general: showSettings(.general)
        case .restart: app.restartForAccess()
        case .about: showSettings(.about)
        case .showHistory: app.showHistory()
        case .pause: Task { await app.capture.pause(.manual) }
        case let .pauseFor(minutes):
            let until = app.clock.now.addingTimeInterval(TimeInterval(minutes * 60))
            Task { await app.capture.pause(.timed(until: until)) }
        case .ignoreNextCopy: Task { await app.ignoreNextCopy() }
        case .resume: Task { await app.capture.resume() }
        case let .clear(scope): storage.clear(scope)
        case .settings: showSettings()
        case .checkUpdates:
            showSettings(.about)
            Task { await app.updates.check() }
        case .quit: AppLaunch.requestTermination()
        }
    }

    private func showSettings(_ tab: SettingsWindowController.Tab? = nil) {
        if settings == nil {
            settings = SettingsWindowController(app: app, storage: storage) { [weak self] in self?.updatePolling() }
        }
        guard let settings else { return }
        if let tab { settings.select(tab) }
        present(settings)
    }

    private func present(_ controller: NSWindowController) {
        guard let window = controller.window else { return }
        window.delegate = self
        window.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        updatePolling()
    }

    func closeWindows() {
        settings?.close()
        welcome?.close()
    }

    func windowDidChangeOcclusionState(_: Notification) {
        updatePolling()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === welcome?.window {
            app.preferences.completedWelcome = true
            welcome = nil
        }
        updatePolling(closing: window)
    }

    private func updatePolling(closing: NSWindow? = nil) {
        func visible(_ window: NSWindow?) -> Bool {
            guard let window, window !== closing else { return false }
            return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        }
        let tab = visible(settings?.window) ? settings?.selectedTab : nil
        if visible(welcome?.window) || tab == .general {
            if cancelAccess == nil {
                cancelAccess = app.scheduler.schedule(after: 0, repeating: 1, tolerance: 0) { [weak self] in
                    guard let self, cancelAccess != nil else { return }
                    await app.refreshAccess()
                }
            }
        } else {
            cancelAccess?()
            cancelAccess = nil
        }
        if tab == .storage {
            if cancelStorage == nil {
                cancelStorage = app.scheduler.schedule(after: 0, repeating: 5, tolerance: 1) { [weak self] in
                    guard let self, cancelStorage != nil else { return }
                    await storage.refresh()
                }
            }
        } else {
            cancelStorage?()
            cancelStorage = nil
        }
    }
}
