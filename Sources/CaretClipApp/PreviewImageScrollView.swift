import AppKit
import CaretClipCore

@Observable
final class PreviewImageScrollView: NSScrollView {
    private var geometry: ImagePreviewGeometry?
    private let imageView = ImageDocumentView()
    private weak var input: QuickPanelInput?
    private var panel: QuickPanelState? { input?.panel }
    private var dragPoint: CGPoint?
    private var scrolling = false

    var originalPixelSize: CGSize? { imageView.image?.originalPixelSize }
    var zoomPercent: Int { Int(((geometry?.scale ?? 1) * 100).rounded()) }
    var zoomDescription: String { L10n.string("panel.zoomLevel", zoomPercent, Int((geometry?.detailScale ?? 1) * 100)) }
    var canZoomOut: Bool { magnification > minMagnification }
    var canZoomIn: Bool { magnification < maxMagnification }

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = CenteredClipView()
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        usesPredominantAxisScrolling = false
        allowsMagnification = true
        maxMagnification = ImagePreviewGeometry.maximumScale
        imageView.wantsLayer = true
        imageView.layerContentsRedrawPolicy = .never
        documentView = imageView
    }

    required init?(coder _: NSCoder) { nil }

    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func display(_ image: PreviewImage, input: QuickPanelInput) {
        self.input = input
        imageView.image = image
        needsLayout = true
    }

    override func layout() {
        super.layout()
        updateViewport()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateViewport()
    }

    private func updateViewport() {
        guard let image = imageView.image, let window else { return }
        let viewport = contentView.frame.size
        let scale = window.backingScaleFactor
        if var geometry {
            guard geometry.viewport != viewport || geometry.backingScale != scale else { return }
            geometry.resize(viewport: viewport, backingScale: scale)
            apply(geometry)
        } else if let geometry = ImagePreviewGeometry(pixelSize: image.originalPixelSize, viewport: viewport, backingScale: scale) {
            apply(geometry)
        }
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        guard var geometry, geometry.viewport == clip.frame.size, geometry.scale == magnification else { return }
        geometry.scroll(to: clip.bounds.origin)
        if geometry.origin != self.geometry?.origin { self.geometry = geometry }
    }

    private func anchor(for event: NSEvent) -> CGPoint {
        let point = contentView.convert(event.locationInWindow, from: nil)
        return CGPoint(x: (point.x - contentView.bounds.minX) * magnification,
                       y: (point.y - contentView.bounds.minY) * magnification)
    }

    func zoom(_ shortcut: PreviewShortcut, around anchor: CGPoint? = nil) {
        guard input?.acceptsActions == true, var geometry else { return }
        switch shortcut {
        case .zoomIn, .zoomOut: geometry.step(zoomIn: shortcut == .zoomIn)
        case .resetZoom: geometry.toggle(around: anchor)
        default: return
        }
        panel?.preview.beginInteraction()
        apply(geometry)
        endInteraction()
    }

    private func apply(_ next: ImagePreviewGeometry) {
        imageView.setFrameSize(next.documentSize)
        minMagnification = next.minimumScale
        magnification = next.scale
        contentView.scroll(to: next.origin)
        reflectScrolledClipView(contentView)
        geometry = next
        imageView.updateLayer()
        window?.invalidateCursorRects(for: self)
    }

    private var canPan: Bool {
        let visible = contentView.bounds
        return imageView.frame.width > visible.width + 0.001 || imageView.frame.height > visible.height + 0.001
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if canPan { addCursorRect(bounds, cursor: .openHand) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard var geometry else { return }
        let zooming = event.modifierFlags.contains(.command)
        let phase = event.momentumPhase.isEmpty ? event.phase : event.momentumPhase
        if phase.contains(.cancelled) || (zooming && (!event.momentumPhase.isEmpty || input?.acceptsActions != true)) {
            scrolling = false
            endInteraction()
            return
        }
        scrolling = !phase.isDisjoint(with: [.began, .changed, .stationary])
        defer { endInteraction() }
        if scrolling || event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            panel?.preview.beginInteraction()
        }
        guard zooming else { return super.scrollWheel(with: event) }
        guard event.scrollingDeltaY != 0 else { return }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.008 : 0.08)
        geometry.zoom(to: geometry.scale * exp(delta), around: anchor(for: event))
        apply(geometry)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { return zoom(.resetZoom, around: anchor(for: event)) }
        guard canPan, dragPoint == nil else { return }
        panel?.preview.beginInteraction()
        dragPoint = event.locationInWindow
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragPoint else { return }
        let previous = contentView.convert(dragPoint, from: nil)
        let point = contentView.convert(event.locationInWindow, from: nil)
        self.dragPoint = event.locationInWindow
        pan(to: contentView.bounds.offsetBy(dx: previous.x - point.x, dy: previous.y - point.y).origin)
    }

    func pan(to point: CGPoint) {
        guard var geometry else { return }
        panel?.preview.beginInteraction()
        geometry.scroll(to: point)
        contentView.scroll(to: geometry.origin)
        reflectScrolledClipView(contentView)
        endInteraction()
    }

    override func mouseUp(with event: NSEvent) {
        finishDrag(at: window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation)
    }

    private func finishDrag(at point: CGPoint) {
        guard dragPoint != nil else { return }
        dragPoint = nil
        NSCursor.pop()
        endInteraction(at: point)
    }

    private func endInteraction(at point: CGPoint = NSEvent.mouseLocation) {
        guard !scrolling, dragPoint == nil, let panel, panel.preview.isInteracting else { return }
        panel.endPreviewInteraction(at: point)
    }

    func clear() {
        if let panel, panel.isVisible, scrolling || dragPoint != nil {
            panel.endPreviewInteraction(at: NSEvent.mouseLocation)
        }
        scrolling = false
        finishDrag(at: NSEvent.mouseLocation)
        input = nil
        imageView.image = nil
        imageView.layer?.contents = nil
        documentView = nil
        geometry = nil
    }
}

private final class CenteredClipView: NSClipView {
    override var isFlipped: Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView?.frame else { return rect }
        if rect.width > document.width { rect.origin.x = document.midX - rect.width / 2 }
        if rect.height > document.height { rect.origin.y = document.midY - rect.height / 2 }
        return rect
    }
}

private final class ImageDocumentView: NSView {
    var image: PreviewImage?
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateLayer() {
        guard let layer, let image, let window else { return }
        layer.contents = image.cgImage
        layer.contentsScale = window.backingScaleFactor
        layer.contentsGravity = .resize
        layer.minificationFilter = .trilinear
        layer.magnificationFilter = .linear
        layer.borderWidth = 0.5
        layer.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
        layer.backgroundColor = image.hasAlpha ? Self.checkerboard.cgColor : nil
    }

    private static let checkerboard = NSColor(patternImage: NSImage(size: CGSize(width: 16, height: 16), flipped: false) { rect in
        NSColor(white: 0.92, alpha: 1).setFill()
        rect.fill()
        NSColor(white: 0.82, alpha: 1).setFill()
        CGRect(x: 0, y: 0, width: 8, height: 8).fill()
        CGRect(x: 8, y: 8, width: 8, height: 8).fill()
        return true
    })
}
