import Foundation

public enum CaptureState: Sendable, Equatable {
    case active, paused(CapturePause), accessDenied
}

public enum CapturePause: Sendable, Equatable {
    case manual
    case timed(until: Date)
    case ignoreNextCopy

    public static func remainingMinutes(until deadline: Date, at now: Date) -> Int {
        max(0, Int(ceil(deadline.timeIntervalSince(now) / 60)))
    }
}

public actor CapturePipeline {
    public private(set) var state: CaptureState
    private var privacy = CapturePrivacy()
    private let pasteboard: any PasteboardClient
    nonisolated let clock: any Clock
    private var lastChangeCount: Int

    public init(pasteboard: any PasteboardClient, clock: any Clock) {
        self.pasteboard = pasteboard
        self.clock = clock
        state = pasteboard.accessBehavior == .alwaysDeny ? .accessDenied : .active
        lastChangeCount = pasteboard.changeCount
    }

    public func pause(_ pause: CapturePause) {
        state = pasteboard.accessBehavior == .alwaysDeny ? .accessDenied : .paused(pause)
        lastChangeCount = pasteboard.changeCount
    }

    public func resume() {
        state = pasteboard.accessBehavior == .alwaysDeny ? .accessDenied : .active
        lastChangeCount = pasteboard.changeCount
    }

    func refreshAccess() -> PasteboardAccessBehavior {
        let access = pasteboard.accessBehavior
        if (access == .alwaysDeny) != (state == .accessDenied) {
            state = access == .alwaysDeny ? .accessDenied : .active
            lastChangeCount = pasteboard.changeCount
        }
        return access
    }

    public func setPrivacy(_ privacy: CapturePrivacy) {
        self.privacy = privacy
    }

    @discardableResult
    public func write(_ payload: ClipPayload, source: ClipSource, ifCurrent: @Sendable () -> Bool = { true }) throws -> Int {
        let sourceID: String = switch source {
        case let .application(bundleID, _): bundleID
        case .unknown: ""
        }
        var items: [[String: Data]]
        if case let .fileList(files) = payload {
            guard !files.isEmpty else { throw CocoaError(.fileNoSuchFile) }
            items = files.map { file in
                let url = URL(filePath: file.path, directoryHint: file.isDirectory ? .isDirectory : .notDirectory)
                return ["public.file-url": url.dataRepresentation]
            }
        } else {
            items = [Dictionary(uniqueKeysWithValues: payload.components.map { ($0.uti, $0.data) })]
        }
        for index in items.indices {
            items[index][AppIdentity.current.internalPasteboardType] = Data()
            items[index][CapturePrivacy.sourceType] = Data(sourceID.utf8)
        }
        try Task.checkCancellation()
        guard ifCurrent() else { throw CancellationError() }
        lastChangeCount = try pasteboard.replaceContents(with: items)
        return lastChangeCount
    }

    nonisolated var changeCount: Int { pasteboard.changeCount }

    public func pollNow(source fallback: ClipSource = .unknown, matching expected: Int? = nil) -> CapturedClip? {
        let wasDenied = state == .accessDenied
        guard refreshAccess() != .alwaysDeny, !wasDenied else { return nil }
        if case let .paused(.timed(until)) = state, clock.now >= until {
            resume()
            return nil
        }
        let count = pasteboard.changeCount
        if let expected, expected != count { return nil }
        guard count != lastChangeCount else { return nil }
        if case let .paused(pause) = state {
            lastChangeCount = count
            if pause == .ignoreNextCopy { state = .active }
            return nil
        }
        let types = pasteboard.types
        // clearContents and the ensuing write can share a change count.
        guard !types.isEmpty else { return nil }
        lastChangeCount = count
        guard privacy.allows(types), count == pasteboard.changeCount else { return nil }
        var source = fallback
        if types.contains(CapturePrivacy.sourceType) {
            guard let (bundleID, name) = pasteboard.sourceMetadata() else { return nil }
            source = bundleID.isEmpty ? .unknown : .application(bundleID: bundleID, displayName: name ?? bundleID)
        }
        guard privacy.allows(source), count == pasteboard.changeCount else { return nil }
        let items = pasteboard.readItems()
        guard count == pasteboard.changeCount, let payload = ClipPayload.normalize(items, rtfText: pasteboard.plainText(fromRTF:)),
              count == pasteboard.changeCount else { return nil }
        return CapturedClip(payload: payload, source: source, copiedAt: clock.now)
    }
}
