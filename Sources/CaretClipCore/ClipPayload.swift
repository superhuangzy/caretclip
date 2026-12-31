import CryptoKit
import Foundation

public enum ClipPayload: Sendable, Equatable {
    case fileList([FileSnapshot])
    case image(data: Data, metadata: ImageMetadata)
    case plainText(String)
    case richText(plainText: String, rtf: Data?, html: Data?)

    public struct Component: Sendable, Equatable {
        public enum Role: String, Sendable, Codable {
            case plainText, rtf, html, image
        }

        public let role: Role
        public let uti: String
        public let data: Data
    }

    public var kind: ClipKind {
        switch self {
        case .fileList: .fileList
        case .image: .image
        case .plainText: .plainText
        case .richText: .richText
        }
    }

    public var imageMetadata: ImageMetadata? {
        if case let .image(_, metadata) = self { return metadata }
        return nil
    }

    public var fileSnapshots: [FileSnapshot] {
        if case let .fileList(files) = self { return files }
        return []
    }

    var preview: String {
        if case let .fileList(files) = self { return files.map(\.displayName).joined(separator: ", ") }
        if let imageMetadata {
            return "\(imageMetadata.uti) \(imageMetadata.width)×\(imageMetadata.height)"
        }
        return plainText
    }

    public var plainText: String {
        switch self {
        case .image: ""
        case let .fileList(files): files.map(\.path).joined(separator: "\n")
        case let .plainText(text), let .richText(text, _, _): text
        }
    }

    public var components: [Component] {
        if case let .image(data, metadata) = self {
            return [Component(role: .image, uti: metadata.uti, data: data)]
        }
        var result = [Component(role: .plainText, uti: "public.utf8-plain-text", data: Data(plainText.utf8))]
        if case let .richText(_, rtf, html) = self {
            if let rtf { result.append(Component(role: .rtf, uti: "public.rtf", data: rtf)) }
            if let html { result.append(Component(role: .html, uti: "public.html", data: html)) }
        }
        return result
    }
}

public enum ContentFingerprint {
    public static func compute(_ payload: ClipPayload) -> String {
        var sha = SHA256()
        sha.update(data: Data((payload.kind.rawValue + "\0").utf8))
        func append(_ data: Data) {
            withUnsafeBytes(of: UInt64(data.count).bigEndian) { sha.update(bufferPointer: $0) }
            sha.update(data: data)
        }
        if case let .fileList(files) = payload {
            for file in files { append(Data(file.path.utf8)) }
        } else {
            for component in payload.components {
                sha.update(data: Data((component.role.rawValue + "\0").utf8))
                append(component.data)
            }
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
