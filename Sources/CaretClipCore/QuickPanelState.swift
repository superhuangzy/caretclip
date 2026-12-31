import CoreGraphics
import Foundation
import Observation

public enum QuickPanelKey: Sendable, Equatable {
    case up, down, controlN, controlP, tab, backTab, escape, settings
    case enter, shiftEnter, commandEnter, togglePin, delete
    case spaceDown, spaceUp
    case optionUp, optionDown, pageUp, pageDown
    case click(UUID), slot(Int, plainText: Bool), copy(hasSelection: Bool)
}

public enum QuickPanelEffect: Sendable, Equatable {
    case passThrough, handled, open, dismiss, openSettings
    case paste(UUID, PasteAction, forcePaste: Bool = false)
    case setPinned(UUID, Bool), delete(UUID), confirmDelete(UUID)
    case scrollPreview(up: Bool)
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
    public private(set) var selectedID: UUID? {
        didSet { if oldValue != selectedID { preview.selectionChanged() } }
    }

    public private(set) var isKeyboardNavigating = true
    private var lastPointer: CGPoint?
    private var userSelected = false
    public private(set) var counts: [ClipFilter: Int] = [:]
    public private(set) var slots: [UUID] = []
    public var filter = ClipFilter.all {
        didSet { if oldValue != filter { clearResults() } }
    }

    public var query = "" {
        didSet { if oldValue != query { clearResults() } }
    }

    public var isSearching: Bool { query.contains { !$0.isWhitespace } }

    public let preview: PanelPreviewState

    public init(clock: any Clock, scheduler: any Scheduler) {
        preview = PanelPreviewState(clock: clock, scheduler: scheduler)
    }

    public func open(pointer: CGPoint? = nil, preferences: AppPreferences = AppPreferences()) {
        self.preferences = preferences
        isKeyboardNavigating = true
        lastPointer = pointer
        phase = .toggle
    }

    @discardableResult
    public func hotKeyDown(pointer: CGPoint? = nil, preferences: AppPreferences = AppPreferences()) -> QuickPanelEffect {
        switch phase {
        case .closed:
            open(pointer: pointer, preferences: preferences)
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
        return cycling && !hasMarkedText && !characterPickerVisible ? paste(.original) : .handled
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
        switch key {
        case .up, .controlP: move(by: -1, pointer: pointer)
        case .down, .controlN: move(by: 1, pointer: pointer)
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
            close()
            return .dismiss
        case .settings:
            close()
            return .openSettings
        case .spaceDown:
            guard query.isEmpty, selectedID != nil else { return .passThrough }
            preview.spaceDown()
        case .spaceUp: return preview.spaceUp()
        case .optionUp, .optionDown, .pageUp, .pageDown:
            guard preview.mode != .hidden else { return .passThrough }
            return .scrollPreview(up: key == .optionUp || key == .pageUp)
        case .enter: return paste(.original)
        case .shiftEnter: return paste(.plainText)
        case .commandEnter:
            guard preferences.defaultPaste == .copyOnly else { return .passThrough }
            return paste(.original, forcePaste: true)
        case let .copy(hasSelection):
            return hasSelection ? .passThrough : paste(.copyOnly)
        case let .slot(number, plainText):
            guard number >= 1, number <= slots.count else { return .handled }
            selectedID = slots[number - 1]
            return paste(plainText ? .plainText : .original)
        case let .click(id):
            guard hits.contains(where: { $0.id == id }) else { return .handled }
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
        switch key {
        case .togglePin:
            userSelected = true
            selectedID = id
            return .setPinned(id, !hit.isPinned)
        case .delete: return hit.isPinned ? .confirmDelete(id) : .delete(id)
        default: return .passThrough
        }
    }

    private func paste(_ action: PasteAction, forcePaste: Bool = false) -> QuickPanelEffect {
        guard let selectedID else { return .handled }
        return .paste(selectedID, action, forcePaste: forcePaste)
    }

    private func move(by delta: Int, pointer: CGPoint?) {
        preview.cancelHover()
        isKeyboardNavigating = true
        if let pointer { lastPointer = pointer }
        guard let index = hits.firstIndex(where: { $0.id == selectedID }) else { return }
        userSelected = true
        selectedID = hits[(index + delta + hits.count) % hits.count].id
    }

    public func hover(_ id: UUID, at point: CGPoint, previewFrame: CGRect? = nil) {
        guard isVisible, !isKeyboardNavigating || lastPointer != point,
              hits.contains(where: { $0.id == id }) else { return }
        let previous = lastPointer
        lastPointer = point
        isKeyboardNavigating = false
        if preview.isAiming(from: previous, through: point, toward: previewFrame) { return }
        userSelected = true
        selectedID = id
        if preferences.previewTrigger == .spaceAndHover { preview.hover() }
    }

    public func leaveRow(_ id: UUID) {
        if selectedID == id { preview.cancelHover() }
    }

    public func cacheFullImage(_ image: CGImage, for id: UUID) {
        guard isVisible, preview.mode != .hidden, selectedID == id else { return }
        preview.fullImage = image
    }

    public func apply(_ results: ClipSearchResults, query: String, filter: ClipFilter) {
        guard isVisible, self.query == query, self.filter == filter else { return }
        hits = results.hits
        if hits.isEmpty { preview.dismiss() }
        counts = results.counts
        let searching = isSearching
        slots = hits.lazy.filter { searching || !$0.isPinned }.prefix(9).map(\.id)
        if userSelected, hits.contains(where: { $0.id == selectedID }) { return }
        selectedID = slots.first ?? hits.first?.id
    }

    public func close() {
        preview.dismiss()
        phase = .closed
        filter = .all
        query = ""
        clearResults()
    }

    private func clearResults() {
        preview.cancelSpace()
        hits = []
        slots = []
        counts = [:]
        selectedID = nil
        userSelected = false
        isKeyboardNavigating = true
    }
}
