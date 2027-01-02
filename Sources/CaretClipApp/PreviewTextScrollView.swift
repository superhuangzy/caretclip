import AppKit
import CaretClipCore

@Observable
final class PreviewTextScrollView: NSScrollView {
    let textView: NSTextView = PreviewTextView(usingTextLayoutManager: true)
    private var highlights: PreviewHighlights?
    private var current = 0
    private var searchable: String?
    private var freeText: String?
    private var search: Task<Void, Never>?
    private var pendingRange: NSRange?

    private var total: String {
        guard let highlights else { return "" }
        return String(highlights.matches.count) + (highlights.isCapped ? "+" : "")
    }

    var matchCount: String? { highlights == nil ? nil : "\(current + 1)/\(total)" }
    var matchDescription: String { L10n.string("panel.matchCount", current + 1, total) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.frame = contentView.bounds
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        documentView = textView
    }

    required init?(coder _: NSCoder) { nil }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        if let range = pendingRange, !contentView.bounds.isEmpty {
            pendingRange = nil
            center(range)
        }
    }

    func display(_ text: PreviewText, query: SearchQuery) {
        let polling = text.isFileList && searchable != nil
        let preserve = polling && freeText == query.freeText && highlights != nil
        let position = contentView.bounds.origin
        searchable = text.searchable
        textView.textStorage?.setAttributedString(text.document)
        if polling {
            contentView.scroll(to: position)
            reflectScrolledClipView(contentView)
        } else {
            textView.scrollToBeginningOfDocument(nil)
        }
        freeText = nil
        find(query, preserve: preserve)
    }

    func cancelFind() {
        search?.cancel()
        search = nil
        highlights = nil
        pendingRange = nil
        textView.textLayoutManager?.renderingAttributesValidator = nil
        updateRendering()
    }

    func find(_ query: SearchQuery, preserve: Bool = false) {
        let term = query.hasFreeTerms ? query.freeText : ""
        guard term != freeText else { return }
        freeText = term
        cancelFind()
        guard !term.isEmpty, let searchable else { return }
        search = Task { [weak self] in
            let result = await PreviewText.matches(searchable, terms: query.highlightTerms)
            guard !Task.isCancelled, let self, freeText == term else { return }
            highlight(result, preserve: preserve)
        }
    }

    func jump(_ shortcut: PreviewShortcut) {
        guard let matches = highlights?.matches, !matches.isEmpty else { return }
        switch shortcut {
        case .nextMatch: current = (current + 1) % matches.count
        case .previousMatch: current = (current + matches.count - 1) % matches.count
        default: return
        }
        updateRendering()
    }

    func highlight(_ highlights: PreviewHighlights, preserve: Bool = false) {
        guard let layout = textView.textLayoutManager, let storage = textView.textContentStorage else { return }
        guard !highlights.matches.isEmpty else { return cancelFind() }
        self.highlights = highlights
        current = preserve ? min(current, highlights.matches.count - 1) : 0
        // Discrete matches can interleave with other hits, even within the same paragraph.
        let fragments = highlights.matches.enumerated().flatMap { index, match in
            match.ranges.map { (range: $0, match: index) }
        }.sorted { $0.range.location < $1.range.location }
        let secondary = NSColor(srgbRed: 1, green: 0.92, blue: 0.7, alpha: 1)
        layout.renderingAttributesValidator = { [weak self, weak storage] manager, fragment in
            guard let self, let storage else { return }
            let start = storage.documentRange.location
            let lower = storage.offset(from: start, to: fragment.rangeInElement.location)
            let upper = storage.offset(from: start, to: fragment.rangeInElement.endLocation)
            guard lower >= 0, upper > lower else { return }
            var first = 0
            var end = fragments.count
            while first < end {
                let mid = (first + end) / 2
                if fragments[mid].range.upperBound <= lower { first = mid + 1 }
                else { end = mid }
            }
            for piece in fragments[first...] {
                guard piece.range.location < upper else { break }
                let overlap = NSIntersectionRange(piece.range, NSRange(lower ..< upper))
                guard let range = storage.textRange(overlap) else { continue }
                let color = piece.match == current ? NSColor.findHighlightColor : secondary
                manager.addRenderingAttribute(.backgroundColor, value: color, for: range)
                manager.addRenderingAttribute(.foregroundColor, value: NSColor.black, for: range)
            }
        }
        updateRendering(reveal: !preserve)
    }

    private func updateRendering(reveal: Bool = true) {
        guard let layout = textView.textLayoutManager, let storage = textView.textContentStorage else { return }
        layout.invalidateRenderingAttributes(for: storage.documentRange)
        textView.needsDisplay = true
        guard let matches = highlights?.matches, !matches.isEmpty else { return }
        if reveal { center(matches[current].first) }
        // AppKit can reuse visible fragments after invalidation without calling the validator again.
        if let viewport = layout.textViewportLayoutController.viewportRange {
            layout.enumerateTextLayoutFragments(from: viewport.location) { fragment in
                guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else { return false }
                layout.renderingAttributesValidator?(layout, fragment)
                return true
            }
        }
    }

    private func center(_ range: NSRange) {
        guard !contentView.bounds.isEmpty else {
            pendingRange = range
            return
        }
        guard let layout = textView.textLayoutManager, let hit = textView.textContentStorage?.textRange(range) else { return }
        // Anchor the noncontiguous viewport before using the document height to clamp the target.
        layout.ensureLayout(for: hit)
        textView.scrollRangeToVisible(range)
        layout.textViewportLayoutController.layoutViewport()
        var rect = CGRect.null
        layout.enumerateTextSegments(in: hit, type: .standard, options: .rangeNotRequired) { _, frame, _, _ in
            rect = rect.union(frame)
            return true
        }
        guard !rect.isNull else { return }
        let height = contentView.bounds.height
        let y = rect.midY + textView.textContainerOrigin.y - height / 2
        contentView.scroll(to: CGPoint(x: 0, y: max(0, min(y, textView.frame.height - height))))
        reflectScrolledClipView(contentView)
        layout.textViewportLayoutController.layoutViewport()
        textView.showFindIndicator(for: range)
    }
}

private final class PreviewTextView: NSTextView {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

private extension NSTextContentStorage {
    func textRange(_ range: NSRange) -> NSTextRange? {
        guard let start = location(documentRange.location, offsetBy: range.location),
              let end = location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }
}
