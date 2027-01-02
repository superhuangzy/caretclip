import CaretClipCore
import Foundation
import Testing

extension ClipStoreTests {
    @Test(arguments: [
        ("账单 APP:\"Visual Studio Code\" zsyh", "账单 zsyh", "Visual Studio Code"),
        ("app:notes error app:safari", "error", "safari"),
        ("myapp:foo\tapp:\"Visual Studio", "myapp:foo", "Visual Studio"),
        ("app:notes app:", "", nil),
        ("error app:\"\"", "error", nil),
        ("  两个   词 ", "  两个   词 ", nil),
    ])
    func sourceFragmentsPreserveInputAndUseOnlyTheLastValue(input: String, free: String, source: String?) {
        let query = SearchQuery(input)
        #expect(query.raw == input)
        #expect(query.freeText == free)
        #expect(query.sourceValue == source)
        #expect(query.hasFreeTerms == !free.isEmpty)
    }

    @Test func selectedSourceUsesIdentityWhileTypedValuesMatchAllRetainedAliases() async throws {
        let store = try open()
        let finder = ClipSource.application(bundleID: "com.apple.finder", displayName: "Finder")
        let localized = ClipSource.application(bundleID: "com.apple.finder", displayName: "访达")
        let other = ClipSource.application(bundleID: "com.google.other", displayName: "Finder")
        let code = ClipSource.application(bundleID: "com.microsoft.VSCode", displayName: "Visual Studio Code")
        let first = try await store.save(capture(.plainText("one"), source: finder))
        let second = try await store.save(capture(.plainText("two"), source: localized))
        let third = try await store.save(capture(.plainText("three"), source: other))
        let fourth = try await store.save(capture(.plainText("four"), source: .application(bundleID: "org.drive", displayName: "Google Drive")))
        let fifth = try await store.save(capture(.plainText("five"), source: code))
        let unknown = try await store.save(capture(.plainText("six"), source: .unknown))

        for warm in [false, true] {
            if warm { try await store.warmSearch() }
            #expect(try await store.searchPrefix("", source: finder).hits.map(\.id) == [second.id, first.id])
            #expect(try await store.searchPrefix("app:", source: other).hits.map(\.id) == [third.id])
            #expect(try await store.searchPrefix("app:GOOGLE", source: finder).hits.map(\.id) == [fourth.id, third.id])
            #expect(try await store.searchPrefix("app:finder").hits.map(\.id) == [third.id, second.id, first.id])
            for value in ["访达", "fangda", "FD", "apple"] {
                #expect(try await store.searchPrefix("app:\(value)").hits.map(\.id) == [second.id, first.id])
            }
            for value in ["vscode", "\"Visual Studio Code\"", "\"Visual Stu"] {
                #expect(try await store.searchPrefix("app:\(value)").hits.map(\.id) == [fifth.id])
            }
            #expect(try await store.searchPrefix("", source: .unknown).hits.map(\.id) == [unknown.id])
            for value in ["未知", "UNKNOWN"] {
                #expect(try await store.searchPrefix("app:\(value)").hits.map(\.id) == [unknown.id])
            }
            #expect(try await store.searchPrefix("app:one").hits.isEmpty)
            #expect(try await store.searchPrefix("访达").hits.map(\.id) == [second.id])
        }
    }

    @Test func sourceFilterSuppressesMetadataAndRestrictsDeepMatchesAndPromotions() async throws {
        let store = try open()
        let firefox = ClipSource.application(bundleID: "org.mozilla.firefox", displayName: "Firefox")
        let prefix = String(repeating: "x", count: 70000)
        let hot = try await store.save(capture(.plainText("项目"), source: firefox))
        let deep = try await store.save(capture(.plainText(prefix + " Firefox 项目"), source: firefox))
        let promoted = try await store.save(capture(.plainText("f-i-r-e-f-o-x " + prefix + " Firefox"), source: firefox))
        try await store.setPinned(true, for: promoted.id)
        try await store.save(capture(.plainText(prefix + " Firefox 项目 elsewhere")))
        try await store.save(capture(.plainText("f-i-r-e-f-o-x " + prefix + " Firefox elsewhere")))
        try await store.warmSearch()

        var short: [ClipSearchResults] = []
        for try await frame in store.search("app:firefox 项目") { short.append(frame) }
        #expect(short.count == 1)
        #expect(short.first?.hits.map(\.id) == [hot.id])
        var pages: [ClipSearchResults] = []
        for try await page in store.search("app:firefox firefox") { pages.append(page) }
        try #require(pages.count == 2)
        #expect(pages[0].hits.map(\.id) == [promoted.id])
        #expect(pages[0].hits.first?.channel == .fuzzy)
        #expect(pages[1].hits.map(\.id) == [promoted.id, deep.id])
        #expect(pages[1].hits.allSatisfy { $0.channel == .exact })
        #expect(pages[1].counts == [.all: 2, .text: 2, .pinned: 1, .files: 0, .images: 0])
        for try await page in store.search("app:firefox firefox 项目", incremental: false) {
            #expect(page.hits.map(\.id) == [deep.id])
        }
    }

    @Test func liveSourceSelectionRefreshesPastTheColdPageAndReusedSlots() async throws {
        let store = try open()
        let selected = ClipSource.application(bundleID: "org.browser", displayName: "Browser")
        let other = ClipSource.application(bundleID: "org.other", displayName: "Browser")
        let old = try await store.save(capture(.plainText("needle"), source: selected))
        for index in 0 ..< 50 { try await store.save(capture(.plainText("needle \(index)"), source: other)) }
        var frames: [ClipSearchResults] = []
        for try await page in store.search("", source: selected) { frames.append(page) }
        #expect(frames.first?.hits.isEmpty == true)
        #expect(frames.last?.hits.map(\.id) == [old.id])
        #expect(try await store.sourceGroups().map(\.count) == [50, 1])

        var stream = store.search("needle", source: selected, live: true, incremental: false).makeAsyncIterator()
        #expect(try await stream.next()?.hits.map(\.id) == [old.id])
        try await store.delete(old.id)
        #expect(try await stream.next()?.hits.isEmpty == true)
        let prefix = String(repeating: "x", count: 600)
        try await store.save(capture(.plainText(prefix + " needle"), source: .unknown))
        #expect(try await stream.next()?.hits.isEmpty == true)
        let restored = try await store.save(capture(.plainText(prefix + " needle again"), source: selected))
        #expect(try await stream.next()?.hits.map(\.id) == [restored.id])
        try await store.close()
    }

    @Test func mixedHotAndDeepTermsFindShortSuffixesInEitherOrderWithoutDuplicates() async throws {
        let store = try open()
        let prefix = "招商银行 " + String(repeating: "x", count: 600)
        let match = try await store.save(capture(.plainText(prefix + " 项目单")))
        try await store.save(capture(.plainText(prefix + " 客户")))
        let both = try await store.save(capture(.plainText(prefix + " zsyh 项目单")))
        try await store.warmSearch()
        for query in ["zsyh 项目", "项目 zsyh", "zsyh 项目单", "招商银行 项目"] {
            var last: ClipSearchResults?
            for try await page in store.search(query) { last = page }
            #expect(Set(last?.hits.map(\.id) ?? []) == [match.id, both.id], "\(query)")
            #expect(last?.counts[.all] == 2)
        }
        #expect(try await store.searchPrefix("项目").hits.isEmpty)
    }

    @Test func isolatedInitialsBelongToOneSyllableEvenAfterReopening() async throws {
        let store = try open()
        let single = try await store.save(capture(.plainText("单")))
        let name = try await store.save(capture(.plainText("单先生")))
        let teacher = try await store.save(capture(.plainText("曾 老师")))
        let pair = try await store.save(capture(.plainText("单 曾 老师")))
        try await store.warmSearch()
        #expect(try await store.searchPrefix("sxs").hits.map(\.id) == [name.id])
        try await store.database.write { db in
            try db.execute(sql: "UPDATE clips SET pinyin_initials = 'dxss' WHERE id = ?", arguments: [name.id])
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'positionalInitials'")
        }
        try await store.close()
        let reopened = try open()
        try await reopened.warmSearch()
        for (query, id) in [("sxs", name.id), ("dxs", name.id), ("zls", teacher.id), ("cls", teacher.id),
                            ("szls", pair.id), ("scls", pair.id), ("dzls", pair.id), ("dzs", pair.id), ("s", single.id)]
        {
            #expect(try await reopened.searchPrefix(query).hits.contains { $0.id == id }, "\(query)")
        }
        #expect(try await !reopened.searchPrefix("ds").hits.contains { $0.id == single.id })
        #expect(try await !reopened.searchPrefix("dxss").hits.contains { $0.id == name.id })
    }

    @Test func unicodeCaseFoldingIsConsistentAcrossPrefixSourceAndDeepText() async throws {
        let store = try open()
        let source = ClipSource.application(bundleID: "test", displayName: "Straße")
        let app = try await store.save(CapturedClip(payload: .plainText("other"), source: source, copiedAt: clock.now))
        let title = "ǅEN Straße ΑΘΗΝΟΣ"
        let hot = try await store.save(capture(.plainText(title)))
        let deep = try await store.save(capture(.plainText(String(repeating: "x", count: 600) + title)))
        try await store.warmSearch()
        for query in ["ǅEN", "ǆen", "straße", "STRASSE", "αθηνος"] {
            var last: ClipSearchResults?
            for try await page in store.search(query) { last = page }
            #expect(last?.hits.filter { $0.channel == .exact }.map(\.id) == [hot.id, deep.id], "\(query)")
        }
        #expect(try await store.searchPrefix("STRASSE").hits.last?.id == app.id)
        #expect(try await store.load(hot.id)?.payload.plainText == title)
    }

    @Test func upgradeReindexesLegacyUnicodePostingsAndChecksTheWholePhrase() async throws {
        let original = try open()
        let prefix = String(repeating: "x", count: 600)
        let saved = try await original.save(capture(.plainText(prefix + " Straße batch-completed")))
        try await original.setPinned(true, for: saved.id)
        try await original.save(capture(.plainText(prefix + " batch-skipped-then-aborted")))
        try await original.database.write { db in
            try db.execute(sql: """
            INSERT INTO clips_fts(clips_fts) VALUES ('delete-all');
            INSERT INTO clips_fts(rowid, body) SELECT c.row_id, CAST(p.inline_data AS TEXT)
              FROM clips c JOIN clip_payloads p ON c.id = p.clip_id WHERE p.role = 'plainText';
            DELETE FROM grdb_migrations WHERE identifier = 'foldedSearchText';
            """)
        }
        try await original.close()
        let reopened = try open()
        for query in ["STRASSE", "batch-completed"] {
            var matches: [ClipMatch] = []
            for try await page in reopened.search(query) { matches = page.hits }
            #expect(matches.map(\.id) == [saved.id])
            #expect(matches.first?.isPinned == true)
        }
        #expect(try await reopened.load(saved.id)?.payload.plainText == prefix + " Straße batch-completed")
    }

    @Test(arguments: [550, 70000])
    func deepSearchFindsTextAfterNULAndKeepsOriginalBytes(length: Int) async throws {
        let store = try open()
        let clip = capture(.plainText(String(repeating: "x", count: length) + "\0needle keep"))
        try await store.save(clip)
        try await store.warmSearch()
        for query in ["needle", "needle 编辑"] {
            var ids: [UUID] = []
            for try await page in store.search(query) { ids = page.hits.map(\.id) }
            #expect(ids == [clip.clip.id])
        }
        #expect(try await store.load(clip.clip.id)?.payload.components == clip.payload.components)
        try await store.delete(clip.clip.id)
        try await store.database.write { db in
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts, rank) VALUES ('integrity-check', 1)")
        }
    }

    @Test func deepPathsRequireEveryTermAcrossChineseMixedCaseAndAccentedPinyin() async throws {
        let store = try open()
        func files(_ folder: String) -> CapturedClip {
            let name = "招商银行.txt"
            return capture(.fileList([
                FileSnapshot(path: "/drafts/notes.txt", displayName: "notes.txt", isDirectory: false, utTypeIdentifier: "public.text"),
                FileSnapshot(path: "/\(folder)/\(name)", displayName: name, isDirectory: false, utTypeIdentifier: "public.text"),
            ]))
        }
        let match = try await store.save(files("离线校验/ReView"))
        try await store.save(files("离线校验/Drafts"))
        try await store.save(files("离线备份/Review"))
        try await store.warmSearch()
        for input in ["zhāoshāng REVIEW 离线校验", "离线校验 review ZSYH"] {
            var pages: [ClipSearchResults] = []
            for try await page in store.search(input) { pages.append(page) }
            #expect(pages.first?.hits.isEmpty == true)
            #expect(pages.last?.hits.map(\.id) == [match.id])
            #expect(pages.last?.hits.first?.channel == .path)
        }
    }

    @Test func deepExactMatchPromotesAnExistingSourceHitWithoutDoubleCounting() async throws {
        let store = try open()
        let source = ClipSource.application(bundleID: "org.app", displayName: "Mark")
        let deep = CapturedClip(payload: .plainText(String(repeating: "x", count: 512) + "Mark"),
                                source: source, copiedAt: clock.now)
        try await store.save(deep)
        try await store.save(CapturedClip(payload: .plainText("body"), source: source, copiedAt: clock.now))
        try await store.warmSearch()
        for limit in [1, 2] {
            var last: ClipSearchResults?
            for try await result in store.search("mark", limit: limit) { last = result }
            #expect(last?.hits.first?.id == deep.clip.id)
            #expect(last?.hits.first?.channel == .exact)
            #expect(last?.counts[.all] == 2)
            #expect(last?.hits.count == limit)
        }
    }

    @Test func fullSearchPromotesEveryOverlappingSourceHitWithoutDuplicates() async throws {
        let store = try open()
        let source = ClipSource.application(bundleID: "org.app", displayName: "Mark")
        let prefix = String(repeating: "x", count: 512)
        var ids: [UUID] = []
        for index in 0 ..< 256 {
            let clip = CapturedClip(payload: .plainText(prefix + "Mark \(index)"), source: source,
                                    copiedAt: clock.now.addingTimeInterval(-Double(index)))
            try await store.save(clip)
            ids.append(clip.clip.id)
        }
        try await store.warmSearch()
        var pages: [ClipSearchResults] = []
        for try await page in store.search("mark", limit: .max) { pages.append(page) }
        try #require(pages.count == 2)
        #expect(pages[0].hits.allSatisfy { $0.channel == .source })
        #expect(pages[1].hits.allSatisfy { $0.channel == .exact })
        for page in pages {
            #expect(page.hits.map(\.id) == ids)
            #expect(page.counts[.all] == ids.count)
        }
    }

    @Test func upgradesLegacyEmptyPinyinAndUnsafePreviewWithoutChangingPayloads() async throws {
        let original = try open()
        let text = capture(.plainText("招商银行"))
        let whitespace = capture(.richText(plainText: "\t\r\n", rtf: nil, html: nil))
        try await original.save(text)
        try await original.save(whitespace)
        try await original.database.write { db in
            try db.execute(sql: "UPDATE clips SET pinyin_full = '', pinyin_initials = ''")
            try db.execute(sql: "UPDATE clips SET preview_title = ? WHERE kind = 'richText'", arguments: ["\t\r\n"])
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'searchProjections'")
        }
        try await original.close()
        let reopened = try open()
        try await reopened.warmSearch()
        #expect(try await reopened.searchPrefix("zsyh").hits.map(\.id) == [text.clip.id])
        #expect(try await reopened.load(text.clip.id) == text)
        #expect(try await reopened.load(whitespace.clip.id) == whitespace)
    }

    @Test func trigramAddsOnlyVerifiedLongBodyAndPathMatchesWithoutDuplicates() async throws {
        let store = try open()
        let tail = "needle \"OR\" 隐秘锚点"
        let body = "招商银行 " + String(repeating: "x", count: 66000) + tail
        let deep = try await store.save(capture(.plainText(body)))
        let both = try await store.save(capture(.plainText(tail + String(repeating: "y", count: 512))))
        let files = (0 ..< 1000).map { index in
            FileSnapshot(path: "/dir/\(index == 999 ? "needle/隐秘锚点" : "archive")/\(index).txt",
                         displayName: "\(index).txt", isDirectory: false, utTypeIdentifier: "public.text")
        }
        let file = try await store.save(capture(.fileList(files)))
        try await store.setPinned(true, for: file.id)
        try await store.warmSearch()
        func frames(_ query: String, _ filter: ClipFilter = .all) async throws -> [ClipSearchResults] {
            var values: [ClipSearchResults] = []
            for try await result in store.search(query, filter: filter) { values.append(result) }
            return values
        }
        for short in ["锚", "隐秘", "隐 秘"] {
            let results = try await frames(short)
            #expect(results.count == 1)
            #expect(results.first?.hits.map(\.id) == [both.id])
        }
        let results = try await frames("NEEDLE")
        #expect(results.first?.hits.map(\.id) == [both.id])
        #expect(results.last?.hits.map(\.id) == [both.id, deep.id, file.id])
        #expect(results.last?.hits.map(\.channel) == [.exact, .exact, .path])
        #expect(results.last?.counts == [.all: 3, .text: 2, .files: 1, .images: 0, .pinned: 1])
        #expect(try await frames("zsyh 隐秘锚点 编辑").last?.hits.map(\.id) == [deep.id])
        #expect(try await frames("隐秘锚点 ZSYH 缺失").last?.hits.isEmpty == true)
        #expect(try await frames("NEEDLE \"OR\"", .text).last?.hits.map(\.id) == [both.id, deep.id])
        #expect(try await frames("编辑 999.txt 隐秘锚", .pinned).last?.hits.map(\.id) == [file.id])
        try await store.delete(file.id)
        #expect(try await frames("隐秘锚", .files).last?.hits.isEmpty == true)
    }

    @Test func fourShardsMatchSerialOrderingCountsAndLimitsForSameCorpus() async throws {
        let store = try open()
        try await store.applyRetention(RetentionPolicy(countLimit: nil, byteLimit: nil))
        let editor = ClipSource.application(bundleID: "org.example", displayName: "编辑")
        for number in 0 ..< 4003 {
            let text = number.isMultiple(of: 2) ? "招商银行 git checkout -b" : "GitCheckoutBranch 项目"
            var clip = capture(.plainText("\(text) \(number)"), source: number.isMultiple(of: 3) ? .unknown : editor)
            if number.isMultiple(of: 7) { clip.clip.pinnedAt = clock.now }
            try await store.save(clip)
        }
        try await store.warmSearch()
        let cases = [("", ClipFilter.all, 50), ("gcb", .all, 4003), ("银行 gcb", .pinned, 17),
                     ("zsyh", .text, 100), ("app:unknown gcb", .pinned, 17)]
        for (input, filter, limit) in cases {
            let serial = try await store.searchPrefix(input, filter: filter, limit: limit, serial: true)
            let parallel = try await store.searchPrefix(input, filter: filter, limit: limit)
            #expect(parallel == serial)
            #expect(parallel.hits.count == limit)
            let full = try await store.searchPrefix(input, filter: filter, limit: .max)
            #expect(parallel.hits == Array(full.hits.prefix(limit)))
            #expect(parallel.counts == full.counts)
        }
        let counts = try await store.searchPrefix("gcb", filter: .pinned, source: .unknown, limit: 0).counts
        #expect(counts == [.all: 1335, .text: 1335, .pinned: 191, .images: 0, .files: 0])
    }

    @Test func denseResultsUseActivityThenRowIDForTiesEvenAfterReuse() async throws {
        let store = try open()
        var ids: [UUID] = []
        for index in 1000 ..< 1600 {
            let clip = try await store.save(capture(.plainText("sample \(index)")))
            ids.append(clip.id)
        }
        let first = ids.removeFirst()
        let second = ids.removeFirst()
        try await store.recordPaste(second)
        clock.now.addTimeInterval(1)
        try await store.recordPaste(first)
        try await store.warmSearch()
        let all = try await store.searchPrefix("e", limit: .max)
        #expect(all.hits.map(\.id) == [first, second] + ids.reversed())
        #expect(try await store.searchPrefix("e", limit: 90).hits == Array(all.hits.prefix(90)))
    }

    @Test func firstSearchPublishesSQLitePageThenRefreshesAfterWarmup() async throws {
        let store = try open()
        let old = try await store.save(capture(.plainText("招商银行")))
        for number in 0 ..< 50 { try await store.save(capture(.plainText("recent \(number)"))) }
        try await store.close()
        let reopened = try open()
        let page = try await reopened.recent()
        #expect(page.count == 50)
        let prefix = try await reopened.searchPrefix("")
        #expect(prefix.hits.map(\.id) == page.map(\.id))
        var frames: [ClipSearchResults] = []
        for try await frame in reopened.search("银行") { frames.append(frame) }
        #expect(frames.first?.hits.isEmpty == true)
        #expect(frames.last?.hits.map(\.id) == [old.id])
        #expect(try await reopened.searchPrefix("zsyh").hits.map(\.id) == [old.id])
    }

    @Test func warmResultsFollowOnlyCommittedCapturesReusePinsAndAllEvictions() async throws {
        let store = try open()
        try await store.warmSearch()
        let first = try await store.save(capture(.plainText("git checkout -b")))
        let other = try await store.save(capture(.plainText("gitcheckoutb")))
        #expect(try await store.searchPrefix("gcb").hits.map(\.id) == [first.id, other.id])
        try await store.setPinned(true, for: other.id)
        #expect(try await store.searchPrefix("gcb").hits.first?.id == other.id)
        #expect(try await store.searchPrefix("gcb", filter: .pinned).hits.map(\.id) == [other.id])
        try await store.setPinned(false, for: other.id)
        clock.now.addTimeInterval(3600)
        try await store.recordPaste(first.id)
        #expect(try await store.searchPrefix("").hits.first?.id == first.id)
        clock.now.addTimeInterval(3600)
        try await store.save(capture(.plainText("gitcheckoutb")))
        #expect(try await store.searchPrefix("").hits.map(\.id) == [other.id, first.id])
        await store.setCASFault { if $0 == .beforeCommit { throw CocoaError(.fileWriteOutOfSpace) } }
        let failed = capture(.plainText("rolled back"))
        await #expect(throws: CocoaError.self) { try await store.save(failed) }
        #expect(try await store.searchPrefix("rolled").hits.isEmpty)
        try await store.applyRetention(RetentionPolicy(countLimit: 1))
        #expect(try await store.searchPrefix("gcb").hits.map(\.id) == [other.id])
        try await store.setPinned(true, for: other.id)
        try await store.save(capture(.plainText("gone")))
        try await store.clear(.history)
        #expect(try await store.searchPrefix("").hits.map(\.id) == [other.id])
        try await store.delete(other.id)
        #expect(try await store.searchPrefix("gcb").hits.isEmpty)
        try await store.save(capture(.plainText("new row")))
        try await store.clear(.all)
        #expect(try await store.searchPrefix("").hits.isEmpty)
    }

    @Test func strongMatchesAlwaysOutrankRecentFrequentPinsFromWeakerChannels() async throws {
        let store = try open()
        let exact = try await store.save(capture(.plainText("old answer")))
        clock.now.addTimeInterval(365 * 86400)
        let fuzzy = try await store.save(capture(.plainText("a-new")))
        let pinyin = try await store.save(capture(.plainText("安")))
        let initials = try await store.save(capture(.plainText("爱你")))
        let skipped = try await store.save(capture(.plainText("爱好你")))
        var weak = CapturedClip(payload: .plainText("unrelated"), source: .application(bundleID: "test", displayName: "An"), copiedAt: clock.now)
        weak.clip.copyCount = 1_000_000
        weak.clip.pasteCount = 1_000_000
        weak.clip.pinnedAt = clock.now
        let source = try await store.save(weak)
        try await store.warmSearch()
        let results = try await store.searchPrefix("an")
        #expect(results.hits.map(\.id) == [exact.id, fuzzy.id, pinyin.id, initials.id, skipped.id, source.id])
    }

    @Test func hotSearchAndsUnorderedWordsAcrossTextPinyinAndMetadata() async throws {
        let store = try open()
        let bank = try await store.save(capture(.plainText("招商银行 Code 西藏旅游")))
        let rich = try await store.save(capture(.richText(plainText: "招商银行", rtf: nil, html: nil)))
        try await store.setPinned(true, for: rich.id)
        let picture = try await store.save(image(width: 32, height: 48))
        let file = FileSnapshot(path: "/folder/brief", displayName: "项目说明.md", isDirectory: false, utTypeIdentifier: "public.text")
        let files = try await store.save(capture(.fileList([file])))
        try await store.warmSearch()
        let words = try await store.searchPrefix("  cOdE   zhāoShāng  编辑  ")
        #expect(words.hits.map(\.id) == [bank.id])
        #expect(try await store.searchPrefix("编辑 ZHAOSHANG code") == words)
        #expect(try await store.searchPrefix("Lǚyóu ZSYH").hits.map(\.id) == [bank.id])
        #expect(try await store.searchPrefix("ZSYH", filter: .pinned).hits.map(\.id) == [rich.id])
        #expect(try await store.searchPrefix("银行", filter: .text).counts[.text] == 2)
        #expect(try await store.searchPrefix("编辑 48 PNG 32", filter: .images).hits.map(\.id) == [picture.id])
        #expect(try await store.searchPrefix("编辑 md xmsm", filter: .files).hits.map(\.id) == [files.id])
        #expect(try await store.searchPrefix("folder").hits.isEmpty)
        #expect(try await store.searchPrefix("编辑 absent").hits.isEmpty)
    }

    @Test func emptySearchUsesFixedPinOrderAndIndependentFilterCounts() async throws {
        let store = try open()
        let plain = try await store.save(capture(.plainText("pinned first")))
        try await store.setPinned(true, for: plain.id)
        clock.now.addTimeInterval(1)
        let rich = try await store.save(capture(.richText(plainText: "pinned second", rtf: nil, html: nil)))
        try await store.setPinned(true, for: rich.id)
        let picture = try await store.save(image(width: 10, height: 10))
        let file = FileSnapshot(path: "/a", displayName: "a", isDirectory: false, utTypeIdentifier: "public.text")
        let files = try await store.save(capture(.fileList([file]), source: .unknown))
        clock.now.addTimeInterval(2)
        try await store.recordPaste(plain.id)
        try await store.recordPaste(picture.id)
        try await store.warmSearch()
        let all = try await store.searchPrefix(" \t ")
        #expect(all.hits.map(\.id) == [rich.id, plain.id, picture.id, files.id])
        #expect(all.counts == [.all: 4, .text: 2, .images: 1, .files: 1, .pinned: 2])
        let selected = try await store.searchPrefix("app:编辑")
        #expect(selected.hits.map(\.id) == [rich.id, plain.id, picture.id])
        #expect(selected.hits.allSatisfy { $0.channel == nil })
        #expect(selected.counts == [.all: 3, .text: 2, .images: 1, .files: 0, .pinned: 2])
        let restricted = try await store.searchPrefix("app:编辑", filter: .pinned, limit: 1)
        #expect(restricted.hits.map(\.id) == [rich.id])
        #expect(restricted.counts == selected.counts)
        #expect(try await store.searchPrefix("", filter: .text).hits.map(\.id) == [rich.id, plain.id])
        #expect(try await store.searchPrefix("", filter: .images).hits.map(\.id) == [picture.id])
        #expect(try await store.searchPrefix("", filter: .files).hits.map(\.id) == [files.id])
        let pinned = try await store.searchPrefix("", filter: .pinned, limit: 1)
        #expect(pinned.hits.map(\.id) == [rich.id])
        #expect(pinned.counts == all.counts)
        let ordered = try await store.clips(for: all.hits)
        #expect(try await ordered == (store.recent()))
    }

    @Test func isolatedPolyphonesHaveLinearFallbacksWithinTheFirst256Characters() {
        for (word, options) in [
            ("单", "ds"), ("曾", "cz"), ("解", "jx"), ("长", "cz"), ("重", "zc"), ("行", "xh"),
            ("调", "td"), ("乐", "ly"), ("校", "xj"), ("藏", "cz"), ("参", "cs"), ("查", "cz"), ("朝", "cz"),
        ] {
            let initials = capture(.plainText(word)).clip.pinyinInitials
            #expect(Set(initials) == Set(options), "\(word)")
        }
        let repeated = capture(.plainText(String(repeating: "单 ", count: 128) + "银行")).clip
        #expect(repeated.pinyinInitials.count == 256)
        #expect(repeated.pinyinFull == String(repeating: "dan", count: 128))
    }

    @Test func storedPinyinUsesContextAndExactlyOneInitialPerSyllable() async throws {
        let store = try open()
        let cases = [
            ("招商银行", "zhaoshangyinhang", "zsyh"), ("行业报告", "hangyebaogao", "hybg"),
            ("重复执行", "chongfuzhixing", "cfzx"), ("长安汽车", "changanqiche", "caqc"),
            ("音乐播放", "yinyuebofang", "yybf"), ("调试代码", "tiaoshidaima", "tsdm"),
            ("校对文本", "jiaoduiwenben", "jdwb"), ("会计报表", "kuaijibaobiao", "kjbb"),
            ("便宜好用", "pianyihaoyong", "pyhy"), ("人物自传", "renwuzizhuan", "rwzz"),
            ("隐藏文件", "yincangwenjian", "ycwj"), ("西藏旅游", "xizanglvyou", "xzly"),
            ("人参茶饮", "renshenchayin", "rscy"), ("西安方案", "xianfangan", "xafa"),
            ("先后顺序", "xianhoushunxu", "xhsx"), ("重庆火锅", "chongqinghuoguo", "cqhg"),
            ("重量单位", "zhongliangdanwei", "zldw"), ("重新开始", "chongxinkaishi", "cxks"),
            ("行动计划", "xingdongjihua", "xdjh"), ("行长致辞", "hangzhangzhici", "hzzc"),
            ("长期投资", "changqitouzi", "cqtz"), ("长大成人", "zhangdachengren", "zdcr"),
            ("成长记录", "chengzhangjilu", "czjl"), ("长城汽车", "changchengqiche", "ccqc"),
            ("学校教育", "xuexiaojiaoyu", "xxjy"), ("调查报告", "diaochabaogao", "dcbg"),
            ("音调高低", "yindiaogaodi", "ydgd"), ("快乐生活", "kuaileshenghuo", "klsh"),
            ("自传文学", "zizhuanwenxue", "zzwx"), ("传奇故事", "chuanqigushi", "cqgs"),
            ("方便快捷", "fangbiankuaijie", "fbkj"), ("价格便宜", "jiagepianyi", "jgpy"),
            ("参与活动", "canyuhuodong", "cyhd"), ("重要文件", "zhongyaowenjian", "zywj"),
            ("睡觉时间", "shuijiaoshijian", "sjsj"), ("银行卡", "yinhangka", "yhk"),
            ("效率优先", "xiaolvyouxian", "xlyx"), ("微信登录", "weixindenglu", "wxdl"),
        ]
        for (text, full, initials) in cases {
            let saved = try await store.save(capture(.plainText(text)))
            let loaded = try #require(try await store.load(saved.id))
            #expect(loaded.clip.pinyinFull == full, "\(text)")
            #expect(loaded.clip.pinyinInitials == initials, "\(text)")
        }
    }

    @Test func whitespacePreviewIsVisibleAndOriginalRichBytesSurvive() async throws {
        let store = try open()
        let text = "\u{FFFC} \u{200C}\t\r\n\u{200B}"
        let rich = capture(.richText(plainText: text, rtf: Data([0, 1]), html: nil))
        let saved = try await store.save(rich)
        #expect(saved.previewTitle == "␠␉␍␊")
        let loaded = try #require(try await store.load(saved.id))
        #expect(loaded.payload.components == rich.payload.components)
    }
}
