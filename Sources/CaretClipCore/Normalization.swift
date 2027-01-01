import Foundation
import UniformTypeIdentifiers

private let textLimit = 10 * 1024 * 1024

extension ClipPayload {
    static func normalize(_ items: [PasteboardItemReader], rtfText: (Data) -> String?) -> ClipPayload? {
        let fileItems = items.filter { $0.types.contains("public.file-url") }
        guard fileItems.count <= 1000 else { return nil }
        let files = fileItems.compactMap { $0.fileSnapshot() }
        if !files.isEmpty { return .fileList(files) }
        for item in items where item.types.contains("public.rtf") || item.types.contains("public.html") {
            let rtf = item.read("public.rtf")
            guard (rtf?.count ?? 0) <= textLimit else { return nil }
            let html = item.read("public.html")
            guard rtf != nil || html != nil else { continue }
            let remaining = textLimit - (rtf?.count ?? 0) - (html?.count ?? 0)
            guard remaining >= 0 else { return nil }
            let projection = item.plainText() ?? rtf.flatMap(rtfText).flatMap { $0.isEmpty ? nil : $0 }
                ?? html.flatMap(HTMLText.extract)
            if let text = projection, !text.isEmpty {
                guard text.utf8.count <= remaining else { return nil }
                return .richText(plainText: text, rtf: rtf, html: html)
            }
        }
        for type in CapturePrivacy.imageTypes {
            if let item = items.first(where: { $0.types.contains(type) }), let data = item.data(type) {
                return normalizeImage(data, type: type)
            }
        }
        for item in items {
            if let text = item.plainText(), text.unicodeScalars.contains(where: { !$0.properties.isWhitespace }) {
                return text.utf8.count <= textLimit ? .plainText(text) : nil
            }
        }
        return nil
    }
}

private extension PasteboardItemReader {
    func read(_ type: String) -> Data? {
        types.contains(type) ? data(type) : nil
    }

    func fileSnapshot() -> FileSnapshot? {
        guard let bytes = read("public.file-url"),
              let url = URL(dataRepresentation: bytes, relativeTo: nil), url.isFileURL,
              let path = (url as NSURL).filePathURL?.standardizedFileURL,
              let directory = try? path.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else { return nil }
        let type = try? path.resourceValues(forKeys: [.contentTypeKey]).contentType
        return FileSnapshot(
            path: path.path,
            displayName: path.lastPathComponent,
            isDirectory: directory,
            utTypeIdentifier: type?.identifier ?? (directory ? UTType.folder : UTType(filenameExtension: path.pathExtension) ?? .data).identifier
        )
    }

    func plainText() -> String? {
        for type in CapturePrivacy.plainTextTypes where types.contains(type) {
            if let bytes = data(type), !bytes.isEmpty, let text = String(data: bytes, encoding: .utf8) {
                return text
            }
        }
        return nil
    }
}
