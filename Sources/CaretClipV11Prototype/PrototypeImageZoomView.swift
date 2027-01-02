import AppKit
import CoreGraphics
import ImageIO
import QuartzCore
import SwiftUI

// MARK: - Fixed ImageIO Decoder (#36 + #40: fixes 10,000px truncation, 3.5x faster, 36M px cap, DecodeToSDR)

enum PrototypeImageDecoder {
    private static let maxTotalPixels: Double = 36_000_000

    struct DecodedPreviewImage: @unchecked Sendable {
        let cgImage: CGImage
        let originalPixelSize: CGSize
        let decodedPixelSize: CGSize
        let hasAlpha: Bool
        let elapsedMs: Double
        let pathUsed: String
    }

    static func decode(_ data: Data) -> DecodedPreviewImage? {
        let start = CFAbsoluteTimeGetCurrent()
        let baseOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, baseOpts as CFDictionary) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, baseOpts as CFDictionary) as? [CFString: Any] ?? [:]
        let rawW = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let rawH = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let swapped = orientation >= 5 && orientation <= 8
        let origW = swapped ? rawH : rawW
        let origH = swapped ? rawW : rawH
        guard origW > 0, origH > 0 else { return nil }

        let totalPixels = origW * origH
        let needsDownsample = totalPixels > maxTotalPixels
        let needsTransform = orientation != 1

        let cgImage: CGImage?
        let pathUsed: String
        if !needsDownsample && !needsTransform {
            var opts: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if #available(macOS 14.0, *) {
                opts[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToSDR
            }
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, opts as CFDictionary)
            pathUsed = "CreateImageAtIndex (1:1)"
        } else {
            let scale = needsDownsample ? sqrt(maxTotalPixels / totalPixels) : 1.0
            let maxSide = max(1, Int((max(origW, origH) * scale).rounded(.down)))
            var opts: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
            ]
            if #available(macOS 14.0, *) {
                opts[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToSDR
            }
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
            pathUsed = "CreateThumbnail(max=\(maxSide))"
        }

        guard let cgImage else { return nil }
        let alphaInfo = cgImage.alphaInfo
        let hasAlpha = alphaInfo != .none && alphaInfo != .noneSkipFirst && alphaInfo != .noneSkipLast
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        return DecodedPreviewImage(
            cgImage: cgImage,
            originalPixelSize: CGSize(width: origW, height: origH),
            decodedPixelSize: CGSize(width: cgImage.width, height: cgImage.height),
            hasAlpha: hasAlpha,
            elapsedMs: elapsedMs,
            pathUsed: pathUsed
        )
    }
}

// MARK: - AppKit Zoomable Image View (NSScrollView + CenteredClipView + wantsUpdateLayer CALayer)

struct PrototypeImageZoomView: NSViewRepresentable {
    let clipID: UUID
    let decoded: PrototypeImageDecoder.DecodedPreviewImage
    let zoomCommandToken: Int
    let zoomCommand: ImageZoomCommand?
    let scrollCommandToken: Int
    let scrollCommand: PreviewScrollCommand?
    let onRegisterScrollView: (PrototypeZoomScrollView?) -> Void
    let onZoomMetricsChanged: (Int, Bool, Bool, String) -> Void
    let onInteractionChanged: (Bool) -> Void
    let onUserActivelyInteracted: (String) -> Void
    let onMagnifyEvent: (String, Bool) -> Void
    let onMomentumBlocked: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PrototypeZoomScrollView {
        let scroll = PrototypeZoomScrollView()
        let clipView = PrototypeCenteredClipView()
        clipView.drawsBackground = false
        scroll.contentView = clipView
        scroll.drawsBackground = false
        scroll.allowsMagnification = true
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.usesPredominantAxisScrolling = false
        scroll.horizontalScrollElasticity = .automatic
        scroll.verticalScrollElasticity = .automatic

        let docView = PrototypeLayerImageView()
        scroll.documentView = docView
        scroll.onZoomMetricsChanged = onZoomMetricsChanged
        scroll.onInteractionChanged = onInteractionChanged
        scroll.onUserActivelyInteracted = onUserActivelyInteracted
        scroll.onMagnifyEvent = onMagnifyEvent
        scroll.onMomentumBlocked = onMomentumBlocked

        context.coordinator.scrollView = scroll
        onRegisterScrollView(scroll)
        return scroll
    }

    func updateNSView(_ scroll: PrototypeZoomScrollView, context: Context) {
        scroll.onZoomMetricsChanged = onZoomMetricsChanged
        scroll.onInteractionChanged = onInteractionChanged
        scroll.onUserActivelyInteracted = onUserActivelyInteracted
        scroll.onMagnifyEvent = onMagnifyEvent
        scroll.onMomentumBlocked = onMomentumBlocked

        if context.coordinator.lastClipID != clipID {
            context.coordinator.lastClipID = clipID
            scroll.configure(decoded: decoded)
        }
        if context.coordinator.lastZoomToken != zoomCommandToken, let cmd = zoomCommand {
            context.coordinator.lastZoomToken = zoomCommandToken
            scroll.performZoomCommand(cmd)
        }
        if context.coordinator.lastScrollToken != scrollCommandToken, let cmd = scrollCommand {
            context.coordinator.lastScrollToken = scrollCommandToken
            scroll.performScrollCommand(cmd)
        }
    }

    static func dismantleNSView(_ scroll: PrototypeZoomScrollView, coordinator: Coordinator) {
        scroll.tearDownTexture()
        coordinator.scrollView = nil
    }

    final class Coordinator {
        weak var scrollView: PrototypeZoomScrollView?
        var lastClipID: UUID?
        var lastZoomToken = 0
        var lastScrollToken = 0
    }
}

final class PrototypeCenteredClipView: NSClipView {
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        let docFrame = doc.frame
        if rect.width > docFrame.width {
            rect.origin.x = docFrame.minX - (rect.width - docFrame.width) / 2.0
        }
        if rect.height > docFrame.height {
            rect.origin.y = docFrame.minY - (rect.height - docFrame.height) / 2.0
        }
        return rect
    }
}

final class PrototypeLayerImageView: NSView {
    private let checkerboardLayer = CALayer()
    private let imageLayer = CALayer()
    private var currentImage: CGImage?
    private var showsCheckerboard = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func makeBackingLayer() -> CALayer {
        let root = CALayer()
        root.masksToBounds = false
        checkerboardLayer.isHidden = true
        imageLayer.contentsGravity = .resize
        imageLayer.minificationFilter = .trilinear
        imageLayer.magnificationFilter = .linear
        imageLayer.borderWidth = 0.5
        root.addSublayer(checkerboardLayer)
        root.addSublayer(imageLayer)
        return root
    }

    func setImage(_ image: CGImage?, hasAlpha: Bool, logicalSize: CGSize, backingScale: CGFloat) {
        currentImage = image
        showsCheckerboard = hasAlpha
        frame = NSRect(origin: .zero, size: logicalSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        imageLayer.contentsScale = backingScale
        imageLayer.contents = image
        imageLayer.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
        checkerboardLayer.frame = bounds
        checkerboardLayer.isHidden = !hasAlpha
        if hasAlpha {
            checkerboardLayer.backgroundColor = Self.checkerboardColor(tile: 8).cgColor
        } else {
            checkerboardLayer.backgroundColor = nil
        }
        CATransaction.commit()
    }

    func clearTexture() {
        currentImage = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = nil
        checkerboardLayer.backgroundColor = nil
        CATransaction.commit()
        CATransaction.flush()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        checkerboardLayer.frame = bounds
        CATransaction.commit()
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
        if showsCheckerboard {
            checkerboardLayer.backgroundColor = Self.checkerboardColor(tile: 8).cgColor
        }
        CATransaction.commit()
    }

    private static func checkerboardColor(tile: CGFloat) -> NSColor {
        let size = NSSize(width: tile * 2, height: tile * 2)
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor.labelColor.withAlphaComponent(0.045).setFill()
            rect.fill()
            NSColor.labelColor.withAlphaComponent(0.10).setFill()
            NSRect(x: 0, y: 0, width: tile, height: tile).fill()
            NSRect(x: tile, y: tile, width: tile, height: tile).fill()
            return true
        }
        return NSColor(patternImage: img)
    }
}

final class PrototypeZoomScrollView: NSScrollView {
    var onZoomMetricsChanged: ((Int, Bool, Bool, String) -> Void)?
    var onInteractionChanged: ((Bool) -> Void)?
    var onUserActivelyInteracted: ((String) -> Void)?
    var onMagnifyEvent: ((String, Bool) -> Void)?
    var onMomentumBlocked: (() -> Void)?

    private var originalPixelSize: CGSize = .zero
    private var decodedImage: PrototypeImageDecoder.DecodedPreviewImage?
    private var defaultScale: CGFloat = 1.0
    private var fitAllScale: CGFloat = 1.0
    private var isPortraitLong = false
    private var hasUserAdjusted = false
    private var needsInitialFraming = false
    private var lastViewportSize: CGSize = .zero
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSScrollView.willStartLiveMagnifyNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hasUserAdjusted = true
                self?.onInteractionChanged?(true)
                self?.onUserActivelyInteracted?("触控板捏合")
            }
        })
        observers.append(nc.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onInteractionChanged?(false)
                self?.publishMetrics()
            }
        })
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func configure(decoded: PrototypeImageDecoder.DecodedPreviewImage) {
        decodedImage = decoded
        originalPixelSize = decoded.originalPixelSize
        hasUserAdjusted = false
        needsInitialFraming = true
        applyLogicalDocumentSize()
        applyInitialFramingIfReady()
    }

    func tearDownTexture() {
        (documentView as? PrototypeLayerImageView)?.clearTexture()
        documentView = nil
        CATransaction.flush()
    }

    private var currentBackingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    private func applyLogicalDocumentSize() {
        guard let decoded = decodedImage, let docView = documentView as? PrototypeLayerImageView else { return }
        let scale = max(1.0, currentBackingScale)
        let logical = CGSize(width: decoded.originalPixelSize.width / scale, height: decoded.originalPixelSize.height / scale)
        docView.setImage(decoded.cgImage, hasAlpha: decoded.hasAlpha, logicalSize: logical, backingScale: scale)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard decodedImage != nil else { return }
        applyLogicalDocumentSize()
        if !hasUserAdjusted {
            needsInitialFraming = true
            applyInitialFramingIfReady()
        } else {
            recomputeScalesOnly()
            publishMetrics()
        }
    }

    override func layout() {
        super.layout()
        let vp = contentView.frame.size
        guard vp.width > 10, vp.height > 10 else { return }
        if needsInitialFraming {
            applyInitialFramingIfReady()
            lastViewportSize = vp
            return
        }
        if abs(vp.width - lastViewportSize.width) > 0.5 || abs(vp.height - lastViewportSize.height) > 0.5 {
            lastViewportSize = vp
            if !hasUserAdjusted {
                applyInitialFramingIfReady()
            } else {
                // Rule from #40: dynamic height change keeps user magnification & center, updates minMagnification.
                recomputeScalesOnly()
                publishMetrics()
            }
        }
    }

    private func recomputeScalesOnly() {
        let vp = contentView.frame.size
        guard vp.width > 20, vp.height > 20, let doc = documentView else { return }
        let docW = max(1, doc.frame.width)
        let docH = max(1, doc.frame.height)
        fitAllScale = min((vp.width - 16) / docW, (vp.height - 16) / docH, 1.0)
        let fitWidthScale = min(vp.width / docW, 1.0)
        let aspect = originalPixelSize.height / max(1, originalPixelSize.width)
        isPortraitLong = (aspect > 1.6) && (docH * fitWidthScale > 1.25 * vp.height)
        defaultScale = isPortraitLong ? fitWidthScale : fitAllScale
        minMagnification = min(fitAllScale, 1.0)
        maxMagnification = 4.0
    }

    private func applyInitialFramingIfReady() {
        let vp = contentView.frame.size
        guard vp.width > 20, vp.height > 20, documentView != nil else { return }
        needsInitialFraming = false
        recomputeScalesOnly()
        magnification = defaultScale
        if isPortraitLong {
            contentView.scroll(to: CGPoint(x: 0, y: 0))
            reflectScrolledClipView(contentView)
        } else {
            centerDocumentInViewport()
        }
        publishMetrics()
    }

    private func centerDocumentInViewport() {
        guard let doc = documentView else { return }
        let vis = contentView.bounds
        let x = (doc.frame.width - vis.width) / 2.0
        let y = (doc.frame.height - vis.height) / 2.0
        contentView.scroll(to: CGPoint(x: x, y: y))
        reflectScrolledClipView(contentView)
    }

    private func viewportCenterInDocument() -> CGPoint {
        let vis = contentView.bounds
        return CGPoint(x: vis.midX, y: vis.midY)
    }

    func performZoomCommand(_ cmd: ImageZoomCommand) {
        hasUserAdjusted = true
        onUserActivelyInteracted?("缩放控制")
        let anchor = viewportCenterInDocument()
        switch cmd {
        case .zoomIn:
            let next = snappedScale(magnification * 1.25)
            setMagnification(min(maxMagnification, next), centeredAt: anchor)
        case .zoomOut:
            let next = snappedScale(magnification / 1.25)
            setMagnification(max(minMagnification, next), centeredAt: anchor)
        case .toggleDefaultAnd100:
            toggleDefaultAndDetail(centeredAt: anchor)
        case .resetToDefault:
            setMagnification(defaultScale, centeredAt: anchor)
            hasUserAdjusted = false
        }
        publishMetrics()
    }

    func performScrollCommand(_ cmd: PreviewScrollCommand) {
        guard let doc = documentView else { return }
        hasUserAdjusted = true
        onUserActivelyInteracted?("键盘滚图")
        let vis = contentView.bounds
        let step: CGFloat = switch cmd {
        case .lineUp: -96 / max(0.01, magnification)
        case .lineDown: 96 / max(0.01, magnification)
        case .pageUp: -(vis.height * 0.85)
        case .pageDown: vis.height * 0.85
        }
        let maxY = max(0, doc.frame.height - vis.height)
        let targetY = min(maxY, max(0, vis.origin.y + step))
        contentView.scroll(to: CGPoint(x: vis.origin.x, y: targetY))
        reflectScrolledClipView(contentView)
    }

    private func toggleDefaultAndDetail(centeredAt point: CGPoint) {
        let target: CGFloat
        if abs(magnification - defaultScale) < 0.03 {
            target = defaultScale >= 0.92 ? 2.0 : 1.0
        } else {
            target = defaultScale
        }
        setMagnification(min(maxMagnification, max(minMagnification, target)), centeredAt: point)
    }

    private func snappedScale(_ raw: CGFloat) -> CGFloat {
        for snap in [1.0, defaultScale] {
            if abs(raw - snap) / max(0.01, snap) <= 0.08 {
                return snap
            }
        }
        return raw
    }

    private var canPanImage: Bool {
        guard let doc = documentView else { return false }
        let vis = contentView.bounds
        return doc.frame.width > vis.width + 1 || doc.frame.height > vis.height + 1
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if canPanImage {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags.contains(.command) {
            // Strict #36 + #40 momentumPhase guard!
            guard event.momentumPhase.isEmpty else {
                onMomentumBlocked?()
                return
            }
            hasUserAdjusted = true
            onUserActivelyInteracted?("⌘+滚轮缩放")
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.008 : event.scrollingDeltaY * 0.08
            guard abs(delta) > 0.0001 else { return }
            let factor = exp(delta)
            let next = min(maxMagnification, max(minMagnification, magnification * factor))
            let locInDoc = documentView?.convert(event.locationInWindow, from: nil) ?? viewportCenterInDocument()
            setMagnification(next, centeredAt: locInDoc)
            publishMetrics()
            return
        }
        if !event.phase.isEmpty || abs(event.scrollingDeltaY) > 0.5 || abs(event.scrollingDeltaX) > 0.5 {
            hasUserAdjusted = true
            onUserActivelyInteracted?("滚轮平移")
        }
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        handleMagnify(event, route: "直达 ScrollView")
    }

    override func smartMagnify(with event: NSEvent) {
        handleSmartMagnify(event, route: "直达 ScrollView")
    }

    func handleForwardedMagnify(_ event: NSEvent) {
        handleMagnify(event, route: "LocalMonitor 转发")
    }

    func handleForwardedSmartMagnify(_ event: NSEvent) {
        handleSmartMagnify(event, route: "LocalMonitor 转发")
    }

    private func cursorLocationInDocument(from event: NSEvent) -> CGPoint {
        if event.window === window {
            return documentView?.convert(event.locationInWindow, from: nil) ?? viewportCenterInDocument()
        }
        if let window, let doc = documentView {
            let ptInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            return doc.convert(ptInWindow, from: nil)
        }
        return viewportCenterInDocument()
    }

    private func handleMagnify(_ event: NSEvent, route: String) {
        hasUserAdjusted = true
        onUserActivelyInteracted?("触控板捏合")
        onMagnifyEvent?(route, false)
        if event.phase == .began { onInteractionChanged?(true) }
        if event.phase == .ended || event.phase == .cancelled { onInteractionChanged?(false) }
        let next = min(maxMagnification, max(minMagnification, magnification * (1.0 + event.magnification)))
        let locInDoc = cursorLocationInDocument(from: event)
        setMagnification(next, centeredAt: locInDoc)
        publishMetrics()
    }

    private func handleSmartMagnify(_ event: NSEvent, route: String) {
        hasUserAdjusted = true
        onUserActivelyInteracted?("智能双击缩放")
        onMagnifyEvent?(route, true)
        let locInDoc = cursorLocationInDocument(from: event)
        toggleDefaultAndDetail(centeredAt: locInDoc)
        publishMetrics()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            hasUserAdjusted = true
            onUserActivelyInteracted?("双击缩放")
            let locInDoc = documentView?.convert(event.locationInWindow, from: nil) ?? viewportCenterInDocument()
            toggleDefaultAndDetail(centeredAt: locInDoc)
            publishMetrics()
            return
        }
        guard canPanImage, let window else {
            super.mouseDown(with: event)
            return
        }

        hasUserAdjusted = true
        onInteractionChanged?(true)
        onUserActivelyInteracted?("左键拖拽平移")
        NSCursor.closedHand.push()
        var lastPoint = contentView.convert(event.locationInWindow, from: nil)

        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .greatestFiniteMagnitude, mode: .eventTracking) { [weak self] nextEvent, stop in
            guard let self, let nextEvent else {
                stop.pointee = true
                return
            }
            if nextEvent.type == .leftMouseUp {
                stop.pointee = true
                return
            }
            let current = self.contentView.convert(nextEvent.locationInWindow, from: nil)
            let dx = current.x - lastPoint.x
            let dy = current.y - lastPoint.y
            lastPoint = current
            var origin = self.contentView.bounds.origin
            origin.x -= dx
            origin.y -= dy
            let constrained = self.contentView.constrainBoundsRect(NSRect(origin: origin, size: self.contentView.bounds.size))
            self.contentView.scroll(to: constrained.origin)
            self.reflectScrolledClipView(self.contentView)
        }

        NSCursor.pop()
        onInteractionChanged?(false)
    }

    private func publishMetrics() {
        window?.invalidateCursorRects(for: self)
        let percent = Int((magnification * 100.0).rounded())
        let canIn = magnification < maxMagnification - 0.01
        let canOut = magnification > minMagnification + 0.01
        let framing = isPortraitLong
            ? "Fit Width 顶对齐 (def=\(Int((defaultScale * 100).rounded()))%)"
            : "Fit All 居中 (def=\(Int((defaultScale * 100).rounded()))%)"
        onZoomMetricsChanged?(percent, canIn, canOut, framing)
    }
}
