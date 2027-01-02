import AppKit
import CaretClipCore

@MainActor @Observable
final class QuickPanelController {
    unowned let app: AppContainer
    let input: QuickPanelInput
    let preview: PreviewPanelController
    private let window = PanelWindow()
    private let hud = PanelHUD()
    private var state: QuickPanelState { app.panel }
    private var placement: PanelPlacement?
    private(set) var firstPage: [UUID: Clip] = [:]
    private var generation = 0
    private var monitors: [Any] = []
    private var observations: [NSObjectProtocol] = []
    private var search: Task<Void, Never>?
    private var action: Task<Void, Never>?
    private var sourceMenu: NSMenu?
    private var loadingMenu: Task<Void, Never>?
    private var searchRevision = 0
    @ObservationIgnored private var highlights = RowHighlightCache()

    init(app: AppContainer) {
        self.app = app
        input = QuickPanelInput(panel: app.panel, keyboard: app.keyboard)
        preview = PreviewPanelController(app: app)
        window.contentView = nil
        window.onResign = { [weak self] in self?.checkFocus() }
        preview.window.onResign = window.onResign
        input.onEffect = { [weak self] in self?.dispatch($0) }
        app.panelInput = { [weak input] in input?.composition ?? (false, false) }
        app.onPanelEffect = { [self] effect in
            if effect == .open {
                // A fast reopen must not receive the previous paste in its search editor.
                await action?.value
                await show()
            } else {
                dispatch(effect)
                await action?.value
            }
        }
    }

    private func show() async {
        generation += 1
        let opening = generation
        let revision = state.queryRevision
        hud.hide()
        installMonitors()
        let screens = NSScreen.screens.map { PanelScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let size = state.panelSize(capture: app.capture.state, access: app.access)
        async let rows = app.store.clips(for: Array(state.hits.prefix(12)))
        let resolved = await PanelPlacement.resolve(
            strategy: app.preferences.placement, probe: app.accessibility, screens: screens,
            pointer: NSEvent.mouseLocation, size: size, statusItem: app.statusItemFrame()
        )
        let clips = await (try? rows) ?? []
        guard generation == opening, state.isVisible else { return }
        guard let resolved else {
            dismiss()
            return
        }
        if revision == state.queryRevision {
            firstPage = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0) })
        }
        placement = resolved
        if window.contentView == nil { window.host(QuickPanelView(controller: self)) }
        window.setFrame(resolved.frame, display: true)
        window.contentView?.layoutSubtreeIfNeeded()
        window.orderFrontRegardless()
        window.makeKey()
        input.focus()
        window.displayIfNeeded()
        synchronize()
    }

    private func refresh() {
        search?.cancel()
        searchRevision = state.queryRevision
        search = Task { [state, store = app.store] in
            do { try await state.refresh(in: store, live: true) }
            catch {
                if !Task.isCancelled { DiagnosticCategory.search.log.error("History query failed") }
            }
        }
    }

    func synchronize() {
        guard state.isVisible else { return }
        let size = withObservationTracking {
            _ = state.query
            _ = state.source
            _ = state.queryRevision
            _ = state.filter
            _ = state.hits
            _ = state.slots
            _ = state.counts
            _ = state.searchFailed
            _ = state.pendingDeletion
            _ = state.preview.mode
            _ = state.preview.documentRevision
            _ = state.selectedID
            return state.panelSize(capture: app.capture.state, access: app.access)
        } onChange: { [weak self, generation] in
            // Observation fires before mutation. Read and re-register on the next main turn.
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                self.synchronize()
            }
        }
        if search == nil || searchRevision != state.queryRevision { refresh() }
        guard var placement else { return }
        if !state.isRefreshing {
            placement.resize(height: size.height)
            self.placement = placement
            if window.frame != placement.frame { window.setFrame(placement.frame, display: true) }
        }
        if state.preview.mode != .hidden, let id = state.selectedID {
            preview.show(id, frame: placement.sidePreviewFrame)
        } else {
            let returnFocus = preview.window.isKeyWindow
            preview.hide()
            if returnFocus {
                window.makeKey()
                input.focus()
            }
        }
    }

    func dismiss(cancelAction: Bool = true) {
        generation += 1
        loadingMenu?.cancel()
        loadingMenu = nil
        sourceMenu?.cancelTracking()
        sourceMenu = nil
        if cancelAction {
            app.panelEvents.cancelPending()
            action?.cancel()
        }
        search?.cancel()
        search = nil
        app.stopWatchingCycle()
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        observations.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observations.removeAll()
        if state.isVisible { state.close() }
        input.reset()
        preview.hide()
        hud.hide()
        window.orderOut(nil)
        placement = nil
        firstPage = [:]
        highlights.removeAll()
    }

    func rowRequest(for hit: ClipMatch) -> RowHighlightCache.Key? {
        let query = state.searchQuery
        guard query.hasFreeTerms else { return nil }
        return RowHighlightCache.Key(id: hit.id, freeText: query.freeText, channel: hit.channel, sourceFiltered: query.hasSourceFilter)
    }

    func highlight(_ clip: Clip, for key: RowHighlightCache.Key, update: (RowHighlight) -> Void) async {
        let query = state.searchQuery
        guard !Task.isCancelled, state.isVisible, clip.id == key.id,
              query.freeText == key.freeText, query.hasSourceFilter == key.sourceFiltered else { return }
        if let cached = highlights[key] {
            update(cached)
            return
        }
        let revision = state.queryRevision
        var row = await key.highlight(clip)
        guard !Task.isCancelled, revision == state.queryRevision else { return }
        if row.needsPlainText {
            update(row)
            guard let text = try? await app.store.loadPlainText(clip.id), !Task.isCancelled, revision == state.queryRevision else { return }
            row = await key.highlight(clip, plainText: text)
            guard !Task.isCancelled, revision == state.queryRevision else { return }
        }
        highlights[key] = row
        update(row)
    }

    private func checkFocus() {
        guard state.isVisible else { return }
        Task { @MainActor [weak self, generation] in
            guard let self, self.generation == generation, sourceMenu == nil, !window.isKeyWindow, !preview.window.isKeyWindow,
                  !input.composition.characterPickerVisible else { return }
            dismiss()
        }
    }

    private func installMonitors() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            guard let self, sourceMenu == nil, !input.composition.characterPickerVisible else { return }
            let point = NSEvent.mouseLocation
            if window.isVisible, window.frame.contains(point) { return }
            if preview.window.isVisible, preview.window.frame.contains(point) { return }
            dismiss()
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks.union([.keyDown, .keyUp]), handler: { [weak self] event in
            guard let self, sourceMenu == nil else { return event }
            let target = event.window ?? NSApp.keyWindow
            let internalWindow = target === window || target === preview.window
            if event.type == .keyDown || event.type == .keyUp {
                guard internalWindow else { return event }
                let current = preview.isCurrent && preview.window.isVisible ? preview : nil
                return input.handle(event, preview: current?.textView, onShortcut: current?.onShortcut) ? nil : event
            }
            if !internalWindow, !input.composition.characterPickerVisible { dismiss() }
            return event
        }) { monitors.append(local) }
        let center = NSWorkspace.shared.notificationCenter
        observations = [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self, generation] note in
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return }
                Task { @MainActor in
                    guard let self, self.generation == generation else { return }
                    self.dismiss()
                }
            }
        }
    }

    @objc func showSourceMenu(_ button: NSButton) {
        guard input.acceptsActions, sourceMenu == nil else { return }
        loadingMenu?.cancel()
        loadingMenu = Task { [weak self, store = app.store, generation] in
            do {
                let groups = try await store.sourceGroups()
                guard let self, !Task.isCancelled, self.generation == generation,
                      button.window === window, input.acceptsActions else { return }
                let menu = input.sourceMenu(groups)
                sourceMenu = menu
                menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.isFlipped ? button.bounds.height : 0), in: button)
                guard self.generation == generation, state.isVisible else { return }
                sourceMenu = nil
                window.makeKey()
                input.focus()
            } catch {
                if !Task.isCancelled { DiagnosticCategory.search.log.error("Source menu unavailable") }
            }
        }
    }

    func rowAction(_ key: QuickPanelKey, id: UUID) {
        guard input.acceptsActions else { return }
        dispatch(state.rowAction(key, for: id))
    }

    private func dispatch(_ effect: QuickPanelEffect) {
        switch effect {
        case .dismiss: dismiss()
        case .openSettings:
            dismiss()
            app.showSettings?()
        case let .scrollPreview(up, page):
            if preview.isCurrent { preview.scrollView?.scrollPreview(up: up, page: page) }
        case .paste, .setPinned, .delete:
            guard action == nil else { return }
            action = Task { [revision = state.queryRevision] in
                defer { action = nil }
                do {
                    try Task.checkCancellation()
                    guard state.queryRevision == revision else { return }
                    try await perform(effect)
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError) else { return }
                    DiagnosticCategory.panel.log.error("History action failed")
                    hud.show(L10n.string("storage.error"), over: window.frame, scheduler: app.scheduler)
                    if state.isVisible { refresh() }
                }
            }
        case .passThrough, .handled, .open, .confirmDelete: break
        }
    }

    private func perform(_ effect: QuickPanelEffect) async throws {
        switch effect {
        case let .paste(id, action, force):
            let outcome = try await state.performPaste(id, action: action, forcePaste: force, store: app.store, coordinator: app.paste) {
                dismiss(cancelAction: false)
            }
            if let message = outcome.panelMessage {
                hud.show(message, over: window.frame, scheduler: app.scheduler)
            }
            return
        case let .setPinned(id, pinned): try await app.store.setPinned(pinned, for: id)
        case let .delete(id, confirmed):
            try await state.performDelete(id, confirmed: confirmed, store: app.store)
            highlights.remove(id)
        default: return
        }
    }
}

private extension RowHighlightCache.Key {
    /// File lists and deep excerpts can require scanning thousands of characters off the main actor.
    func highlight(_ clip: Clip, plainText: String? = nil) async -> RowHighlight {
        RowHighlight(clip, freeText: freeText, channel: channel, sourceFiltered: sourceFiltered, plainText: plainText)
    }
}
