import Foundation
import ImageIO

public struct PreviewImage: Sendable {
    public let cgImage: CGImage
    public let originalPixelSize: CGSize

    public var hasAlpha: Bool {
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    public static func decode(_ bytes: Data) async throws -> PreviewImage {
        try await PreviewDecoder.shared.decode(bytes)
    }
}

/// A new selection may cancel a decode already inside ImageIO. Keep large working buffers from overlapping.
private actor PreviewDecoder {
    static let shared = PreviewDecoder()
    private lazy var scaler = PreviewScaler()

    func decode(_ bytes: Data) throws -> PreviewImage {
        try autoreleasepool { try decodeImage(bytes) }
    }

    private func decodeImage(_ bytes: Data) throws -> PreviewImage {
        let interval = ClipInterval.highlightAndPreview.begin()
        defer { interval.end() }
        try Task.checkCancellation()
        var options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(bytes as CFData, options as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options as CFDictionary) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              ImageMetadata.validDimension.contains(width), ImageMetadata.validDimension.contains(height),
              let orientation = (properties[kCGImagePropertyOrientation] ?? 1) as? Int,
              (1 ... 8).contains(orientation) else { throw CocoaError(.fileReadCorruptFile) }

        let budget = 36_000_000
        let pixels = width * height
        let original = orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        options[kCGImageSourceShouldCacheImmediately] = true
        options[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToSDR
        let image: CGImage?
        if orientation == 1, pixels <= budget {
            options[kCGImageSourceShouldCache] = true
            image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        } else {
            let scale = min(1, sqrt(Double(budget) / Double(pixels)))
            let longSide = Int(Double(max(width, height)) * scale)
            // ImageIO may round the shorter edge up, pushing the texture over budget.
            let shortSide = Int(ceil(Double(min(width, height)) * scale))
            let limit = min(longSide, budget / shortSide)
            if orientation == 1, pixels <= budget * 3 / 2, let scaled = try scaler?.scale(source, original: original, limit: limit) {
                image = scaled
            } else {
                options[kCGImageSourceCreateThumbnailFromImageAlways] = true
                options[kCGImageSourceCreateThumbnailWithTransform] = true
                options[kCGImageSourceThumbnailMaxPixelSize] = limit
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }
        }
        try Task.checkCancellation()
        guard let image, image.width > 0, image.height > 0, image.width <= budget / image.height
        else { throw CocoaError(.fileReadCorruptFile) }
        let preview = PreviewImage(cgImage: image, originalPixelSize: original)
        let rowBudget = budget * 4 / image.height
        guard image.bytesPerRow > rowBudget else { return preview }

        // ImageIO can preserve 16-bit SDR samples even when decoding to SDR.
        let alpha: CGImageAlphaInfo = preview.hasAlpha ? .premultipliedLast : .noneSkipLast
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: alpha.rawValue)
        else { throw CocoaError(.fileReadCorruptFile) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        try Task.checkCancellation()
        guard let converted = context.makeImage(), converted.bytesPerRow <= rowBudget else { throw CocoaError(.fileReadCorruptFile) }
        return PreviewImage(cgImage: converted, originalPixelSize: original)
    }
}
