import Foundation

public extension String {
    var clipDisplayText: String {
        // The three stripped scalars start with E2 or EF in UTF-8. Reuse the input for ordinary large text.
        var visible = self
        if utf8.contains(0xE2) || utf8.contains(0xEF) {
            visible.unicodeScalars.removeAll { $0 == "\u{FFFC}" || $0 == "\u{200C}" || $0 == "\u{200B}" }
        }
        guard visible.unicodeScalars.allSatisfy(\.properties.isWhitespace) else { return visible }
        return String(visible.unicodeScalars.map { scalar -> Character in
            switch scalar {
            case "\t": "␉"
            case "\n": "␊"
            case "\r": "␍"
            default: "␠"
            }
        })
    }
}

public enum ClipSource: Sendable, Equatable {
    case application(bundleID: String, displayName: String)
    case unknown
}

public enum ClipKind: String, Sendable, CaseIterable, Codable {
    case plainText, richText, image, fileList
}

public struct ImageMetadata: Equatable, Sendable {
    public let uti: String
    public let width: Int
    public let height: Int
    public let byteSize: Int64

    public init(uti: String, width: Int, height: Int, byteSize: Int64) {
        self.uti = uti
        self.width = width
        self.height = height
        self.byteSize = byteSize
    }
}

public struct FileSnapshot: Equatable, Sendable {
    public let path: String
    public let displayName: String
    public let isDirectory: Bool
    public let utTypeIdentifier: String

    public init(path: String, displayName: String, isDirectory: Bool, utTypeIdentifier: String) {
        self.path = path
        self.displayName = displayName
        self.isDirectory = isDirectory
        self.utTypeIdentifier = utTypeIdentifier
    }
}

public struct Clip: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let kind: ClipKind
    public let contentFingerprint: String
    public let previewTitle: String
    public var pinyinFull = ""
    public var pinyinInitials = ""
    public let source: ClipSource
    public let firstCopiedAt: Date
    public var lastActivityAt: Date
    public var copyCount: Int
    public var pasteCount: Int
    public var pinnedAt: Date?
    public let totalPayloadBytes: Int64
    public let imageMetadata: ImageMetadata?
    public let fileSnapshots: [FileSnapshot]
}

public struct CapturedClip: Sendable, Equatable {
    public var clip: Clip
    public let payload: ClipPayload

    init(clip: Clip, payload: ClipPayload) {
        self.clip = clip
        self.payload = payload
    }

    public init(payload: ClipPayload, source: ClipSource, copiedAt: Date, id: UUID = UUID()) {
        self.payload = payload
        let preview = String(payload.preview.prefix(256))
        let pinyin = Pinyin.index(preview)
        clip = Clip(
            id: id,
            kind: payload.kind,
            contentFingerprint: ContentFingerprint.compute(payload),
            previewTitle: preview.clipDisplayText,
            pinyinFull: pinyin.full,
            pinyinInitials: pinyin.initials,
            source: source,
            firstCopiedAt: copiedAt,
            lastActivityAt: copiedAt,
            copyCount: 1,
            pasteCount: 0,
            totalPayloadBytes: payload.components.reduce(0) { $0 + Int64($1.data.count) },
            imageMetadata: payload.imageMetadata,
            fileSnapshots: payload.fileSnapshots
        )
    }
}
