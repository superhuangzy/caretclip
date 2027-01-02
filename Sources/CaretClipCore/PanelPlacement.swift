import Foundation

public extension ClipMatch {
    static let sectionHeight: CGFloat = 20

    func rowHeight(filter: ClipFilter) -> CGFloat {
        guard kind == .image else { return 28 }
        return filter == .images ? 60 : 48
    }
}

package extension Sequence<ClipMatch> {
    func listHeight(filter: ClipFilter, hasSection: Bool) -> CGFloat {
        var height = 8 + (hasSection ? ClipMatch.sectionHeight : 0)
        for hit in self {
            height += hit.rowHeight(filter: filter)
            if height >= 316 { return 316 }
        }
        return Swift.max(110, height)
    }
}

public extension QuickPanelState {
    var recentSectionID: UUID? { !isSearching && hits.first?.isPinned == true ? slots.first : nil }

    func panelSize(capture: CaptureState, access: AccessibilityAccessState) -> CGSize {
        let list = hits.listHeight(filter: filter, hasSection: recentSectionID != nil)
        let bannerCount = [capture != .active, preferences.showsAccessBanner(access), pendingDeletion != nil].filter(\.self).count
        return CGSize(width: 340, height: 62 + list + 26 + CGFloat(bannerCount) * 28)
    }
}

public extension PanelPlacement {
    var sidePreviewFrame: CGRect {
        previewFrame(size: CGSize(width: 348, height: min(410, max(280, frame.height))))
    }
}

public struct PanelScreen: Sendable {
    public let frame: CGRect
    public let visibleFrame: CGRect

    public init(frame: CGRect, visibleFrame: CGRect) {
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

private extension PlacementAnchor {
    var rect: CGRect {
        switch self {
        case let .caret(rect), let .compactControl(rect), let .statusItem(rect), let .center(rect): rect
        case let .pointer(point): CGRect(origin: point, size: .zero)
        }
    }
}

public struct PanelPlacement: Sendable {
    public let anchor: PlacementAnchor
    public private(set) var frame: CGRect
    private let bounds: CGRect
    private let above: Bool

    @MainActor
    public static func resolve(
        strategy: PlacementStrategy, probe: any AccessibilityProbe, screens: [PanelScreen],
        pointer: CGPoint?, size: CGSize, activeWindow: CGRect? = nil, statusItem: CGRect? = nil
    ) async -> PanelPlacement? {
        func screen(at point: CGPoint) -> PanelScreen? {
            screens.first { $0.frame.contains(point) }
        }
        func centered(on rect: CGRect, screen: PanelScreen) -> PanelPlacement {
            PanelPlacement(anchor: .center(rect), screen: screen, size: size)
        }
        guard let current = pointer.flatMap(screen(at:)) ?? screens.first else { return nil }
        if strategy == .screenCenter { return centered(on: current.visibleFrame, screen: current) }
        if strategy == .statusItem, let statusItem, !statusItem.isEmpty,
           let target = screen(at: CGPoint(x: statusItem.midX, y: statusItem.midY))
        {
            return PanelPlacement(anchor: .statusItem(statusItem), screen: target, size: size)
        }
        func position(_ ax: CGRect?, zero: PanelScreen, caret: Bool) -> PanelPlacement? {
            guard var rect = ax, rect.size.width >= 0, rect.size.height > 0,
                  caret || (rect.width > 0 && rect.height <= 80) else { return nil }
            rect.origin.y = zero.frame.height - rect.maxY
            let point = CGPoint(x: rect.minX, y: rect.midY)
            guard let screen = screen(at: point) else { return nil }
            return PanelPlacement(anchor: caret ? .caret(rect) : .compactControl(rect), screen: screen, size: size)
        }
        if strategy == .caretFirst, probe.axTrusted, !probe.isSecureEventInputEnabled,
           let zero = screens.first(where: { $0.frame.origin == .zero })
        {
            let element = await probe.focusedElement()
            if !element.isSecure, !probe.isSecureEventInputEnabled,
               let placement = position(element.caret, zero: zero, caret: true)
               ?? position(element.control, zero: zero, caret: false)
            {
                return placement
            }
        }
        if let pointer, current.frame.contains(pointer) {
            return PanelPlacement(anchor: .pointer(pointer), screen: current, size: size)
        }
        if let activeWindow, !activeWindow.isEmpty, let target = screen(at: CGPoint(x: activeWindow.midX, y: activeWindow.midY)) {
            return centered(on: activeWindow, screen: target)
        }
        return centered(on: current.visibleFrame, screen: current)
    }

    public init(anchor: PlacementAnchor, screen: PanelScreen, size: CGSize) {
        self.anchor = anchor
        let rect = anchor.rect
        bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let width = min(size.width, bounds.width)
        let x: CGFloat
        above = rect.minY - 6 - size.height < bounds.minY
        if case .center = anchor {
            x = rect.midX - width / 2
        } else {
            x = rect.minX
        }
        frame = CGRect(x: min(max(x, bounds.minX), bounds.maxX - width), y: 0, width: width, height: size.height)
        resize(height: size.height)
    }

    public mutating func resize(height: CGFloat) {
        frame.size.height = min(bounds.height, max(0, height))
        let y: CGFloat = if case let .center(rect) = anchor {
            rect.midY - frame.height / 2
        } else {
            above ? anchor.rect.maxY + 6 : anchor.rect.minY - 6 - frame.height
        }
        frame.origin.y = min(max(y, bounds.minY), bounds.maxY - frame.height)
    }

    public func previewFrame(size: CGSize) -> CGRect {
        let right = bounds.maxX - frame.maxX - 8
        let left = frame.minX - bounds.minX - 8
        let width = min(size.width, max(left, right))
        if width <= 0 {
            let top = bounds.maxY - frame.maxY - 8
            let bottom = frame.minY - bounds.minY - 8
            let height = max(0, min(size.height, max(top, bottom)))
            let y = top >= bottom ? frame.maxY + 8 : frame.minY - 8 - height
            return CGRect(x: frame.minX, y: y, width: min(size.width, frame.width), height: height)
        }
        let height = min(size.height, bounds.height)
        let x = right >= width ? frame.maxX + 8 : frame.minX - 8 - width
        let y = min(max(frame.maxY - height, bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
