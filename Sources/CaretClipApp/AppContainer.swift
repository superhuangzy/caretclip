import AppKit
import CaretClipCore

@MainActor @Observable
final class AppContainer {
    let store: ClipStore
    let clock = SystemClock()
    let scheduler = SystemScheduler()
    let loginItem: SystemLoginItemClient
    let pasteboard = SystemPasteboardClient()
    let accessibility = SystemAccessibilityProbe()
    let keyboard = SystemKeyboardLayoutKeyCodeResolver()
    let files = SystemFileExistenceProber()
    let updates: GitHubReleaseChecker
    let capture: CaptureCoordinator
    let paste: PasteCoordinator
    let panel: QuickPanelState
    private let shortcuts = GlobalShortcuts()
    private let defaults: UserDefaults
    private let startedAt: Date
    private var cancelMaintenance: Cancellation?
    private(set) var warmup: Task<Void, Never>?
    private var stopped = false

    private(set) var access = AccessibilityAccessState.notGranted
    private(set) var clipboardAccess = PasteboardAccessBehavior.default
    var preferences: AppPreferences {
        didSet {
            guard preferences != oldValue else { return }
            save(preferences, key: "preferences")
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
    var panelInput: () -> (hasMarkedText: Bool, characterPickerVisible: Bool) = { (false, false) }
    var statusItemFrame: () -> CGRect? = { nil }
    var showSettings: (() -> Void)?
    var showGeneralSettings: (() -> Void)?
    var showWelcome: (() -> Void)?
    private(set) var isRestarting = false
    private var pendingEvent: Task<Void, Never>?

    init(loginItem: SystemLoginItemClient, startedAt: Date) throws {
        self.loginItem = loginItem
        self.startedAt = startedAt
        let defaults = UserDefaults(suiteName: AppIdentity.current.defaultsDomain) ?? .standard
        self.defaults = defaults
        let decoder = PropertyListDecoder()
        let preferences = try defaults.data(forKey: "preferences").map { try decoder.decode(AppPreferences.self, from: $0) } ?? AppPreferences()
        self.preferences = preferences
        let cache = defaults.data(forKey: "releaseCache").flatMap { try? decoder.decode(ReleaseCache.self, from: $0) }
        updates = GitHubReleaseChecker(http: URLSessionHTTPClient(), scheduler: scheduler, clock: clock, cache: cache ?? ReleaseCache())
        store = try ClipStore(clock: clock, retentionPolicy: preferences.retentionPolicy)
        let pipeline = CapturePipeline(pasteboard: pasteboard, clock: clock)
        capture = CaptureCoordinator(
            pipeline: pipeline, workspace: SystemWorkspaceMonitor(pasteboard: pasteboard),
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
    }

    func start() async {
        refreshAccess()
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
        await pendingEvent?.value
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

    private func save(_ value: some Encodable, key: String) {
        do { try defaults.set(PropertyListEncoder().encode(value), forKey: key) }
        catch { DiagnosticCategory.storage.log.error("Preference encoding failed") }
    }

    private func observeUpdates() {
        withObservationTracking {
            _ = updates.cache
            _ = updates.status
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.observeUpdates()
                switch self.updates.status {
                case .upToDate, .updateAvailable:
                    self.save(self.updates.cache, key: "releaseCache")
                    DiagnosticCategory.update.log.info("Release check completed")
                case .unavailable: DiagnosticCategory.update.log.error("Release check failed")
                case .checking, .idle: break
                }
            }
        }
    }

    func refreshAccess() {
        var current = preferences
        access = current.accessibility(axTrusted: accessibility.axTrusted, postEventAccess: accessibility.postEventAccess)
        clipboardAccess = pasteboard.accessBehavior
        loginItem.refresh()
        current.launchAtLogin = loginItem.status == .enabled
        if current != preferences { preferences = current }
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

    /// A second press or release may arrive while the first press is still polling or placing the panel.
    func sendPanelEvent(_ event: PanelEvent) {
        guard !stopped else { return }
        let previous = pendingEvent
        pendingEvent = Task {
            await previous?.value
            guard !stopped else { return }
            await handlePanelEvent(event)
        }
    }

    private func handlePanelEvent(_ event: PanelEvent) async {
        let opening = !panel.isVisible && event != .modifiersReleased
        let interval = opening ? ClipInterval.panelOpen.begin() : nil
        defer { interval?.end() }
        if opening {
            refreshAccess()
            await capture.pollNow()
            guard !stopped else { return }
        }
        let effect: QuickPanelEffect
        switch event {
        case .show:
            guard !panel.isVisible else { return }
            panel.open(pointer: NSEvent.mouseLocation, preferences: preferences)
            effect = .open
        case .hotKeyDown:
            effect = panel.hotKeyDown(pointer: NSEvent.mouseLocation, preferences: preferences)
        case .modifiersReleased:
            let input = panelInput()
            effect = panel.modifiersReleased(hasMarkedText: input.hasMarkedText, characterPickerVisible: input.characterPickerVisible)
        }
        if effect == .open {
            DiagnosticCategory.panel.log.debug("Opening history")
            do {
                let first = try await store.searchPrefix("", limit: .max)
                panel.apply(first, query: "", filter: .all)
            } catch {
                DiagnosticCategory.search.log.error("Initial history query failed")
            }
        }
        if !stopped { await onPanelEffect?(effect) }
    }
}
