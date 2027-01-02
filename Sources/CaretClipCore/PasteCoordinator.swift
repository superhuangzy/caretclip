import Foundation

public enum PasteOutcome: Sendable, Equatable {
    case busy, allFilesMissing, clipboardChanged
    case pasted(skippedFiles: Int)
    case copied(skippedFiles: Int, showPasteHint: Bool)
}

public extension FileExistenceProbing {
    func missingFileIndices(in snapshots: [FileSnapshot]) async -> IndexSet {
        IndexSet(snapshots.indices.filter { !fileExists(atPath: snapshots[$0].path) })
    }
}

@MainActor
public final class PasteCoordinator {
    private let pipeline: CapturePipeline
    private let accessibility: any AccessibilityProbe
    private let resolver: any KeyboardLayoutKeyCodeResolver
    private let poster: any PasteEventPoster
    private let files: any FileExistenceProbing
    private var inFlight = false

    public init(pipeline: CapturePipeline, accessibility: any AccessibilityProbe,
                resolver: any KeyboardLayoutKeyCodeResolver, poster: any PasteEventPoster, files: any FileExistenceProbing)
    {
        self.pipeline = pipeline
        self.accessibility = accessibility
        self.resolver = resolver
        self.poster = poster
        self.files = files
    }

    public func perform(
        _ action: PasteAction, clip: CapturedClip, defaultPaste: DefaultPasteAction, forcePaste: Bool = false,
        ifCurrent: @Sendable () -> Bool = { true },
        dismiss: @MainActor () -> Void
    ) async throws -> PasteOutcome {
        guard !inFlight else { return .busy }
        inFlight = true
        defer { inFlight = false }
        var payload = clip.payload
        if action == .plainText, payload.kind != .image { payload = .plainText(payload.plainText) }
        var skipped = 0
        if case let .fileList(snapshots) = payload {
            let missing = await files.missingFileIndices(in: snapshots)
            guard ifCurrent() else { throw CancellationError() }
            skipped = missing.count
            guard skipped < snapshots.count else { return .allFilesMissing }
            payload = .fileList(snapshots.enumerated().compactMap { missing.contains($0.offset) ? nil : $0.element })
        }
        try Task.checkCancellation()
        let wantsPaste = action != .copyOnly && (defaultPaste == .autoPaste || forcePaste)
        let allowed = wantsPaste && accessibility.axTrusted && accessibility.postEventAccess
        let keyCode = allowed ? resolver.pasteKeyCode() : nil
        let version = try await pipeline.write(payload, source: clip.clip.source, ifCurrent: ifCurrent)
        guard ifCurrent() else { throw CancellationError() }
        dismiss()
        let isCurrent: @Sendable () -> Bool = { [pipeline] in pipeline.changeCount == version }
        guard isCurrent() else { return .clipboardChanged }
        let copied = PasteOutcome.copied(skippedFiles: skipped, showPasteHint: wantsPaste)
        guard let keyCode, !Task.isCancelled else { return copied }
        do {
            guard try await poster.postPaste(keyCode: keyCode, ifCurrent: isCurrent) else { return .clipboardChanged }
            return .pasted(skippedFiles: skipped)
        } catch {
            return isCurrent() ? copied : .clipboardChanged
        }
    }
}
