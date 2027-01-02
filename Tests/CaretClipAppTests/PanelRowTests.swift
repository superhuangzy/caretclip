@testable import CaretClipApp
import CaretClipCore
import SwiftUI
import Testing

@MainActor
struct PanelRowTests {
    @Test func literalAppWordAfterAQuotedSourceSurvivesHighlightingAndMenuSelection() async throws {
        try await AppServicesTests().withApp { app in
            let firefox = ClipSource.application(bundleID: "org.mozilla", displayName: "Firefox")
            let safari = ClipSource.application(bundleID: "com.apple.Safari", displayName: "Safari")
            let first = try await app.store.save(CapturedClip(payload: .plainText("app:notes"), source: firefox, copiedAt: .now))
            let second = try await app.store.save(CapturedClip(payload: .plainText("two app:notes"), source: safari, copiedAt: .now))
            let panel = app.panel
            let controller = QuickPanelController(app: app)
            defer { controller.dismiss() }
            panel.open()
            panel.query = #"app:"Firefox"app:notes"#
            try await panel.refresh(in: app.store)
            #expect(panel.selectedID == first.id)
            let hit = try #require(panel.hits.first)
            let key = try #require(controller.rowRequest(for: hit))
            var result: RowHighlight?
            await controller.highlight(first, for: key) { result = $0 }
            #expect(result?.ranges == [NSRange(location: 0, length: 9)])
            let preview = PreviewHighlights(first.previewTitle, freeText: panel.searchQuery.freeText)
            #expect(preview.matches.first?.first == NSRange(location: 0, length: 9))
            controller.input.chooseSource(safari)
            try await panel.refresh(in: app.store)
            #expect(panel.query == "app:notes" && panel.source == safari)
            #expect(panel.selectedID == second.id)
            controller.input.chooseSource(nil)
            try await panel.refresh(in: app.store)
            #expect(Set(panel.hits.map(\.id)) == [first.id, second.id])
        }
    }

    @Test func navigatingAndHoveringPreserveMixedAndImageRowFrames() async throws {
        try await AppServicesTests().withApp { app in
            let data = try Data(contentsOf: #require(Bundle.module.url(forResource: "status-active", withExtension: "png")))
            let metadata = ImageMetadata(uti: "public.png", width: 18, height: 18, byteSize: Int64(data.count))
            let image = try await app.store.save(CapturedClip(payload: .image(data: data, metadata: metadata), source: .unknown, copiedAt: .now))
            try await app.store.setPinned(true, for: image.id)
            let text = try await app.store.save(CapturedClip(payload: .plainText("abc"), source: .unknown, copiedAt: .now))
            let panel = app.panel
            let controller = QuickPanelController(app: app)
            defer { controller.dismiss() }
            panel.open()
            @MainActor func heights() -> [CGFloat] {
                panel.hits.map { hit in
                    let row = QuickPanelRow(hit: hit, controller: controller).buttonStyle(.plain).frame(width: 340)
                    return NSHostingView(rootView: row).fittingSize.height
                }
            }
            try await panel.refresh(in: app.store)
            #expect(panel.slots == [text.id] && panel.recentSectionID == text.id)
            #expect(heights() == [48, 28])
            panel.handle(.up)
            #expect(panel.selectedID == image.id)
            #expect(heights() == [48, 28])
            panel.hover(text.id, at: CGPoint(x: 10, y: 20))
            #expect(panel.selectedID == text.id && !panel.isKeyboardNavigating)
            #expect(heights() == [48, 28])
            panel.filter = .images
            try await panel.refresh(in: app.store)
            #expect(panel.selectedID == image.id && panel.slots.isEmpty)
            #expect(heights() == [60])
        }
    }

    @Test func footerHighlightsOnlyFreeTermsInTheUnfilteredClipSource() {
        let source = ClipSource.application(bundleID: "org.example", displayName: "🍎 Straße")
        func footer(_ query: SearchQuery, source: ClipSource) -> AttributedString {
            PanelMatchText(source: source, query: query).attributed(font: .caption, scheme: .light, contrast: .standard)
        }
        let text = footer(SearchQuery("strasse"), source: source)
        let match = text.runs.last
        #expect(match?.backgroundColor == Color.yellow.opacity(0.35))
        #expect(match.map { String(text[$0.range].characters) } == "Straße")
        for query in [SearchQuery("app:stra strasse"), SearchQuery("strasse", source: source), SearchQuery("")] {
            #expect(footer(query, source: source).runs.allSatisfy { $0.backgroundColor == nil })
        }
        let unknown = footer(SearchQuery(L10n.string("panel.unknownSource")), source: .unknown)
        #expect(unknown.runs.allSatisfy { $0.backgroundColor == nil })
    }

    @Test func discreteMatchesKeepUnmatchedLettersPlainAndUseTheSelectedRowContrast() {
        let clip = CapturedClip(payload: .plainText("git checkout -b"), source: .unknown, copiedAt: .now).clip
        let row = RowHighlight(clip, freeText: "gcb", channel: .fuzzy)
        let selected = PanelMatchText(row.text, ranges: row.ranges, selected: true)
            .attributed(font: .body, scheme: .dark, contrast: .increased)
        let matches = selected.runs.filter { $0.backgroundColor != nil }
        #expect(matches.map { String(selected[$0.range].characters) } == ["g", "c", "b"])
        for run in matches {
            #expect(run.backgroundColor == Color.white.opacity(0.90))
            #expect(run.foregroundColor == Color(white: 17 / 255))
            #expect(run.underlineStyle == Text.LineStyle.single)
            #expect(run.font == Font.body.weight(.semibold))
        }
        let unselected = PanelMatchText(row.text, ranges: row.ranges, selected: false)
            .attributed(font: .body, scheme: .dark, contrast: .standard)
        #expect(unselected.runs.first?.backgroundColor == Color.yellow.opacity(0.28))
        #expect(unselected.runs.first?.underlineStyle == nil)
    }

    @Test func promotionShowsTheSummaryWhileResolvingTheDeepMatchAndCachesOnlyTheExcerptUntilClose() async throws {
        try await AppServicesTests().withApp { app in
            let text = "git checkout -b " + String(repeating: "x", count: 70000) + " GCB"
            let clip = try await app.store.save(CapturedClip(payload: .plainText(text), source: .unknown, copiedAt: .now))
            let panel = app.panel
            let controller = QuickPanelController(app: app)
            defer { controller.dismiss() }
            panel.open()
            panel.query = "gcb"
            let prefix = try await app.store.searchPrefix(panel.query)
            panel.apply(prefix, query: panel.query, filter: .all)
            @MainActor func display() async throws -> [RowHighlight] {
                let hit = try #require(panel.hits.first)
                let key = try #require(controller.rowRequest(for: hit))
                var updates: [RowHighlight] = []
                await controller.highlight(clip, for: key) { updates.append($0) }
                return updates
            }
            let initial = try await display()
            #expect(initial.first?.ranges == [NSRange(location: 0, length: 1), NSRange(location: 4, length: 1), NSRange(location: 14, length: 1)])
            try await panel.refresh(in: app.store)
            let promoted = try await display()
            try #require(promoted.count == 2)
            #expect(promoted[0].badge == .exact && promoted[0].text == clip.previewTitle)
            #expect(promoted[1].text == "…xxxxxxxxxxx GCB")
            #expect(promoted[1].badge == nil)
            let title = PanelMatchText(row: promoted[1], selected: false)
                .attributed(font: .body, scheme: .light, contrast: .standard)
            #expect(title.runs.first?.foregroundColor == Color.secondary)
            #expect(title.runs.last?.backgroundColor == Color.yellow.opacity(0.35))
            #expect(try await display() == [promoted[1]])
            controller.dismiss()
            panel.open()
            panel.query = "gcb"
            try await panel.refresh(in: app.store)
            #expect(try await display() == promoted)
        }
    }

    @Test func reusingTheSameClipDropsEarlierSourceAndPinyinRequests() async throws {
        try await AppServicesTests().withApp { app in
            let source = ClipSource.application(bundleID: "org.example", displayName: "ZSYH")
            let clip = try await app.store.save(CapturedClip(payload: .plainText("招商银行"), source: source, copiedAt: .now))
            let panel = app.panel
            let controller = QuickPanelController(app: app)
            defer { controller.dismiss() }
            panel.open()
            @MainActor func request(_ query: String) async throws -> RowHighlightCache.Key {
                panel.query = query
                try await panel.refresh(in: app.store)
                let hit = try #require(panel.hits.first)
                return try #require(controller.rowRequest(for: hit))
            }
            let unfiltered = try await request("zsyh")
            var rows: [RowHighlight] = []
            await controller.highlight(clip, for: unfiltered) { rows.append($0) }
            #expect(rows.last?.sourceRanges == [NSRange(location: 0, length: 4)])
            panel.setSource(source)
            let initials = try await request("zsyh")
            await controller.highlight(clip, for: unfiltered) { _ in Issue.record("Earlier source filter") }
            await controller.highlight(clip, for: initials) { rows.append($0) }
            #expect(rows.last?.ranges == [NSRange(location: 0, length: 4)])
            #expect(rows.last?.sourceRanges == [])
            let pinyin = try await request("zhaoshang")
            await controller.highlight(clip, for: initials) { _ in Issue.record("Earlier query") }
            await controller.highlight(clip, for: pinyin) { rows.append($0) }
            #expect(rows.last?.ranges == [NSRange(location: 0, length: 2)])
            #expect(rows.last?.badge == nil)
            panel.query = ""
            try await panel.refresh(in: app.store)
            let hit = try #require(panel.hits.first)
            #expect(controller.rowRequest(for: hit) == nil)
        }
    }
}
