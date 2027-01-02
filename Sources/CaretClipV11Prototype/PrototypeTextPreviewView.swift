import AppKit
import SwiftUI

// MARK: - TextKit 2 Highlight & Two-Phase Exact Centering Preview View (#36 + #39)

struct PrototypeTextPreviewView: NSViewRepresentable {
    let documentToken: String
    let attributedText: NSAttributedString
    let matchRanges: [NSRange]
    let activeMatchIndex: Int
    let freeQueryKey: String
    let findJumpToken: Int
    let scrollCommandToken: Int
    let scrollCommand: PreviewScrollCommand?
    let onRegisterTextView: (NSTextView?) -> Void
    let onScrollErrorMeasured: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PrototypeTextScrollView {
        let scroll = PrototypeTextScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        let textView = PrototypePreviewTextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        scroll.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.scrollView = scroll
        scroll.onLayoutReady = { [weak coordinator = context.coordinator] in
            coordinator?.consumePendingScrollIfNeeded()
        }
        context.coordinator.installValidator(on: textView)
        onRegisterTextView(textView)
        return scroll
    }

    func updateNSView(_ scroll: PrototypeTextScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        let coord = context.coordinator
        coord.onScrollErrorMeasured = onScrollErrorMeasured

        let docChanged = coord.lastDocumentToken != documentToken
        if docChanged {
            coord.lastDocumentToken = documentToken
            textView.textStorage?.setAttributedString(attributedText)
            if matchRanges.isEmpty {
                textView.scrollToBeginningOfDocument(nil)
            }
        }

        let highlightsChanged = coord.matchRanges != matchRanges || coord.activeMatchIndex != activeMatchIndex
        let queryChanged = coord.lastFreeQueryKey != freeQueryKey
        let jumpChanged = coord.lastFindJumpToken != findJumpToken

        coord.matchRanges = matchRanges
        coord.activeMatchIndex = activeMatchIndex
        coord.lastFreeQueryKey = freeQueryKey
        coord.lastFindJumpToken = findJumpToken

        if docChanged || highlightsChanged {
            if let tlm = textView.textLayoutManager, let tcs = textView.textContentStorage {
                tlm.invalidateRenderingAttributes(for: tcs.documentRange)
            }
            textView.needsDisplay = true
        }

        // Only auto-scroll on document change, freeQuery change, or explicit ⌘G/⇧⌘G jump (never snap back manual scroll!)
        if docChanged || queryChanged || jumpChanged {
            if !matchRanges.isEmpty, activeMatchIndex < matchRanges.count {
                coord.scrollAndCenter(matchRanges[activeMatchIndex])
            } else if docChanged {
                textView.scrollToBeginningOfDocument(nil)
            }
        }

        if coord.lastScrollCommandToken != scrollCommandToken, let cmd = scrollCommand {
            coord.lastScrollCommandToken = scrollCommandToken
            coord.performScrollCommand(cmd)
        }
    }

    static func dismantleNSView(_: PrototypeTextScrollView, coordinator: Coordinator) {
        coordinator.textView?.textLayoutManager?.renderingAttributesValidator = nil
        coordinator.textView = nil
        coordinator.scrollView = nil
    }

    @MainActor
    final class Coordinator {
        weak var textView: NSTextView?
        weak var scrollView: PrototypeTextScrollView?
        var lastDocumentToken = ""
        var lastFreeQueryKey = ""
        var lastFindJumpToken = 0
        var lastScrollCommandToken = 0
        var matchRanges: [NSRange] = []
        var activeMatchIndex = 0
        var pendingScrollRange: NSRange?
        var onScrollErrorMeasured: ((String) -> Void)?

        func installValidator(on textView: NSTextView) {
            guard let tlm = textView.textLayoutManager, let tcs = textView.textContentStorage else { return }
            tlm.renderingAttributesValidator = { [weak self, weak tcs] layoutManager, layoutFragment in
                guard let self, let tcs else { return }
                let docStart = tcs.documentRange.location
                let fragRange = layoutFragment.rangeInElement
                let fragStart = tcs.offset(from: docStart, to: fragRange.location)
                let fragEnd = tcs.offset(from: docStart, to: fragRange.endLocation)
                guard fragStart >= 0, fragEnd > fragStart else { return }

                // Binary search first range whose upperBound > fragStart
                let ranges = self.matchRanges
                guard !ranges.isEmpty else { return }
                var lo = 0
                var hi = ranges.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if ranges[mid].upperBound <= fragStart {
                        lo = mid + 1
                    } else {
                        hi = mid
                    }
                }
                var idx = lo
                while idx < ranges.count {
                    let r = ranges[idx]
                    if r.location >= fragEnd { break }
                    let clipLo = max(r.location, fragStart)
                    let clipHi = min(r.upperBound, fragEnd)
                    if clipHi > clipLo,
                       let startLoc = tcs.location(docStart, offsetBy: clipLo),
                       let endLoc = tcs.location(docStart, offsetBy: clipHi),
                       let textRange = NSTextRange(location: startLoc, end: endLoc)
                    {
                        if idx == self.activeMatchIndex {
                            // Forced paired findHighlightColor + black text (19.56:1 across Light/Dark & colored RTF!)
                            layoutManager.setRenderingAttributes([
                                .backgroundColor: NSColor.findHighlightColor,
                                .foregroundColor: NSColor.black,
                            ], for: textRange)
                        } else {
                            layoutManager.setRenderingAttributes([
                                .backgroundColor: NSColor.systemYellow.withAlphaComponent(0.32),
                            ], for: textRange)
                        }
                    }
                    idx += 1
                }
            }
        }

        func consumePendingScrollIfNeeded() {
            guard let pending = pendingScrollRange else { return }
            pendingScrollRange = nil
            scrollAndCenter(pending)
        }

        func scrollAndCenter(_ matchNSRange: NSRange) {
            guard let scrollView, let textView else { return }
            guard scrollView.contentView.bounds.height > 10 else {
                pendingScrollRange = matchNSRange
                return
            }
            guard let tlm = textView.textLayoutManager,
                  let tcs = textView.textContentStorage,
                  let start = tcs.location(tcs.documentRange.location, offsetBy: matchNSRange.location),
                  let end = tcs.location(start, offsetBy: matchNSRange.length),
                  let matchTextRange = NSTextRange(location: start, end: end)
            else { return }

            let t0 = CFAbsoluteTimeGetCurrent()
            // Phase 1: localized ensureLayout + scrollRangeToVisible + layoutViewport
            tlm.ensureLayout(for: matchTextRange)
            textView.scrollRangeToVisible(matchNSRange)
            tlm.textViewportLayoutController.layoutViewport()

            // Phase 2: exact segment rect + textContainerOrigin centering
            var segmentRect = CGRect.null
            tlm.enumerateTextSegments(in: matchTextRange, type: .standard, options: .rangeNotRequired) { _, rect, _, _ in
                segmentRect = segmentRect.union(rect)
                return true
            }
            guard !segmentRect.isNull else { return }
            let origin = textView.textContainerOrigin
            let rectInTextView = segmentRect.offsetBy(dx: origin.x, dy: origin.y)

            let clipView = scrollView.contentView
            let vpHeight = clipView.bounds.height
            let maxY = max(0, textView.frame.height - vpHeight)
            let targetY = min(maxY, max(0, rectInTextView.midY - vpHeight / 2.0))
            clipView.scroll(to: CGPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(clipView)
            tlm.textViewportLayoutController.layoutViewport()

            let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            let visMidY = clipView.bounds.midY
            let err = abs(rectInTextView.midY - visMidY)
            let clampedNote = (targetY == 0 || targetY == maxY) ? " (边界钳制)" : ""
            onScrollErrorMeasured?(String(format: "%.2f ms · 居中偏差 %.1f pt%@", elapsed, err, clampedNote))

            // Native macOS yellow pulse indicator after exact centering
            textView.showFindIndicator(for: matchNSRange)
        }

        func performScrollCommand(_ cmd: PreviewScrollCommand) {
            guard let scrollView, let textView else { return }
            let clip = scrollView.contentView
            let vp = clip.bounds.height
            let delta: CGFloat = switch cmd {
            case .lineUp: -96
            case .lineDown: 96
            case .pageUp: -(vp * 0.85)
            case .pageDown: vp * 0.85
            }
            let maxY = max(0, textView.frame.height - vp)
            let y = min(maxY, max(0, clip.bounds.origin.y + delta))
            clip.scroll(to: CGPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(clip)
        }
    }
}

final class PrototypeTextScrollView: NSScrollView {
    var onLayoutReady: (() -> Void)?
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        if contentView.bounds.height > 10 {
            onLayoutReady?()
        }
    }
}

final class PrototypePreviewTextView: NSTextView {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}
