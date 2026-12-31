import AppKit
@testable import CaretClipApp
import CaretClipCore
import Testing

struct TestClock: CaretClipCore.Clock {
    let now = Date(timeIntervalSince1970: 1234)
}

@MainActor @Test func privateBoardPreservesRichTextAndPreventsRecapture() async throws {
    let board = NSPasteboard(name: .init("CaretClip.\(UUID())"))
    defer { board.releaseGlobally() }
    let client = SystemPasteboardClient(board)
    let pipeline = CapturePipeline(pasteboard: client, clock: TestClock())
    let observer = CapturePipeline(pasteboard: client, clock: TestClock())
    let rtf = Data(#"{\rtf1\ansi hello}"#.utf8)
    let html = Data("<b>hello</b>".utf8)
    board.clearContents()
    #expect(board.setString("hello", forType: .string))
    #expect(board.setData(rtf, forType: .rtf))
    #expect(board.setData(html, forType: .html))
    #expect(board.setString("", forType: .init(CapturePrivacy.sourceType)))
    #expect(client.plainText(fromRTF: rtf) == "hello")
    let clip = try #require(await pipeline.pollNow(source: .application(bundleID: "test", displayName: "Test")))
    #expect(clip.clip.source == .unknown)
    #expect(clip.payload == .richText(plainText: "hello", rtf: rtf, html: html))

    try await pipeline.write(clip.payload, source: clip.clip.source)
    #expect(board.string(forType: .string) == "hello")
    #expect(board.data(forType: .rtf) == rtf)
    #expect(board.data(forType: .html) == html)
    #expect(board.data(forType: .init(AppIdentity.current.internalPasteboardType)) == Data())
    #expect(await pipeline.pollNow() == nil)
    #expect(await observer.pollNow() == nil)
}

@MainActor @Test func privateBoardRoundTripsOrderedFileURLsAndSource() async throws {
    let board = NSPasteboard(name: .init("CaretClip.\(UUID())"))
    defer { board.releaseGlobally() }
    let client = SystemPasteboardClient(board)
    let pipeline = CapturePipeline(pasteboard: client, clock: TestClock())
    let file = URL(filePath: #filePath).standardizedFileURL
    let urls = [file, file.deletingLastPathComponent()]
    board.clearContents()
    #expect(board.writeObjects(urls as [NSURL]))
    let source = ClipSource.application(bundleID: "example.files", displayName: "Files")
    let clip = try #require(await pipeline.pollNow(source: source))
    #expect(clip.payload.fileSnapshots.map(\.path) == urls.map(\.path))
    try await pipeline.write(clip.payload, source: clip.clip.source)
    let result = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    #expect(result?.map(\.path) == urls.map(\.path))
    for item in try #require(board.pasteboardItems) {
        #expect(item.string(forType: .init(CapturePrivacy.sourceType)) == "example.files")
        #expect(item.data(forType: .init(AppIdentity.current.internalPasteboardType)) == Data())
    }
}
