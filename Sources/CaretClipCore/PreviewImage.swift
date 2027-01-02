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
            image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        } else {
            let scale = min(1, sqrt(Double(budget) / Double(pixels)))
            let longSide = Int(Double(max(width, height)) * scale)
            // ImageIO may round the shorter edge up, pushing the texture over budget.
            let shortSide = Int(ceil(Double(min(width, height)) * scale))
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
            options[kCGImageSourceCreateThumbnailWithTransform] = true
            options[kCGImageSourceThumbnailMaxPixelSize] = min(longSide, budget / shortSide)
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        try Task.checkCancellation()
        guard let image, image.width > 0, image.height > 0, image.width <= budget / image.height
        else { throw CocoaError(.fileReadCorruptFile) }
        return PreviewImage(cgImage: image, originalPixelSize: original)
    }
}
