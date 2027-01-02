import CaretClipCore
import Foundation
import Testing

extension ClipStoreTests {
    @Test(arguments: [300, 70000])
    func highlightReadsOnlyPlainTextAndChecksTheExternalBlob(size: Int) async throws {
        let store = try open()
        let text = String(repeating: "x", count: size) + " git checkout -b"
        let data = Data(repeating: 42, count: 70000)
        let clip = try await store.save(capture(.richText(plainText: text, rtf: data, html: data)))
        let blobs = try #require(FileManager.default.enumerator(at: self.data, includingPropertiesForKeys: nil))
        let files = blobs.allObjects.compactMap { $0 as? URL }
        for file in files where ["rtf", "html"].contains(file.pathExtension) {
            try FileManager.default.removeItem(at: file)
        }
        #expect(try await store.loadPlainText(clip.id) == text)
        #expect(try await store.loadPlainText(UUID()) == nil)
        if size > 65536 {
            let payload = try #require(files.first { $0.pathExtension == "txt" })
            try Data(repeating: 0, count: text.utf8.count).write(to: payload)
            await #expect(throws: CocoaError.self) { _ = try await store.loadPlainText(clip.id) }
        }
    }
}

struct HighlightTests {
    @Test func logicalMatchNavigationWrapsAndOnlyResumesAnUnchangedSearch() {
        var hits = PreviewHighlights("a a a", freeText: "a")
        #expect(hits.current == 0)
        hits.advance(backward: true)
        #expect(hits.current == 2)
        hits.advance(backward: false)
        #expect(hits.current == 0)
        hits.advance(backward: true)
        var fewer = PreviewHighlights("a a", freeText: "a ")
        #expect(fewer.resume(from: hits) == true)
        #expect(fewer.current == 1)
        var changed = PreviewHighlights("b b", freeText: "b")
        #expect(changed.resume(from: fewer) == false)
        #expect(changed.current == 0)
        var empty = PreviewHighlights("b", freeText: "a")
        #expect(empty.resume(from: fewer) == false)
        empty.advance(backward: true)
        #expect(empty.current == nil)
    }

    @Test func overlappingOccurrencesPaintTheirUnionAndJumpOnceEvenAfterFolding() {
        for (text, term, range) in [("banana", "ana", NSRange(location: 1, length: 5)),
                                    ("ßbanana", "ana", NSRange(location: 2, length: 5)),
                                    ("ababa", "aba", NSRange(location: 0, length: 5))]
        {
            let clip = CapturedClip(payload: .plainText(text), source: .unknown, copiedAt: .now).clip
            #expect(RowHighlight(clip, freeText: term, channel: .exact).ranges == [range])
            #expect(PreviewHighlights(text, freeText: term).matches.map(\.first) == [range])
        }
        let dense = PreviewHighlights(String(repeating: "a", count: 512_000), freeText: "aaa")
        #expect(dense.matches.map(\.first) == [NSRange(location: 0, length: 512_000)])
    }

    @Test func deepRowIncludesNearbyTermsAcrossTheHotPrefixBoundary() {
        let text = String(repeating: "x", count: 496) + " blue " + String(repeating: "x", count: 13) + " green"
        let clip = CapturedClip(payload: .plainText(text), source: .unknown, copiedAt: .now).clip
        let row = RowHighlight(clip, freeText: "blue green", channel: .exact, plainText: text)
        #expect(row.ranges.map { (row.text as NSString).substring(with: $0) } == ["blue", "green"])
    }

    @Test func repeatedFreeWordsDoNotChangeWhichWindowCoversTheMostDistinctTerms() {
        let gap = String(repeating: "-", count: 45)
        let text = gap + "red tan" + gap + "blue green"
        let clip = CapturedClip(payload: .plainText(text), source: .unknown, copiedAt: .now).clip
        let row = RowHighlight(clip, freeText: "blue BLUE red tan green", channel: .exact)
        #expect(row.text.contains("red tan"))
    }

    @Test func rowCacheUsesRecencyAndInvalidatesOnPromotionFilteringDeletionAndClose() {
        var cache = RowHighlightCache()
        let clip = CapturedClip(payload: .plainText("a"), source: .unknown, copiedAt: .now).clip
        let value = RowHighlight(clip, freeText: "a", channel: .exact)
        func key(_ ordinal: Int, channel: ClipMatch.Channel = .exact, filtered: Bool = false) -> RowHighlightCache.Key {
            RowHighlightCache.Key(id: clip.id, freeText: "a\(ordinal)", channel: channel, sourceFiltered: filtered)
        }
        for index in 0 ..< 128 { cache[key(index)] = value }
        let first = cache[key(0)]
        #expect(first == value)
        cache[key(128)] = value
        #expect(cache[key(0)] == value)
        #expect(cache[key(1)] == nil)
        #expect(cache[key(128, channel: .fuzzy)] == nil)
        #expect(cache[key(128, filtered: true)] == nil)
        let other = RowHighlightCache.Key(id: UUID(), freeText: "a0", channel: .exact)
        cache[other] = value
        cache.remove(clip.id)
        #expect(cache[key(0)] == nil)
        #expect(cache[key(128)] == nil)
        #expect(cache[other] == value)
        cache.removeAll()
        #expect(cache[other] == nil)
    }

    @Test func fileRowUsesTheFirstMatchingSnapshotEvenWhenNamesFallOutsideTheTitle() {
        func snapshot(_ path: String, name: String) -> FileSnapshot {
            FileSnapshot(path: path, displayName: name, isDirectory: false, utTypeIdentifier: "public.text")
        }
        var files = Array(repeating: snapshot("/tmp/file.txt", name: "file.txt"), count: 30)
        files.append(snapshot("/review/first.txt", name: "first.txt"))
        files.append(snapshot("/review/later.txt", name: "special.txt"))
        let clip = CapturedClip(payload: .fileList(files), source: .unknown, copiedAt: .now).clip
        let path = RowHighlight(clip, freeText: "REVIEW txt", channel: .path)
        #expect(path.text == "/review/first.txt")
        #expect(path.ranges == [NSRange(location: 1, length: 6), NSRange(location: 14, length: 3)])
        #expect(path.badge == .path)
        #expect(!path.needsPlainText)
        let name = RowHighlight(clip, freeText: "special", channel: .exact)
        #expect(name.text.hasSuffix("special.txt"))
        #expect(!name.ranges.isEmpty)
        #expect(!name.needsPlainText)
    }

    @Test func deepExactPromotionReplacesTheFuzzyTitleWithASmallCleanExcerpt() {
        let gap = String(repeating: "x", count: 100_000)
        let text = "git checkout -b " + gap + "\u{200B}GCB\nStraße👩‍💻" + gap + " GCB"
        let clip = CapturedClip(payload: .plainText(text), source: .unknown, copiedAt: .now).clip
        let waiting = RowHighlight(clip, freeText: "gcb", channel: .exact)
        #expect(waiting.needsPlainText)
        #expect(waiting.badge == .exact)
        let row = RowHighlight(clip, freeText: "gcb STRASSE", channel: .exact, plainText: text)
        #expect(row.text.hasPrefix("…xxxxxxxxxxxxGCB Straße👩‍💻"))
        #expect(row.text.count <= 272)
        #expect(row.ranges == [NSRange(location: 13, length: 3), NSRange(location: 17, length: 6)])
        #expect(row.badge == nil)
        let preview = PreviewHighlights(text.clipDisplayText, freeText: "gcb strasse")
        #expect(preview.matches.map(\.first.location) == [100_016, 100_020, 200_032])
    }

    @Test func fuzzyRowCanResolveAfterTheTitleButOnlyWithinTheFirst512Bytes() {
        let text = String(repeating: "x", count: 300) + " git checkout -b" + String(repeating: "x", count: 300) + " g--c--b"
        let clip = CapturedClip(payload: .plainText(text), source: .unknown, copiedAt: .now).clip
        let summary = RowHighlight(clip, freeText: "gcb", channel: .fuzzy)
        #expect(summary.needsPlainText)
        #expect(summary.text == clip.previewTitle)
        #expect(summary.badge == .fuzzy)
        let resolved = RowHighlight(clip, freeText: "gcb", channel: .fuzzy, plainText: text)
        #expect(resolved.text.hasPrefix("…xxxxxxxxxxx git checkout -b"))
        #expect(resolved.badge == nil)
        #expect(!resolved.needsPlainText)
        #expect(resolved.ranges == [NSRange(location: 13, length: 1), NSRange(location: 17, length: 1), NSRange(location: 27, length: 1)])
        let unindexed = String(repeating: "x", count: 512) + " git checkout -b 招商银行"
        #expect(PreviewHighlights(unindexed, freeText: "gcb zsyh").matches.isEmpty)
    }

    @Test func rowPreservesTheFirstThirtyVisualUnitsAndAnchorsTheEarliestDensestWindow() {
        func row(_ text: String, freeText: String) -> RowHighlight {
            let clip = CapturedClip(payload: .plainText(text), source: .unknown, copiedAt: .now).clip
            return RowHighlight(clip, freeText: freeText, channel: .exact)
        }
        let head = String(repeating: "中Ａ👩‍💻", count: 5)
        let safe = row(head + "hit", freeText: "hit")
        #expect(!safe.hasLeadingEllipsis)
        #expect(safe.text == head + "hit")
        let deep = row("x" + head + "hit", freeText: "hit")
        #expect(deep.hasLeadingEllipsis)
        #expect(deep.text == "…中Ａ👩‍💻中Ａ👩‍💻hit")
        #expect(deep.ranges == [NSRange(location: 15, length: 3)])

        let gap = String(repeating: "x", count: 40)
        let middle = "12345678901red 🐾 blue"
        let dense = row(gap + "red" + gap + "/" + middle + gap + "red blue", freeText: "blue red")
        #expect(dense.text.hasPrefix("…" + middle))
        #expect(dense.ranges.first == NSRange(location: 12, length: 3))
        let apart = row(gap + "red" + gap + "blue", freeText: "blue red")
        #expect(apart.text.hasPrefix("…xxxxxxxxxxxxred"))
    }

    @Test func mixedRichTextRowPaintsTheCleanSingleLineAndItsSource() {
        let text = "👩‍💻\u{FFFC} 招商\n\n\u{200C}银行\u{200B} git checkout -b"
        let clip = CapturedClip(payload: .richText(plainText: text, rtf: Data(), html: nil),
                                source: .application(bundleID: "sample", displayName: "Straße"), copiedAt: .now).clip
        let query = "zsyh gcb strasse"
        let row = RowHighlight(clip, freeText: query, channel: .source)
        #expect(row.text == "👩‍💻 招商 银行 git checkout -b")
        #expect(row.ranges == [
            NSRange(location: 6, length: 2), NSRange(location: 9, length: 2), NSRange(location: 12, length: 1),
            NSRange(location: 16, length: 1), NSRange(location: 26, length: 1),
        ])
        #expect(!row.needsPlainText)
        #expect(row.sourceRanges == [NSRange(location: 0, length: 6)])
        #expect(RowHighlight.sourceRanges(in: "Straße", query: SearchQuery(query)) == row.sourceRanges)
    }

    @Test func imageHighlightsUseTheFormattedTitleAndOnlyUnfilteredSourceName() {
        let image = ImageMetadata(uti: "public.png", width: 1200, height: 800, byteSize: 30)
        let clip = CapturedClip(payload: .image(data: Data(), metadata: image),
                                source: .application(bundleID: "sample", displayName: "Png Editor"), copiedAt: .now).clip
        let row = RowHighlight(clip, freeText: "png 800", channel: .exact)
        #expect(row.text == "PNG  1200 × 800")
        for query in ["1200×800", "png 1200×800", "public.png 1200×800"] {
            let dimensions = RowHighlight(clip, freeText: query, channel: .exact)
            let painted = dimensions.ranges.map { (dimensions.text as NSString).substring(with: $0) }
            #expect(painted == (query.contains("png") ? ["PNG", "1200 × 800"] : ["1200 × 800"]))
        }
        #expect(row.ranges == [NSRange(location: 0, length: 3), NSRange(location: 12, length: 3)])
        #expect(row.sourceRanges == [NSRange(location: 0, length: 3)])
        #expect(!row.needsPlainText)
        #expect(row.badge == nil)
        let filtered = RowHighlight(clip, freeText: "png", channel: .exact, sourceFiltered: true)
        #expect(filtered.sourceRanges.isEmpty)
        #expect(RowHighlight(clip, freeText: " ", channel: nil).ranges.isEmpty)
    }

    @Test func independentInitialsForIsolatedPolyphonesShareCharacterPositions() {
        let text = "单 曾 老师"
        for query in ["szls", "scls", "dzls", "dcls"] {
            let matches = PreviewHighlights(text, freeText: query).matches
            #expect(matches.first?.ranges == [
                NSRange(location: 0, length: 1), NSRange(location: 2, length: 1), NSRange(location: 4, length: 2),
            ], "\(query)")
        }
        #expect(PreviewHighlights(text, freeText: "szs").matches.first?.ranges.last == NSRange(location: 5, length: 1))
        #expect(PreviewHighlights("单", freeText: "ds").matches.isEmpty)
    }

    @Test func phoneticsMapOnlyMatchedSyllablesAcrossPunctuationAndLatinText() {
        let text = "招商-EU 银行"
        let full = PreviewHighlights(text, freeText: "shāngyín")
        let initials = PreviewHighlights(text, freeText: "zsyh")
        let skipped = PreviewHighlights(text, freeText: "zyh")
        #expect(full.matches.first?.ranges == [NSRange(location: 1, length: 1), NSRange(location: 6, length: 1)])
        #expect(initials.matches.first?.ranges == [NSRange(location: 0, length: 2), NSRange(location: 6, length: 2)])
        #expect(skipped.matches.first?.ranges == [NSRange(location: 0, length: 1), NSRange(location: 6, length: 2)])
    }

    @Test func aWordSharingAFuzzyFragmentJoinsItsJumpButGapsRemainIndependent() {
        let hits = PreviewHighlights("git checkout -b", freeText: "it checkout gcb")
        #expect(hits.matches.map(\.ranges) == [
            [NSRange(location: 0, length: 1), NSRange(location: 4, length: 8), NSRange(location: 14, length: 1)],
            [NSRange(location: 1, length: 2)],
        ])
    }

    @Test func oneFuzzyJumpPaintsOnlyTheLettersFromTheBestAlignment() throws {
        let hits = PreviewHighlights("git checkout -b", freeText: "gcb")
        #expect(hits.matches.count == 1)
        let match = try #require(hits.matches.first)
        #expect(match.first == NSRange(location: 0, length: 1))
        #expect(match.ranges == [
            NSRange(location: 0, length: 1), NSRange(location: 4, length: 1),
            NSRange(location: 14, length: 1),
        ])
        let better = PreviewHighlights("ggggc123b git checkout -b", freeText: "gcb")
        #expect(better.matches.first?.first == NSRange(location: 10, length: 1))
    }

    @Test func previewMergesOverlapsBeforeCappingInDocumentOrder() {
        let text = "ßx " + String(repeating: "aa.", count: 200_000)
        let result = PreviewHighlights(text, freeText: "a x ss s")
        #expect(result.isCapped)
        #expect(result.matches.count == 1000)
        #expect(result.matches.prefix(4).map(\.first) == [
            NSRange(location: 0, length: 1), NSRange(location: 1, length: 1),
            NSRange(location: 3, length: 1), NSRange(location: 4, length: 1),
        ])
        #expect(result.matches.last?.first == NSRange(location: 1498, length: 1))
    }

    @Test func previewUsesWholeOriginalGraphemesForFoldedMatches() {
        let result = PreviewHighlights("Straße z\u{301} 👩‍💻", freeText: "👩 z STRAS")
        #expect(result.matches.map(\.first) == [
            NSRange(location: 0, length: 5),
            NSRange(location: 7, length: 2),
            NSRange(location: 10, length: 5),
        ])
    }
}
