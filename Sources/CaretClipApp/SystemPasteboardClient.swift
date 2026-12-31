import AppKit
import CaretClipCore

struct SystemPasteboardClient: PasteboardClient {
    // Only the name crosses actor boundaries. Items and their lazy providers stay on the capture actor.
    private let name: NSPasteboard.Name
    private var board: NSPasteboard { NSPasteboard(name: name) }

    init(_ board: NSPasteboard = .general) {
        name = board.name
    }

    var accessBehavior: PasteboardAccessBehavior {
        guard #available(macOS 15.4, *) else { return .default }
        switch board.accessBehavior {
        case .default: return .default
        case .ask: return .ask
        case .alwaysAllow: return .alwaysAllow
        case .alwaysDeny: return .alwaysDeny
        @unknown default: return .alwaysDeny
        }
    }

    var changeCount: Int { board.changeCount }
    var types: Set<String> { Set((board.types ?? []).map(\.rawValue)) }

    func sourceMetadata() -> (bundleID: String, displayName: String?)? {
        guard let id = board.string(forType: .init(CapturePrivacy.sourceType)) else { return nil }
        guard !id.isEmpty else { return ("", nil) }
        return (id, NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName)
    }

    func readItems() -> [PasteboardItemReader] {
        (board.pasteboardItems ?? []).map { item in
            PasteboardItemReader(types: Set(item.types.map(\.rawValue))) { item.data(forType: .init($0)) }
        }
    }

    func plainText(fromRTF data: Data) -> String? {
        NSAttributedString(rtf: data, documentAttributes: nil)?.string
    }

    func replaceContents(with items: [[String: Data]]) throws -> Int {
        let objects = try items.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types {
                guard item.setData(data, forType: .init(type)) else { throw CocoaError(.fileWriteUnknown) }
            }
            return item
        }
        let board = board
        let count = board.clearContents()
        guard board.writeObjects(objects) else { throw CocoaError(.fileWriteUnknown) }
        return count
    }
}
