import CaretClipCore
import CoreGraphics
import Foundation
import Testing

@MainActor
private final class FakeDelivery: KeyboardLayoutKeyCodeResolver, PasteEventPoster {
    let board = FakePasteboard()
    var keyCode: CGKeyCode? = 36
    var resolvedAt: Int?
    var dismissed = false
    var posted: [CGKeyCode] = []
    var denyPost = false
    var delayPost: (() async -> Void)?

    func pasteKeyCode() -> CGKeyCode? {
        MainActor.preconditionIsolated()
        resolvedAt = board.changeCount
        return keyCode
    }

    func postPaste(keyCode: CGKeyCode, ifCurrent: @Sendable () -> Bool) async throws -> Bool {
        #expect(dismissed)
        await delayPost?()
        if denyPost { throw CocoaError(.userCancelled) }
        guard ifCurrent() else { return false }
        posted.append(keyCode)
        return true
    }
}

private struct FileProbe: FileExistenceProbing {
    func fileExists(atPath path: String) -> Bool { !path.hasPrefix("/missing/") }
}

@MainActor
struct PasteCoordinatorTests {
    private let delivery = FakeDelivery()
    let probe = FakeAccessibility()
    let pipeline: CapturePipeline
    let coordinator: PasteCoordinator
    let rich = ClipPayload.richText(plainText: "A", rtf: Data([1]), html: Data([2]))

    init() {
        probe.postEventAccess = true
        pipeline = CapturePipeline(pasteboard: delivery.board, clock: FakeClock())
        coordinator = PasteCoordinator(pipeline: pipeline, accessibility: probe, resolver: delivery,
                                       poster: delivery, files: FileProbe())
    }

    private func perform(_ action: PasteAction, _ payload: ClipPayload, mode: DefaultPasteAction = .autoPaste,
                         forcePaste: Bool = false) async throws -> PasteOutcome
    {
        let clip = CapturedClip(payload: payload, source: .unknown, copiedAt: Date(timeIntervalSince1970: 0))
        let before = delivery.board.changeCount
        delivery.dismissed = false
        return try await coordinator.perform(action, clip: clip, defaultPaste: mode, forcePaste: forcePaste) {
            #expect(delivery.board.changeCount == before + 1)
            delivery.dismissed = true
        }
    }

    @Test func resolvesLayoutBeforeWritingThenClosesBeforePostingAndSkipsRecapture() async throws {
        let outcome = try await perform(.original, rich)
        #expect(outcome == .pasted(skippedFiles: 0))
        #expect(delivery.resolvedAt == 0)
        #expect(delivery.board.types == ["public.utf8-plain-text", "public.html", "public.rtf",
                                         CapturePrivacy.sourceType, AppIdentity.current.internalPasteboardType])
        #expect(delivery.posted == [36])
        #expect(await pipeline.pollNow() == nil)
    }
}

extension PasteCoordinatorTests {
    @Test(arguments: [DefaultPasteAction.copyOnly, .autoPaste], [true, false])
    func cycleReleaseAlwaysRequestsOriginalPaste(mode: DefaultPasteAction, allowed: Bool) async throws {
        let fixture = try await QuickPanelTests()
        let panel = fixture.panel
        var preferences = AppPreferences()
        preferences.defaultPaste = mode
        panel.hotKeyDown(preferences: preferences)
        panel.apply(fixture.results, query: "", filter: .all)
        panel.hotKeyDown(preferences: preferences)
        guard case let .paste(id, action, force) = panel.modifiersReleased() else {
            Issue.record("Cycle release did not request a paste")
            return
        }
        #expect(id == fixture.ordinary[1])
        #expect(action == .original)
        probe.postEventAccess = allowed
        let result = try await perform(action, rich, mode: mode, forcePaste: force)
        #expect(result == (allowed ? .pasted(skippedFiles: 0) : .copied(skippedFiles: 0, showPasteHint: true)))
        #expect(delivery.board.types.contains("public.rtf"))
    }

    @Test func defaultCopyAndExplicitCopyNeverPostButCommandEnterOverridesOnce() async throws {
        for action in [PasteAction.original, .plainText, .copyOnly] {
            let result = try await perform(action, rich, mode: .copyOnly)
            #expect(result == .copied(skippedFiles: 0, showPasteHint: false))
            #expect(delivery.board.types.contains("public.rtf") == (action != .plainText))
        }
        #expect(try await perform(.copyOnly, rich) == .copied(skippedFiles: 0, showPasteHint: false))
        #expect(delivery.resolvedAt == nil)
        #expect(delivery.posted.isEmpty)
        #expect(try await perform(.original, rich, mode: .copyOnly, forcePaste: true) == .pasted(skippedFiles: 0))
        #expect(try await perform(.original, rich, mode: .copyOnly) == .copied(skippedFiles: 0, showPasteHint: false))
        #expect(delivery.posted == [36])
    }
}

extension PasteCoordinatorTests {
    @Test func shiftPasteUsesOnlyPlainTextExceptForOriginalImageBytes() async throws {
        #expect(try await perform(.plainText, rich) == .pasted(skippedFiles: 0))
        #expect(delivery.board.types == ["public.utf8-plain-text", CapturePrivacy.sourceType, AppIdentity.current.internalPasteboardType])
        #expect(delivery.board.readItems().first?.data("public.utf8-plain-text") == Data("A".utf8))
        let data = try encodedImage("public.png", width: 8, height: 8)
        let meta = ImageMetadata(uti: "public.png", width: 8, height: 8, byteSize: Int64(data.count))
        let image = ClipPayload.image(data: data, metadata: meta)
        #expect(try await perform(.plainText, image) == .pasted(skippedFiles: 0))
        #expect(delivery.board.readItems().first?.data("public.png") == data)
        #expect(!delivery.board.types.contains("public.utf8-plain-text"))
        #expect(delivery.posted == [36, 36])
    }
}

extension PasteCoordinatorTests {
    @Test func filePasteSkipsOnlyMissingReferencesAndBlocksWhenNoneRemain() async throws {
        func snapshot(_ path: String) -> FileSnapshot {
            FileSnapshot(path: path, displayName: "file", isDirectory: false, utTypeIdentifier: "public.text")
        }
        let valid = [snapshot("/ok/a b"), snapshot("/ok/other")]
        let missing = [snapshot("/missing/a"), snapshot("/missing/b")]
        let mixed = valid + missing
        #expect(try await perform(.original, .fileList(valid)) == .pasted(skippedFiles: 0))
        #expect(try await perform(.original, .fileList(mixed)) == .pasted(skippedFiles: 2))
        #expect(await FileProbe().missingFileIndices(in: mixed) == IndexSet([2, 3]))
        let urls = delivery.board.readItems().compactMap { $0.data("public.file-url") }.compactMap {
            URL(dataRepresentation: $0, relativeTo: nil)?.path
        }
        #expect(urls == ["/ok/a b", "/ok/other"])
        #expect(try await perform(.copyOnly, .fileList(mixed)) == .copied(skippedFiles: 2, showPasteHint: false))
        let before = delivery.board.changeCount
        for action in [PasteAction.original, .copyOnly] {
            #expect(try await perform(action, .fileList(missing)) == .allFilesMissing)
            #expect(delivery.board.changeCount == before)
            #expect(!delivery.dismissed)
            #expect(delivery.posted.count == 2)
        }
        for files in [missing, mixed, valid] {
            #expect(try await perform(.plainText, .fileList(files)) == .pasted(skippedFiles: 0))
            let paths = files.map(\.path).joined(separator: "\n")
            #expect(delivery.board.readItems().first?.data("public.utf8-plain-text") == Data(paths.utf8))
            #expect(!delivery.board.types.contains("public.file-url"))
        }
    }
}

extension PasteCoordinatorTests {
    @Test func permissionAndPostingFailuresFallBackToCopyWithGuidanceAndRecoverLive() async throws {
        let copied = PasteOutcome.copied(skippedFiles: 0, showPasteHint: true)
        probe.axTrusted = false
        #expect(try await perform(.original, rich) == copied)
        #expect(try await perform(.original, rich, mode: .copyOnly, forcePaste: true) == copied)
        #expect(try await perform(.plainText, rich, mode: .copyOnly) == .copied(skippedFiles: 0, showPasteHint: false))
        probe.axTrusted = true
        probe.postEventAccess = false
        #expect(try await perform(.plainText, rich) == copied)
        #expect(delivery.resolvedAt == nil)
        probe.postEventAccess = true
        delivery.keyCode = nil
        #expect(try await perform(.original, rich) == copied)
        delivery.keyCode = 11
        delivery.denyPost = true
        #expect(try await perform(.original, rich) == copied)
        #expect(delivery.dismissed)
        #expect(delivery.posted.isEmpty)
        delivery.denyPost = false
        #expect(try await perform(.original, rich) == .pasted(skippedFiles: 0))
        #expect(delivery.posted == [11])
    }
}

extension PasteCoordinatorTests {
    @Test func interveningCopyCancelsDeliveryAndPreservesNewClipboard() async throws {
        delivery.delayPost = { [board = delivery.board] in
            board.copy([["public.utf8-plain-text": Data("later".utf8)]])
        }
        let outcome = try await perform(.original, rich)
        #expect(delivery.posted.isEmpty)
        #expect(outcome == .clipboardChanged)
        #expect(await pipeline.pollNow()?.payload == .plainText("later"))
    }

    @Test func overlappingAndCancelledActionsCannotReplaceAnInFlightPaste() async throws {
        let (posted, signal) = AsyncStream<Void>.makeStream()
        let (release, gate) = AsyncStream<Void>.makeStream()
        delivery.delayPost = {
            signal.finish()
            for await _ in release {}
        }
        let first = Task { try await perform(.original, rich) }
        for await _ in posted {}
        #expect(try await perform(.copyOnly, .plainText("stale")) == .busy)
        #expect(delivery.board.changeCount == 1)
        gate.finish()
        #expect(try await first.value == .pasted(skippedFiles: 0))
        let cancelled = Task { try await perform(.original, rich) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(delivery.board.changeCount == 1)
    }
}
