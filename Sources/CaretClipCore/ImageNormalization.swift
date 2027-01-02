import Foundation
import ImageIO
import UniformTypeIdentifiers

extension ImageMetadata {
    static let validDimension = 1 ... 16384
}

extension ClipPayload {
    static func normalizeImage(_ data: Data, type: String) -> ClipPayload? {
        let limit = 30 * 1024 * 1024
        guard type == UTType.tiff.identifier || data.count <= limit else { return nil }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let actualType = CGImageSourceGetType(source) as String?,
              actualType == type || (type == "public.webp" && actualType == UTType.webP.identifier),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              ImageMetadata.validDimension.contains(width), ImageMetadata.validDimension.contains(height) else { return nil }
        var bytes = data
        var uti = type
        if type == UTType.tiff.identifier {
            let png = NSMutableData()
            uti = UTType.png.identifier
            guard let destination = CGImageDestinationCreateWithData(png, uti as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImageFromSource(destination, source, 0, nil)
            guard CGImageDestinationFinalize(destination), png.length <= limit else { return nil }
            bytes = png as Data
        }
        let metadata = ImageMetadata(uti: uti, width: width, height: height, byteSize: Int64(bytes.count))
        return .image(data: bytes, metadata: metadata)
    }
}
