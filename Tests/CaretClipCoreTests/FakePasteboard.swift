import AppKit
import CaretClipCore
import Foundation
import os

final class FakeClock: CaretClipCore.Clock {
    private let date = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 100))

    var now: Date {
        get { date.withLock { $0 } }
        set { date.withLock { $0 = newValue } }
    }
}

final class FakePasteboard: PasteboardClient {
    enum ReadPhase: CaseIterable {
        case types, items, payload
    }

    private struct State {
        var replaceAt: ReadPhase?
        var accessBehavior = PasteboardAccessBehavior.default
        var count = 0
        var items: [[String: Data]] = []
        var requested: [String] = []
        var readOnMainThread: Bool?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func replaceWithConcealedCopy(at phase: ReadPhase) {
        state.withLock { $0.replaceAt = phase }
    }

    private func replaceIfNeeded(_ phase: ReadPhase) {
        state.withLock {
            guard $0.replaceAt == phase else { return }
            $0.replaceAt = nil
            $0.count += 1
            $0.items = [["public.utf8-plain-text": Data("hidden".utf8), "org.nspasteboard.ConcealedType": Data()]]
        }
    }

    var types: Set<String> {
        defer { replaceIfNeeded(.types) }
        return state.withLock { state in Set(state.items.flatMap(\.keys)) }
    }

    var accessBehavior: PasteboardAccessBehavior {
        get { state.withLock { $0.accessBehavior } }
        set { state.withLock { $0.accessBehavior = newValue } }
    }

    var changeCount: Int { state.withLock { $0.count } }
    var readOnMainThread: Bool? { state.withLock { $0.readOnMainThread } }
    var requested: [String] { state.withLock { $0.requested } }

    func copy(_ items: [[String: Data]]) {
        state.withLock {
            $0.count += 1
            $0.items = items
            $0.requested = []
        }
    }

    func sourceMetadata() -> (bundleID: String, displayName: String?)? {
        let bytes = state.withLock { state in state.items.lazy.compactMap { $0[CapturePrivacy.sourceType] }.first }
        guard let bytes else { return nil }
        return (String(decoding: bytes, as: UTF8.self), nil)
    }

    func replaceContents(with items: [[String: Data]]) throws -> Int {
        copy(items)
        return changeCount
    }

    func plainText(fromRTF data: Data) -> String? {
        try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil).string
    }

    func readItems() -> [PasteboardItemReader] {
        replaceIfNeeded(.items)
        let items = state.withLock {
            $0.requested.append("items")
            return $0.items
        }
        return items.map { item in
            PasteboardItemReader(types: Set(item.keys)) { type in
                self.state.withLock {
                    $0.requested.append(type)
                    $0.readOnMainThread = Thread.isMainThread
                }
                self.replaceIfNeeded(.payload)
                return item[type]
            }
        }
    }
}
