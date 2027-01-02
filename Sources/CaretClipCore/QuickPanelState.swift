import CoreGraphics
import Foundation
import Observation
import os

public enum QuickPanelKey: Sendable, Equatable {
    case up, down, first, last, controlN, controlP, tab, backTab, escape, settings
    case enter, shiftEnter, commandEnter, togglePin, delete
    case spaceDown, spaceUp, currentApp, backspace, togglePreview
    case optionUp, optionDown, pageUp, pageDown
    case click(UUID), slot(Int, plainText: Bool), copy(hasSelection: Bool)
}

public enum QuickPanelEffect: Sendable, Equatable {
    case passThrough, handled, open, dismiss, openSettings
    case paste(UUID, PasteAction, forcePaste: Bool = false)
    case setPinned(UUID, Bool), delete(UUID, confirmed: Bool = false), confirmDelete(UUID)
    case scrollPreview(up: Bool, page: Bool = false)
}

@Observable @MainActor
public final class QuickPanelState {
    public var preferences = AppPreferences() {
        didSet {
            if preferences.previewTrigger == .spaceOnly {
                preview.cancelHover()
                if preview.mode == .hover { preview.dismiss() }
            }
        }
    }

    public enum Phase: Sendable { case closed, toggle, armed, cycling }
    public private(set) var phase = Phase.closed
    public var isVisible: Bool { phase != .closed }
    public private(set) var hits: [ClipMatch] = []
    public private(set) var pendingDeletion: UUID?
    // The pasteboard commit runs on CapturePipeline's actor, after file probing.
    private let pasteRevision = OSAllocatedUnfairLock(initialState: 0)
    public private(set) var selectedID: UUID? {
        didSet {
            if oldValue != selectedID {
                pasteRevision.withLock { $0 &+= 1 }
                pendingDeletion = nil
                if deletionFallback?.deleted != selectedID { deletionFallback = nil }
                preview.selectionChanged()
            }
        }
    }

    public private(set) var isKeyboardNavigating = true
    public private(set) var navigationRevision = 0
    public var navigationTarget: UUID? { userSelected && isKeyboardNavigating ? selectedID : nil }
    private var lastPointer: CGPoint?
    private var userSelected = false
    private struct DeletionFallback {
        let deleted: UUID
        let index: Int
        let next: UUID?
        let previous: UUID?
    }

    private var deletionFallback: DeletionFallback?
    public private(set) var counts: [ClipFilter: Int] = [:]
    public private(set) var sourceIsEmpty = false
    public private(set) var searchFailed = false
    public var isRefreshing: Bool { isVisible && counts.isEmpty && !searchFailed }
    public private(set) var queryRevision = 0
    public private(set) var slots: [UUID] = []
    public var filter = ClipFilter.all {
        didSet { if oldValue != filter { clearResults() } }
    }

    public private(set) var searchQuery = SearchQuery("")
    public private(set) var host: ClipSource?
    public var source: ClipSource? { searchQuery.selectedSource }
    public var query: String {
        get { searchQuery.raw }
        set {
            guard newValue != query else { return }
            searchQuery = SearchQuery(newValue, source: source)
            clearResults()
        }
    }

    public var isSearching: Bool { searchQuery.hasFreeTerms }

    public func setSource(_ source: ClipSource?) {
        guard searchQuery.freeText != query || self.source != source else { return }
        searchQuery = SearchQuery(searchQuery.freeText, source: source)
        clearResults()
    }

    public func toggleSource(_ candidate: ClipSource) {
        let selected = source.map { $0.bundleID == candidate.bundleID } ?? false
        setSource(selected ? nil : candidate)
    }

    public let preview: PanelPreviewState

    public init(clock: any Clock, scheduler: any Scheduler) {
        preview = PanelPreviewState(clock: clock, scheduler: scheduler)
    }

    public func open(pointer: CGPoint? = nil, preferences: AppPreferences = AppPreferences(), host: ClipSource? = nil) {
        self.preferences = preferences
        if let id = host?.bundleID, id != AppIdentity.current.bundleID { self.host = host }
        isKeyboardNavigating = true
        lastPointer = pointer
        phase = .toggle
    }

    @discardableResult
    public func hotKeyDown(pointer: CGPoint? = nil, preferences: AppPreferences = AppPreferences(), host: ClipSource? = nil) -> QuickPanelEffect {
        switch phase {
        case .closed:
            open(pointer: pointer, preferences: preferences, host: host)
            if preferences.holdToCycle { phase = .armed }
            return .open
        case .toggle:
            close()
            return .dismiss
        case .armed, .cycling:
            phase = .cycling
            move(by: 1, pointer: pointer)
            return .handled
        }
    }

    public func modifiersReleased(hasMarkedText: Bool = false, characterPickerVisible: Bool = false) -> QuickPanelEffect {
        guard phase == .armed || phase == .cycling else { return .handled }
        let cycling = phase == .cycling
        phase = .toggle
        // Shift belongs to the trigger shortcut, never to the output format.
        return cycling && !hasMarkedText && !characterPickerVisible ? paste(.original, forcePaste: true) : .handled
    }

    @discardableResult
    public func handle(_ key: QuickPanelKey, hasMarkedText: Bool = false, characterPickerVisible: Bool = false,
                       pointer: CGPoint? = nil) -> QuickPanelEffect
    {
        guard isVisible else { return .passThrough }
        if key == .escape { phase = .toggle }
        guard !hasMarkedText, !characterPickerVisible else {
            if key == .spaceUp { preview.cancelSpace() }
            return .passThrough
        }
        if let id = pendingDeletion, key == .escape || key == .enter {
            pendingDeletion = nil
            guard key == .enter, selectedID == id else { return .handled }
            recordDeletionFallback(for: id)
            return .delete(id, confirmed: true)
        }
        switch key {
        case .currentApp:
            if let host { toggleSource(host) }
        case .backspace:
            guard query.isEmpty, source != nil else { return .passThrough }
            setSource(nil)
        case .up, .controlP: move(by: -1, pointer: pointer)
        case .down, .controlN: move(by: 1, pointer: pointer)
        case .first: jump(toFirst: true, pointer: pointer)
        case .last: jump(toFirst: false, pointer: pointer)
        case .tab, .backTab:
            let filters = ClipFilter.allCases
            let index = filters.prefix { $0 != filter }.count
            filter = filters[(index + (key == .tab ? 1 : -1) + filters.count) % filters.count]
        case .escape:
            if preview.mode != .hidden {
                preview.dismiss()
                return .handled
            }
            if !query.isEmpty {
                query = ""
                return .handled
            }
            if source != nil {
                setSource(nil)
                return .handled
            }
            close()
            return .dismiss
        case .settings:
            close()
            return .openSettings
        case .togglePreview:
            if selectedID != nil, !isRefreshing || preview.mode != .hidden { preview.toggle() }
        case .spaceDown:
            guard query.isEmpty, selectedID != nil, !isRefreshing else { return .passThrough }
            preview.spaceDown()
        case .spaceUp: return preview.spaceUp()
        case .optionUp, .optionDown, .pageUp, .pageDown:
            guard preview.mode != .hidden else { return .passThrough }
            return .scrollPreview(up: key == .optionUp || key == .pageUp, page: key == .pageUp || key == .pageDown)
        case .enter: return paste(.original)
        case .shiftEnter: return paste(.plainText)
        case .commandEnter:
            guard preferences.defaultPaste == .copyOnly else { return .passThrough }
            return paste(.original, forcePaste: true)
        case let .copy(hasSelection):
            return hasSelection ? .passThrough : paste(.copyOnly)
        case let .slot(number, plainText):
            guard number >= 1, number <= slots.count else { return .handled }
            userSelected = true
            selectedID = slots[number - 1]
            return paste(plainText ? .plainText : .original)
        case let .click(id):
            guard hits.contains(where: { $0.id == id }) else { return .handled }
            userSelected = true
            selectedID = id
            return paste(.original)
        case .togglePin, .delete:
            guard let selectedID else { return .handled }
            return rowAction(key, for: selectedID)
        }
        return .handled
    }

    public func rowAction(_ key: QuickPanelKey, for id: UUID) -> QuickPanelEffect {
        guard let hit = hits.first(where: { $0.id == id }) else { return .handled }
        pendingDeletion = nil
        switch key {
        case .togglePin:
            deletionFallback = nil
            userSelected = true
            selectedID = id
            return .setPinned(id, !hit.isPinned)
        case .delete:
            guard hit.isPinned else {
                if selectedID == id { recordDeletionFallback(for: id) }
                return .delete(id)
            }
            confirmDeletion(id)
            return .confirmDelete(id)
        default: return .passThrough
        }
    }

    private func recordDeletionFallback(for id: UUID) {
        guard let index = hits.firstIndex(where: { $0.id == id }) else { return }
        userSelected = true
        let next = index + 1 < hits.count ? hits[index + 1].id : nil
        let previous = index > 0 ? hits[index - 1].id : nil
        deletionFallback = DeletionFallback(deleted: id, index: index, next: next, previous: previous)
    }

    private func confirmDeletion(_ id: UUID) {
        phase = .toggle
        deletionFallback = nil
        selectedID = id
        userSelected = true
        pendingDeletion = id
    }

    public func performDelete(_ id: UUID, confirmed: Bool, store: ClipStore) async throws {
        guard isVisible, hits.contains(where: { $0.id == id }) else { throw CancellationError() }
        let revision = queryRevision
        if deletionFallback == nil, selectedID == id { recordDeletionFallback(for: id) }
        do {
            if confirmed {
                try await store.delete(id)
            } else if try await !store.deleteIfUnpinned(id), !Task.isCancelled, isVisible, selectedID == id, revision == queryRevision {
                confirmDeletion(id)
            }
        } catch {
            if deletionFallback?.deleted == id { deletionFallback = nil }
            throw error
        }
    }

    private func paste(_ action: PasteAction, forcePaste: Bool = false) -> QuickPanelEffect {
        guard !isRefreshing, let selectedID else { return .handled }
        return .paste(selectedID, action, forcePaste: forcePaste)
    }

    public func performPaste(
        _ id: UUID, action: PasteAction, forcePaste: Bool, store: ClipStore, coordinator: PasteCoordinator,
        dismiss: @MainActor () -> Void
    ) async throws -> PasteOutcome {
        guard isVisible, !isRefreshing, selectedID == id else { throw CancellationError() }
        let revision = pasteRevision.withLock { $0 }
        let isCurrent: @Sendable () -> Bool = { [pasteRevision] in pasteRevision.withLock { $0 == revision } }
        guard let clip = try await store.load(id) else { throw CocoaError(.fileNoSuchFile) }
        guard isCurrent() else { throw CancellationError() }
        let moveToTop = preferences.moveToTop
        let outcome = try await coordinator.perform(action, clip: clip, defaultPaste: preferences.defaultPaste,
                                                    forcePaste: forcePaste, ifCurrent: isCurrent) {
            close()
            dismiss()
        }
        switch outcome {
        case .copied, .pasted: try await store.recordPaste(id, moveToTop: moveToTop)
        case .busy, .allFilesMissing, .clipboardChanged: break
        }
        return outcome
    }

    private func move(by delta: Int, pointer: CGPoint?) {
        preview.cancelHover()
        isKeyboardNavigating = true
        if let pointer { lastPointer = pointer }
        guard let index = hits.firstIndex(where: { $0.id == selectedID }) else { return }
        userSelected = true
        selectedID = hits[(index + delta + hits.count) % hits.count].id
        navigationRevision &+= 1
    }

    private func jump(toFirst: Bool, pointer: CGPoint?) {
        preview.cancelHover()
        isKeyboardNavigating = true
        if let pointer { lastPointer = pointer }
        guard let target = (toFirst ? hits.first : hits.last)?.id else { return }
        userSelected = true
        selectedID = target
        navigationRevision &+= 1
    }

    public func hover(_ id: UUID, at point: CGPoint, previewFrame: CGRect? = nil) {
        guard isVisible, !preview.isInteracting, pendingDeletion == nil, !isKeyboardNavigating || lastPointer != point,
              hits.contains(where: { $0.id == id }) else { return }
        let previous = lastPointer
        lastPointer = point
        isKeyboardNavigating = false
        if preview.isAiming(from: previous, through: point, toward: previewFrame) { return }
        userSelected = true
        selectedID = id
        if preferences.previewTrigger == .spaceAndHover { preview.hover() }
    }

    public func endPreviewInteraction(at point: CGPoint) {
        preview.isInteracting = false
        lastPointer = point
        isKeyboardNavigating = true
    }

    public func leaveRow(_ id: UUID) {
        if selectedID == id { preview.cancelHover() }
    }

    public func cacheFullImage(_ image: CGImage, for id: UUID) {
        guard isVisible, preview.mode != .hidden, selectedID == id else { return }
        preview.decodedImage = PreviewImage(cgImage: image, originalPixelSize: CGSize(width: image.width, height: image.height))
    }

    public func refresh(in store: ClipStore, live: Bool = false) async throws {
        let revision = queryRevision
        let query = query
        let filter = filter
        let source = source
        // Keep all match IDs for wraparound navigation. Rows fetch metadata only when visible.
        let updates = store.search(query, filter: filter, source: source, limit: .max, live: live, incremental: preview.mode == .hidden)
        do {
            for try await results in updates {
                try Task.checkCancellation()
                guard revision == queryRevision else { return }
                apply(results, query: query, filter: filter, source: source, revision: revision)
            }
        } catch {
            guard !Task.isCancelled, revision == queryRevision, isVisible else { throw error }
            apply(ClipSearchResults(hits: [], counts: [:]), query: query, filter: filter, source: source)
            searchFailed = true
            throw error
        }
    }

    public func apply(_ results: ClipSearchResults, query: String, filter: ClipFilter,
                      source: ClipSource? = nil, revision: Int? = nil)
    {
        guard isVisible, !results.isProvisionalEmpty, self.query == query, self.filter == filter, self.source == source,
              revision == nil || revision == queryRevision else { return }
        let filtering = isRefreshing
        searchFailed = false
        hits = results.hits
        let selection = selectedID.flatMap { id in hits.first { $0.id == id } }
        counts = results.counts
        sourceIsEmpty = results.sourceIsEmpty
        let searching = isSearching
        slots = hits.lazy.filter { searching || !$0.isPinned }.prefix(9).map(\.id)
        if selection?.isPinned != true { pendingDeletion = nil }
        if selection != nil, userSelected || preview.mode != .hidden { return }
        if selection == nil, selectedID != nil {
            let follow = preview.mode == .locked && (filtering || deletionFallback != nil) && !hits.isEmpty
            if !follow { preview.dismiss() }
        }
        if selection == nil, let fallback = deletionFallback, fallback.deleted == selectedID {
            deletionFallback = nil
            let adjacent = [fallback.next, fallback.previous]
                .compactMap(\.self)
                .first { id in hits.contains { $0.id == id } }
            if let replacement = adjacent ?? (!hits.isEmpty ? hits[min(fallback.index, hits.count - 1)].id : nil) {
                userSelected = true
                selectedID = replacement
                return
            }
        }
        userSelected = false
        selectedID = slots.first ?? hits.first?.id
    }

    public func close() {
        preview.dismiss()
        phase = .closed
        filter = .all
        host = nil
        searchQuery = SearchQuery("")
        clearResults()
    }

    private func clearResults() {
        pasteRevision.withLock { $0 &+= 1 }
        queryRevision &+= 1
        if isVisible { phase = .toggle }
        preview.cancelHover()
        if preview.mode != .peeking { preview.cancelSpace() }
        pendingDeletion = nil
        hits = []
        slots = []
        counts = [:]
        searchFailed = false
        sourceIsEmpty = false
        deletionFallback = nil
        if preview.mode == .hidden {
            selectedID = nil
            userSelected = false
        }
        isKeyboardNavigating = true
    }
}
