import CryptoKit
import Foundation
import GRDB

struct StoredComponent {
    let component: ClipPayload.Component
    let sha256: String
    let path: String?

    init(_ component: ClipPayload.Component) {
        self.component = component
        sha256 = Self.digest(component.data)
        guard component.role == .image || component.data.count > 65536 else {
            path = nil
            return
        }
        let ext = switch component.uti {
        case "public.png": "png"
        case "public.heic": "heic"
        case "public.jpeg": "jpg"
        case "public.webp", "org.webmproject.webp": "webp"
        case "public.rtf": "rtf"
        case "public.html": "html"
        default: "txt"
        }
        path = "blobs/\(sha256.prefix(2))/\(sha256).\(ext)"
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func url(_ path: String, in directory: URL) throws -> URL {
        guard path.wholeMatch(of: /blobs\/[0-9a-f]{2}\/[0-9a-f]{64}\.[a-z]+/) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return directory.appending(path: path)
    }

    static func indexedText(_ path: String, in directory: URL) throws -> Data? {
        let file = try url(path, in: directory)
        do {
            let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
            return digest(bytes) == file.deletingPathExtension().lastPathComponent ? bytes : nil
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func writeBlob(in directory: URL, at date: Date) throws -> Bool {
        guard let path else { return false }
        let url = try Self.url(path, in: directory)
        if FileManager.default.fileExists(atPath: url.path),
           try Data(contentsOf: url, options: .mappedIfSafe) == component.data { return false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Foundation writes to a sibling temporary file and atomically renames it.
        try component.data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        return true
    }

    func insert(into db: Database, clipID: UUID) throws {
        let statement = try db.cachedStatement(sql: """
        INSERT INTO clip_payloads (clip_id, role, uti, sha256, byte_size, inline_data, blob_rel_path)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        """)
        try statement.execute(arguments: [
            clipID, component.role.rawValue, component.uti, sha256, component.data.count,
            path == nil ? component.data : nil, path,
        ])
    }
}
