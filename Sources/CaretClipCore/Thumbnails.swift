import Foundation
import GRDB
import ImageIO

extension ClipStore {
    private func imageURL(for id: UUID) throws -> URL? {
        try database.read { db in
            let path = try String.fetchOne(db, sql: """
            SELECT blob_rel_path FROM clip_payloads WHERE clip_id = ? AND role = 'image'
            """, arguments: [id])
            return try path.map { try StoredComponent.url($0, in: dataDirectory) }
        }
    }

    func thumbnailURL(for blob: URL) -> URL {
        thumbnailDirectory.appending(component: blob.deletingPathExtension().lastPathComponent + "_320.png")
    }

    public func thumbnail(for id: UUID) async throws -> Data? {
        guard let blob = try imageURL(for: id) else { return nil }
        let url = thumbnailURL(for: blob)
        let key = url.lastPathComponent as NSString
        let png: Data
        if FileManager.default.fileExists(atPath: url.path) {
            if let cached = thumbnails.object(forKey: key) { return cached as Data }
            png = try Data(contentsOf: url)
        } else {
            let generation = thumbnailGeneration
            png = try await Task.detached(priority: .background) {
                try Self.downsample(blob)
            }.value
            // A manual deletion or cache clear may have won while ImageIO was working.
            guard generation == thumbnailGeneration, try imageURL(for: id) == blob else { return nil }
            if !FileManager.default.fileExists(atPath: thumbnailDirectory.path) {
                try Self.prepareDirectory(thumbnailDirectory)
            }
            try png.write(to: url, options: .atomic)
        }
        thumbnails.setObject(png as NSData, forKey: key)
        return png
    }

    func thumbnailFiles() throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: thumbnailDirectory, includingPropertiesForKeys: [.fileSizeKey])
                .filter { $0.lastPathComponent.wholeMatch(of: /[0-9a-f]{64}_320\.png/) != nil }
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    public func clearThumbnails() throws {
        thumbnailGeneration += 1
        thumbnails.removeAllObjects()
        var cleanup = ErasureCleanup()
        for url in try thumbnailFiles() {
            cleanup.attempt { try unlinkIfPresent(url) }
        }
        if let failure = cleanup.failure { throw failure }
    }

    private static func downsample(_ url: URL) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
        ]
        let png = NSMutableData()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return png as Data
    }
}
