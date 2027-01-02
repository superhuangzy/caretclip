import AppKit
import CaretClipCore

/// A second press or release may be waiting for a first press to finish polling or placing the panel.
@MainActor
final class PanelEventQueue {
    private var generation = 0
    private(set) var pending: Task<Void, Never>?

    func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        pending = Task { [pending, generation] in
            await pending?.value
            guard generation == self.generation else { return }
            await operation()
        }
    }

    func cancelPending() { generation += 1 }
}

@MainActor @Observable
final class AppContainer {
    let store: ClipStore
    let clock = SystemClock()
    let scheduler = SystemScheduler()
    let loginItem: any LoginItemClient
    let accessibility: any AccessibilityProbe
    let keyboard = SystemKeyboardLayoutKeyCodeResolver()
    let files = SystemFileExistenceProber()
    let updates: any UpdateCheckingService
    let capture: CaptureCoordinator
    let paste: PasteCoordinator
    let panel: QuickPanelState
    private let workspace: any WorkspaceMonitor
    private let shortcuts = GlobalShortcuts()
    private let savePreferences: (AppPreferences) -> Void
    private let startedAt: Date
    private var cancelMaintenance: Cancellation?
    private(set) var warmup: Task<Void, Never>?
    private var stopped = false

    private(set) var access = AccessibilityAccessState.notGranted
    private(set) var clipboardAccess = PasteboardAccessBehavior.default
    var preferences: AppPreferences {
        didSet {
            guard preferences != oldValue else { return }
            savePreferences(preferences)
            panel.preferences = preferences
            if preferences.privacy != oldValue.privacy {
                Task { await capture.pipeline.setPrivacy(preferences.privacy) }
            }
            if preferences.checkForUpdates != oldValue.checkForUpdates {
                if preferences.checkForUpdates { updates.start() } else { updates.stop() }
            }
        }
    }

    var diagnostics: DiagnosticSummary {
        DiagnosticSummary(clock: clock, processStartedAt: startedAt, preferences: preferences, capture: capture.state, access: access)
    }

    enum PanelEvent { case show, hotKeyDown, modifiersReleased }
    var onPanelEffect: ((QuickPanelEffect) async -> Void)?
    let panelInput: QuickPanelInput
    var statusItemFrame: () -> CGRect? = { nil }
    var showSettings: (() -> Void)?
    var showGeneralSettings: (() -> Void)?
    var showWelcome: (() -> Void)?
    private(set) var isRestarting = false
    let panelEvents = PanelEventQueue()

    static func loadPreferences(from defaults: UserDefaults) throws -> AppPreferences {
        guard let data = defaults.data(forKey: "preferences") else { return AppPreferences() }
        return try PropertyListDecoder().decode(AppPreferences.self, from: data)
    }

    convenience init(loginItem: any LoginItemClient, startedAt: Date) throws {
        let defaults = UserDefaults(suiteName: AppIdentity.current.defaultsDomain) ?? .standard
        func save(_ value: some Encodable, key: String) {
            do { try defaults.set(PropertyListEncoder().encode(value), forKey: key) }
            catch { DiagnosticCategory.storage.log.error("Preference encoding failed") }
        }
        let decoder = PropertyListDecoder()
        let preferences = try Self.loadPreferences(from: defaults)
        let cache = defaults.data(forKey: "releaseCache").flatMap { try? decoder.decode(ReleaseCache.self, from: $0) }
        let updates = GitHubReleaseChecker(http: URLSessionHTTPClient(), scheduler: SystemScheduler(), clock: SystemClock(),
                                           cache: cache ?? ReleaseCache()) { save($0, key: "releaseCache") }
        let store = try ClipStore(clock: SystemClock(), retentionPolicy: preferences.retentionPolicy)
        self.init(loginItem: loginItem, startedAt: startedAt, preferences: preferences, updates: updates, store: store,
                  pasteboard: SystemPasteboardClient(), accessibility: SystemAccessibilityProbe()) { save($0, key: "preferences") }
    }

    init(loginItem: any LoginItemClient, startedAt: Date, preferences: AppPreferences, updates: any UpdateCheckingService,
         store: ClipStore, pasteboard: any PasteboardClient, accessibility: any AccessibilityProbe,
         workspace: (any WorkspaceMonitor)? = nil, savePreferences: @escaping (AppPreferences) -> Void)
    {
        self.loginItem = loginItem
        self.startedAt = startedAt
        self.preferences = preferences
        self.updates = updates
        self.store = store
        self.accessibility = accessibility
        self.workspace = workspace ?? SystemWorkspaceMonitor(pasteboard: pasteboard)
        self.savePreferences = savePreferences
        let pipeline = CapturePipeline(pasteboard: pasteboard, clock: clock)
        capture = CaptureCoordinator(
            pipeline: pipeline, workspace: self.workspace,
            scheduler: scheduler, power: SystemPowerActivityController()
        ) { [store] clip in
            do {
                try await store.save(clip)
                DiagnosticCategory.capture.log.debug("Capture committed")
            } catch {
                DiagnosticCategory.storage.log.error("Capture commit failed")
            }
        }
        paste = PasteCoordinator(pipeline: pipeline, accessibility: accessibility, resolver: keyboard, poster: SystemPasteEventPoster(), files: files)
        panel = QuickPanelState(clock: clock, scheduler: scheduler)
        panelInput = QuickPanelInput(panel: panel, keyboard: keyboard)
    }

    func start() async {
        await refreshAccess()
        await capture.pipeline.setPrivacy(preferences.privacy)
        guard !stopped else { return }
        await capture.start()
        guard !stopped else { return }
        shortcuts.start(self)
        observeUpdates()
        if preferences.checkForUpdates { updates.start() }
        warmup = Task(priority: .utility) { [store] in
            do {
                _ = try await store.recent(limit: 50)
                try await store.warmSearch()
            } catch {
                if !Task.isCancelled { DiagnosticCategory.search.log.error("Search warmup failed") }
            }
        }
        cancelMaintenance = scheduler.schedule(after: 600, repeating: 600, tolerance: 60) { [store] in
            Task(priority: .background) {
                do { try await store.collectGarbage() }
                catch { DiagnosticCategory.storage.log.error("History maintenance failed") }
            }
        }
    }

    func stop() async throws {
        stopped = true
        shortcuts.stop()
        updates.stop()
        cancelMaintenance?()
        warmup?.cancel()
        await capture.stop()
        await panelEvents.pending?.value
        await onPanelEffect?(panel.isVisible ? .dismiss : .handled)
        await warmup?.value
        try await store.close()
    }

    func restart() async throws {
        guard !isRestarting else { return }
        isRestarting = true
        do { try await AppLaunch.restart() }
        catch {
            isRestarting = false
            throw error
        }
    }

    private func observeUpdates() {
        withObservationTracking {
            _ = updates.status
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.observeUpdates()
                switch self.updates.status {
                case .upToDate, .updateAvailable:
                    DiagnosticCategory.update.log.info("Release check completed")
                case .unavailable: DiagnosticCategory.update.log.error("Release check failed")
                case .checking, .idle: break
                }
            }
        }
    }

    func shouldWelcome(relaunched: Bool) -> Bool {
        preferences.shouldWelcome(launchedAsLoginItem: loginItem.launchedAsLoginItem, relaunched: relaunched)
    }

    func refreshAccessibilitySync() {
        var current = preferences
        access = current.accessibility(axTrusted: accessibility.axTrusted, postEventAccess: accessibility.postEventAccess)
        if current != preferences { preferences = current }
    }

    func refreshAccess(includeLoginItem: Bool = true) async {
        clipboardAccess = await capture.refreshAccess()
        refreshAccessibilitySync()
        if includeLoginItem {
            loginItem.refresh()
            var current = preferences
            current.launchAtLogin = loginItem.status == .enabled
            if current != preferences { preferences = current }
        }
    }

    func togglePause() async {
        switch capture.state {
        case .active: await capture.pause(.manual)
        case .paused: await capture.resume()
        case .accessDenied: return
        }
        DiagnosticCategory.privacy.log.info("Capture pause changed")
    }

    func ignoreNextCopy() async {
        guard capture.state == .active else { return }
        await capture.pause(.ignoreNextCopy)
        DiagnosticCategory.privacy.log.info("Ignoring next copy")
    }

    func applyRetention(confirming preview: RetentionPreview) async throws -> Bool {
        guard try await store.applyRetention(confirming: preview) else { return false }
        preferences.retentionPolicy = preview.policy
        return true
    }

    func showHistory() {
        sendPanelEvent(.show)
    }

    func stopWatchingCycle() {
        shortcuts.stopWatching()
    }

    func sendPanelEvent(_ event: PanelEvent) {
        guard !stopped else { return }
        let host = event == .modifiersReleased ? nil : workspace.frontmostApplication
        panelEvents.enqueue { [self] in
            guard !stopped else { return }
            await handlePanelEvent(event, host: host)
        }
    }

    private func handlePanelEvent(_ event: PanelEvent, host: ClipSource?) async {
        let opening = !panel.isVisible && event != .modifiersReleased
        let interval = opening ? ClipInterval.panelOpen.begin() : nil
        defer { interval?.end() }
        if opening {
            await refreshAccess(includeLoginItem: false)
            await capture.pollNow()
            guard !stopped else { return }
        }
        let effect: QuickPanelEffect
        switch event {
        case .show:
            guard !panel.isVisible else { return }
            panel.open(pointer: NSEvent.mouseLocation, preferences: preferences, host: host)
            effect = .open
        case .hotKeyDown:
            effect = panel.hotKeyDown(pointer: NSEvent.mouseLocation, preferences: preferences, host: host)
        case .modifiersReleased:
            let input = panelInput.composition
            effect = panel.modifiersReleased(hasMarkedText: input.hasMarkedText, characterPickerVisible: input.characterPickerVisible)
        }
        if effect == .open {
            DiagnosticCategory.panel.log.debug("Opening history")
            let revision = panel.queryRevision
            do {
                let first = try await store.searchPrefix("", limit: .max)
                guard panel.isVisible, revision == panel.queryRevision else { return }
                if !first.hits.isEmpty { panel.apply(first, query: "", filter: .all, revision: revision) }
            } catch {
                DiagnosticCategory.search.log.error("Initial history query failed")
            }
        }
        if !stopped { await onPanelEffect?(effect) }
    }
}
