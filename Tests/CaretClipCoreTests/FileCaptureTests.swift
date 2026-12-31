import CaretClipCore
import Foundation
import Testing

@Test func fileListWinsAsOrderedExistingPathsOnly() async throws {
    let dir = URL.temporaryDirectory.appending(component: UUID().uuidString)
    let file = dir.appending(component: "你好 world.txt")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data().write(to: file)
    let board = FakePasteboard()
    let pipeline = CapturePipeline(pasteboard: board, clock: FakeClock())
    let first = ["public.file-url": file.dataRepresentation, "public.html": Data("<b>x</b>".utf8)]
    let second = ["public.file-url": dir.dataRepresentation]
    board.copy([first, second, ["public.file-url": dir.appending(component: "gone").dataRepresentation]])
    let result = try #require(await pipeline.pollNow())
    #expect(result.clip.kind == .fileList)
    #expect(result.clip.fileSnapshots.map(\.path) == [file.path, dir.path])
    #expect(result.clip.fileSnapshots.map(\.isDirectory) == [false, true])
    #expect(result.clip.fileSnapshots.first?.displayName == "你好 world.txt")
    #expect(result.clip.fileSnapshots.first?.utTypeIdentifier == "public.plain-text")
    #expect(result.payload.plainText == "\(file.path)\n\(dir.path)")
    #expect(!board.requested.contains("public.html"))
    board.copy([second, first])
    #expect(await pipeline.pollNow()?.clip.contentFingerprint != result.clip.contentFingerprint)
    board.copy([first, second])
    #expect(await pipeline.pollNow()?.clip.contentFingerprint == result.clip.contentFingerprint)
}

@Test func fileLimitSkipsWholeOversizedSelectionBeforeReadingPaths() async {
    let board = FakePasteboard()
    let pipeline = CapturePipeline(pasteboard: board, clock: FakeClock())
    let file = ["public.file-url": URL(filePath: #filePath).absoluteURL.dataRepresentation,
                "public.utf8-plain-text": Data("other".utf8)]
    board.copy(Array(repeating: file, count: 1000))
    #expect(await pipeline.pollNow()?.clip.fileSnapshots.count == 1000)
    board.copy(Array(repeating: file, count: 1001))
    let skipped = await pipeline.pollNow() == nil
    #expect(skipped)
    #expect(board.requested.count <= 1)
    board.copy([["com.apple.pasteboard.promised-file-url": Data(), "NSFilesPromisePboardType": Data(),
                 "com.apple.pasteboard.promised-suggested-file-name": Data(),
                 "public.utf8-plain-text": Data("safe".utf8)]])
    #expect(await pipeline.pollNow()?.payload == .plainText("safe"))
    #expect(board.requested == ["items", "public.utf8-plain-text"])
}

@Test func fileWritePreservesOrderAndSeparateURLsWithMetadata() async throws {
    let board = FakePasteboard()
    let pipeline = CapturePipeline(pasteboard: board, clock: FakeClock())
    let files = ["two", "one"].map {
        FileSnapshot(path: "/tmp/\($0)", displayName: $0, isDirectory: false, utTypeIdentifier: "public.data")
    }
    try await pipeline.write(.fileList(files), source: .unknown)
    #expect(await pipeline.pollNow() == nil)
    #expect(board.requested.isEmpty)
    let items = board.readItems()
    #expect(items.count == 2)
    #expect(items.allSatisfy { $0.types == ["public.file-url", AppIdentity.current.internalPasteboardType, "org.nspasteboard.source"] })
    #expect(items.compactMap { $0.data("public.file-url") }.map { String(decoding: $0, as: UTF8.self) } == ["file:///tmp/two", "file:///tmp/one"])
}
