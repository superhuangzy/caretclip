import AppKit
@testable import CaretClipApp
import CaretClipCore
import Testing

struct TestClock: CaretClipCore.Clock {
    let now = Date(timeIntervalSince1970: 1234)
}

@MainActor @Test(arguments: [false, true])
func pollBetweenClearAndWriteCapturesTheCompletedVersionOnce(writeObjects: Bool) async throws {
    let board = NSPasteboard(name: .init("CaretClip.\(UUID())"))
    defer { board.releaseGlobally() }
    let pipeline = CapturePipeline(pasteboard: SystemPasteboardClient(board), clock: TestClock())
    board.clearContents()
    #expect(await pipeline.pollNow() == nil)
    let written = writeObjects ? board.writeObjects(["ready" as NSString]) : board.setString("ready", forType: .string)
    try #require(written)
    #expect(await pipeline.pollNow()?.payload == .plainText("ready"))
    #expect(await pipeline.pollNow() == nil)
}

@MainActor @Test func settingsCopiesOnlyRedactedTextAndNeverCreatesHistory() async throws {
    let board = NSPasteboard(name: .init("CaretClip.\(UUID())"))
    defer { board.releaseGlobally() }
    let clock = TestClock()
    let client = SystemPasteboardClient(board)
    let pipeline = CapturePipeline(pasteboard: client, clock: clock)
    let observer = CapturePipeline(pasteboard: client, clock: clock)
    var preferences = AppPreferences()
    preferences.privacy.appExclusions = [AppExclusion(bundleID: "io.private.example")]
    let summary = DiagnosticSummary(clock: clock, processStartedAt: clock.now, preferences: preferences,
                                    capture: .active, access: .granted)
    try await SettingsCopy.environment.write(to: pipeline, diagnostics: summary)
    let environment = try #require(board.string(forType: .string))
    #expect(environment.contains("exclusions=1"))
    #expect(!environment.contains("io.private.example"))
    #expect(await observer.pollNow() == nil)
    try await SettingsCopy.upgrade.write(to: pipeline, diagnostics: summary)
    #expect(board.string(forType: .string) == "brew upgrade --cask superhuangzy/tap/caretclip")
    #expect(await observer.pollNow() == nil)
}

@MainActor @Test func nativeUTF16HTMLProjectsTextAndPreservesTheOriginal() async throws {
    let board = NSPasteboard(name: .init("CaretClip.\(UUID())"))
    defer { board.releaseGlobally() }
    let pipeline = CapturePipeline(pasteboard: SystemPasteboardClient(board), clock: TestClock())
    let title = NSAttributedString(string: "合计 42")
    let html = try title.data(from: NSRange(location: 0, length: title.length), documentAttributes: [
        .documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf16.rawValue,
    ])
    board.clearContents()
    try #require(board.setData(html, forType: .html))
    let payload = try #require(await pipeline.pollNow()?.payload)
    #expect(payload == .richText(plainText: title.string, rtf: nil, html: html))
    let preview = PreviewText.render(payload, formatted: true)
    #expect(preview.string.trimmingCharacters(in: .whitespacesAndNewlines) == title.string)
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
