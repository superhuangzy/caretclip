import AppKit
@testable import CaretClipApp
import CaretClipCore
import Testing

@MainActor
struct PreviewTextTests {
    @Test func firstMatchWaitsForARealViewportAndCanBeCancelledBeforeLayout() {
        for clear in [true, false] {
            let scroll = PreviewTextScrollView(frame: .zero)
            scroll.textView.string = String(repeating: "line\n", count: 300) + "needle"
            scroll.highlight(PreviewHighlights(scroll.textView.string, freeText: "needle"))
            if clear { scroll.find(SearchQuery("")) }
            let window = PanelWindow()
            window.contentView = scroll
            scroll.layoutSubtreeIfNeeded()
            #expect((scroll.contentView.bounds.minY == 0) == clear)
            #expect(scroll.textView.acceptsFirstMouse(for: nil))
        }
    }

    @Test func fileStatusChangesKeepTheCurrentPathAndNeverMatchTheStatus() async throws {
        let files = (0 ..< 60).map {
            FileSnapshot(path: "/tmp/file-\($0).txt", displayName: "file-\($0)", isDirectory: false, utTypeIdentifier: "public.text")
        }
        let scroll = PreviewTextScrollView(frame: NSRect(x: 0, y: 0, width: 348, height: 292))
        let window = PanelWindow()
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
        let query = SearchQuery("file-24 " + L10n.string("panel.unavailable"))
        let available = await PreviewText.prepare(.fileList(files), formatted: true, missing: [])
        scroll.display(available, query: query)
        try await waitForCount("1/2", in: scroll)
        scroll.jump(.nextMatch)
        scroll.scrollPreview(up: false, page: false)
        let manual = scroll.contentView.bounds.origin
        let missing = await PreviewText.prepare(.fileList(files), formatted: true, missing: [0, 24])
        scroll.display(missing, query: query)
        try await waitForCount("2/2", in: scroll)
        #expect(scroll.contentView.bounds.origin == manual)
        let path = (scroll.textView.string as NSString).range(of: "/tmp/file-24.txt")
        let colors = try renderedColors(scroll.textView)
        #expect(colors[path.location + 5]?.background == .findHighlightColor)
    }

    private func waitForCount(_ count: String, in scroll: @autoclosure () -> PreviewTextScrollView?) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while scroll()?.matchCount != count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(scroll()?.matchCount == count)
    }

    @Test func lockedPreviewUsesRenderedRichTextAndKeepsSelectionAndScrollOnClear() async throws {
        try await AppServicesTests().withApp { app in
            let source = ClipSource.application(bundleID: "org.editor", displayName: "Editor")
            let lines = String(repeating: "<p>filler</p>", count: 80)
            let html = Data("<b>needle</b>\(lines)<p>target needle</p>\(lines)".utf8)
            let payload = ClipPayload.richText(plainText: "needle target", rtf: nil, html: html)
            let clip = try await app.store.save(CapturedClip(payload: payload, source: source, copiedAt: app.clock.now))
            let panel = app.panel
            let preview = PreviewPanelController(app: app)
            defer { preview.hide() }
            let frame = CGRect(x: -20000, y: -20000, width: 348, height: 380)
            panel.open()
            panel.query = "needle"
            try await panel.refresh(in: app.store)
            panel.handle(.togglePreview)
            preview.show(clip.id, frame: frame)
            try await waitForCount("1/2", in: preview.scrollView as? PreviewTextScrollView)
            let scroll = try #require(preview.scrollView as? PreviewTextScrollView)
            let view = try #require(preview.textView)
            let selection = NSRange(location: 0, length: 6)
            view.setSelectedRange(selection)
            preview.onShortcut?(.nextMatch)
            #expect(scroll.matchCount == "2/2")
            #expect(scroll.contentView.bounds.minY > 0)

            scroll.scrollPreview(up: false, page: false)
            let reading = scroll.contentView.bounds.origin
            for input in ["needle ", "needle app:", "needle app:editor"] {
                panel.query = input
                preview.show(clip.id, frame: frame)
                #expect(scroll.matchCount == "2/2")
                #expect(scroll.contentView.bounds.origin == reading)
                #expect(panel.query == input)
            }

            panel.query = "target"
            preview.show(clip.id, frame: frame)
            try await waitForCount("1/1", in: scroll)
            #expect(view.selectedRange() == selection)
            scroll.scrollPreview(up: false, page: false)
            let manual = scroll.contentView.bounds.origin
            panel.query = "app:editor target"
            preview.show(clip.id, frame: frame)
            #expect(scroll.matchCount == "1/1")
            #expect(scroll.contentView.bounds.origin == manual)
            panel.query = "app:editor"
            preview.show(clip.id, frame: frame)
            #expect(scroll.matchCount == nil)
            #expect(try renderedColors(view).isEmpty)
            #expect(scroll.contentView.bounds.origin == manual)
            #expect(view.selectedRange() == selection)
            #expect(preview.textView === view)
            #expect(panel.preview.mode == .locked)
        }
    }

    @Test func jumpsWrapAtTheLastLogicalMatchAndAtTheCap() throws {
        let scroll = PreviewTextScrollView(frame: NSRect(x: 0, y: 0, width: 348, height: 292))
        let window = PanelWindow()
        window.contentView = scroll
        let view = scroll.textView
        view.string = "git checkout -b\n" + String(repeating: "x\n", count: 1002)
        scroll.layoutSubtreeIfNeeded()
        scroll.highlight(PreviewHighlights(view.string, freeText: "gcb it"))
        #expect(scroll.matchCount == "1/2")
        #expect(try renderedColors(view).keys.sorted() == [0, 1, 2, 4, 14])
        scroll.jump(.nextMatch)
        #expect(scroll.matchCount == "2/2")
        #expect(scroll.matchDescription == L10n.string("panel.matchCount", 2, "2"))
        let colors = try renderedColors(view)
        #expect(colors.keys.sorted() == [0, 1, 2, 4, 14])
        #expect(scroll.contentView.bounds.minY == 0)
        #expect(colors[1]?.background == .findHighlightColor)
        #expect(colors[14]?.background != .findHighlightColor)
        scroll.jump(.nextMatch)
        #expect(scroll.matchCount == "1/2")

        scroll.highlight(PreviewHighlights(view.string, freeText: "x"))
        #expect(scroll.matchCount == "1/1000+")
        #expect(scroll.matchDescription == L10n.string("panel.matchCount", 1, "1000+"))
        scroll.jump(.previousMatch)
        #expect(scroll.matchCount == "1000/1000+")
        #expect(scroll.contentView.bounds.minY > 0)
        scroll.jump(.nextMatch)
        #expect(scroll.contentView.bounds.minY == 0)
        scroll.highlight(PreviewHighlights(view.string, freeText: "none"))
        scroll.jump(.previousMatch)
        #expect(scroll.matchCount == nil)
    }

    @Test func groupedMatchesOnlyColorTheirFragmentsAndKeepRichCopiesClean() throws {
        let scroll = PreviewTextScrollView(frame: NSRect(x: 0, y: 0, width: 348, height: 292))
        let window = PanelWindow()
        window.contentView = scroll
        let view = scroll.textView
        let document = NSAttributedString(string: "git checkout -b", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.systemRed,
        ])
        view.textStorage?.setAttributedString(document)
        scroll.layoutSubtreeIfNeeded()
        scroll.highlight(PreviewHighlights(document.string, freeText: "gcb it"))
        let appearance = try renderedColors(view)
        #expect(appearance.keys.sorted() == [0, 1, 2, 4, 14])
        for offset in [0, 4, 14] {
            #expect(appearance[offset]?.background == .findHighlightColor)
            #expect(appearance[offset]?.foreground == .black)
        }
        #expect(appearance[1]?.background != .findHighlightColor)
        #expect(view.attributedString() == document)
        view.setSelectedRange(NSRange(location: 0, length: document.length))
        let board = NSPasteboard(name: .init("CaretClip.\(UUID())"))
        defer { board.releaseGlobally() }
        try #require(view.writeSelection(to: board, types: view.writablePasteboardTypes))
        let data = try #require(board.data(forType: .rtf))
        let copied = try #require(NSAttributedString(rtf: data, documentAttributes: nil))
        #expect(copied.string == document.string)
        #expect(copied.attribute(.backgroundColor, at: 0, effectiveRange: nil) == nil)
        let font = try #require(copied.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
        #expect(view.textLayoutManager != nil)
    }

    private func renderedColors(_ view: NSTextView) throws -> [Int: (background: NSColor, foreground: NSColor?)] {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.visibleRect))
        view.cacheDisplay(in: view.visibleRect, to: bitmap)
        let layout = try #require(view.textLayoutManager)
        let storage = try #require(view.textContentStorage)
        let start = storage.documentRange.location
        var result: [Int: (NSColor, NSColor?)] = [:]
        layout.enumerateRenderingAttributes(from: start, reverse: false) { _, attributes, range in
            if let background = attributes[.backgroundColor] as? NSColor {
                let lower = storage.offset(from: start, to: range.location)
                let upper = storage.offset(from: start, to: range.endLocation)
                for index in lower ..< upper {
                    result[index] = (background, attributes[.foregroundColor] as? NSColor)
                }
            }
            return true
        }
        return result
    }

    @Test func firstMatchInMixedParagraphsIsCenteredAndDocumentEdgesClamp() throws {
        let scroll = PreviewTextScrollView(frame: NSRect(x: 0, y: 0, width: 348, height: 292))
        let window = PanelWindow()
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
        let document = NSMutableAttributedString()
        for index in 0 ..< 400 {
            let line = String(repeating: "段落 \(index) 👩🏽‍💻 quick brown fox ", count: index % 8 + 1)
            let marker = index == 302 ? "needle " : ""
            document.append(NSAttributedString(string: marker + line + (index == 399 ? "tail" : "\n"), attributes: [
                .font: NSFont.systemFont(ofSize: CGFloat(10 + index % 7)),
            ]))
        }
        let view = try #require(scroll.documentView as? NSTextView)
        view.textStorage?.setAttributedString(document)
        scroll.highlight(PreviewHighlights(document.string, freeText: "needle"))
        let layout = try #require(view.textLayoutManager)
        let storage = try #require(view.textContentStorage)
        let offset = (document.string as NSString).range(of: "needle").location
        let start = try #require(storage.location(storage.documentRange.location, offsetBy: offset))
        let end = try #require(storage.location(start, offsetBy: 6))
        let hit = try #require(NSTextRange(location: start, end: end))
        var midY: CGFloat = 0
        layout.enumerateTextSegments(in: hit, type: .standard, options: .rangeNotRequired) { _, frame, _, _ in
            midY = frame.midY + view.textContainerOrigin.y
            return false
        }
        #expect(abs(scroll.contentView.bounds.midY - midY) <= 1)

        scroll.highlight(PreviewHighlights(document.string, freeText: "tail"))
        #expect(abs(scroll.contentView.bounds.maxY - view.frame.maxY) <= 1)
        scroll.highlight(PreviewHighlights(document.string, freeText: "段落"))
        #expect(scroll.contentView.bounds.minY == 0)
    }
}
