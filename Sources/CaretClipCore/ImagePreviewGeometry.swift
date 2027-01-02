import Foundation

public struct ImagePreviewGeometry: Sendable {
    public static let maximumScale: CGFloat = 4
    private let pixelSize: CGSize
    private var adjusted = false
    public let backingScale: CGFloat
    public let viewport: CGSize
    public let documentSize: CGSize
    public let minimumScale: CGFloat
    public let defaultScale: CGFloat
    public private(set) var scale: CGFloat
    /// The flipped clip view's bounds origin in unscaled document points.
    public private(set) var origin = CGPoint.zero

    public init?(pixelSize: CGSize, viewport: CGSize, backingScale: CGFloat) {
        guard viewport.width > 16, viewport.height > 16, viewport.width.isFinite, viewport.height.isFinite,
              pixelSize.width > 0, pixelSize.height > 0, pixelSize.width.isFinite, pixelSize.height.isFinite,
              backingScale > 0, backingScale.isFinite else { return nil }
        self.pixelSize = pixelSize
        self.backingScale = backingScale
        self.viewport = viewport
        documentSize = CGSize(width: pixelSize.width / backingScale, height: pixelSize.height / backingScale)
        minimumScale = min(1, (viewport.width - 16) / documentSize.width, (viewport.height - 16) / documentSize.height)
        let fitWidth = min(1, viewport.width / documentSize.width)
        let tall = pixelSize.height / pixelSize.width > 1.6 && documentSize.height * fitWidth > 1.25 * viewport.height
        defaultScale = tall ? fitWidth : minimumScale
        scale = defaultScale
        origin = constrained(.zero)
    }

    private func constrained(_ point: CGPoint) -> CGPoint {
        func offset(_ proposed: CGFloat, extent: CGFloat) -> CGFloat {
            extent <= 0 ? extent / 2 : min(extent, max(0, proposed))
        }
        return CGPoint(x: offset(point.x, extent: documentSize.width - viewport.width / scale),
                       y: offset(point.y, extent: documentSize.height - viewport.height / scale))
    }

    public mutating func scroll(to point: CGPoint) {
        adjusted = true
        origin = constrained(point)
    }

    public mutating func resize(viewport: CGSize, backingScale: CGFloat) {
        guard var next = Self(pixelSize: pixelSize, viewport: viewport, backingScale: backingScale) else { return }
        if adjusted {
            next.scale = max(next.minimumScale, scale)
            let ratio = self.backingScale / backingScale
            let centerX = (origin.x + self.viewport.width / (2 * scale)) * ratio
            let centerY = (origin.y + self.viewport.height / (2 * scale)) * ratio
            next.scroll(to: CGPoint(x: centerX - viewport.width / (2 * next.scale),
                                    y: centerY - viewport.height / (2 * next.scale)))
        }
        self = next
    }

    /// Anchors are measured from the viewport's top-left corner in screen points.
    public mutating func zoom(to target: CGFloat, around anchor: CGPoint? = nil) {
        let point = anchor ?? CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let next = min(Self.maximumScale, max(minimumScale, target))
        let delta = 1 / scale - 1 / next
        scale = next
        scroll(to: CGPoint(x: origin.x + point.x * delta, y: origin.y + point.y * delta))
    }

    public var detailScale: CGFloat { defaultScale >= 0.92 ? 2 : 1 }

    public mutating func toggle(around anchor: CGPoint? = nil) {
        zoom(to: scale == defaultScale ? detailScale : defaultScale, around: anchor)
    }

    public mutating func step(zoomIn: Bool) {
        let target = zoomIn ? scale * 1.25 : scale / 1.25
        let stops = zoomIn ? [defaultScale, 1] : [1, defaultScale]
        let snap = stops.first { stop in
            zoomIn ? scale < stop && target >= stop * 0.92 : scale > stop && target <= stop * 1.08
        }
        zoom(to: snap ?? target)
    }
}
