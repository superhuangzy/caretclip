import CaretClipCore
import Foundation
import GRDB
import ImageIO
import Testing

/// Keep independent WAL fixtures from consuming the concurrency test's two-second budget.
@Suite(.serialized)
final class ClipStoreTests {
    let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    var data: URL { root.appending(component: "data") }
    var thumbs: URL { root.appending(component: "thumbs") }
    let clock = FakeClock()

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func open() throws -> ClipStore {
        try ClipStore(dataDirectory: data, thumbnailDirectory: thumbs, clock: clock)
    }

    @Test func excludesDataAndThumbnailDirectoriesFromBackup() async throws {
        let store = try open()
        for directory in [data, thumbs] {
            #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
        try await store.close()
    }

    @Test func initializesAndReopensWALWithTheSameSchema() async throws {
        for _ in 0 ..< 2 {
            let store = try open()
            @Sendable func checkConnection(_ db: Database) throws {
                #expect(try String.fetchOne(db, sql: "PRAGMA journal_mode") == "wal")
                for (key, expected) in ["page_size": 4096, "auto_vacuum": 2, "foreign_keys": 1, "synchronous": 1,
                                        "busy_timeout": 5000, "temp_store": 2, "secure_delete": 1]
                {
                    #expect(try Int.fetchOne(db, sql: "PRAGMA \(key)") == expected)
                }
                for table in ["clips", "clip_payloads", "clip_file_snapshots", "clips_fts"] {
                    #expect(try db.tableExists(table))
                }
            }
            try await store.database.read(checkConnection)
            try await store.database.writeWithoutTransaction(checkConnection)
            try await store.close()
        }
    }

    func capture(_ payload: ClipPayload, source: ClipSource = .application(bundleID: "org.example", displayName: "编辑")) -> CapturedClip {
        CapturedClip(payload: payload, source: source, copiedAt: clock.now)
    }

    @Test func loadRestoresMetadataOrderedFileSnapshotsAndExactInlineBytes() async throws {
        let store = try open()
        var rich = capture(.richText(plainText: "🙂 Hello\u{0000}", rtf: Data([0, 1]), html: Data([0xFF])))
        rich.clip.pinyinFull = "nihao"
        rich.clip.pinyinInitials = "nh"
        let files = capture(.fileList([
            FileSnapshot(path: "/tmp/z", displayName: "文档", isDirectory: true, utTypeIdentifier: "public.folder"),
            FileSnapshot(path: "/tmp/a.txt", displayName: "a.txt", isDirectory: false, utTypeIdentifier: "public.text"),
        ]))
        let plain = capture(.plainText(String(repeating: "汉", count: 200)))
        for item in [rich, files, plain] {
            try await store.save(item)
        }
        try await store.close()
        let reopened = try open()
        for item in [rich, files, plain] {
            let loaded = try await reopened.load(item.clip.id)
            #expect(loaded == item)
        }
        let prefix = try await reopened.database.read { db in
            try String.fetchOne(db, sql: "SELECT plain_text_prefix FROM clips WHERE kind = 'plainText'")
        }
        #expect(prefix == String(repeating: "汉", count: 170))
    }

    func image(width: Int = 960, height: Int = 480) throws -> CapturedClip {
        let bytes = try encodedImage("public.png", width: width, height: height)
        let metadata = ImageMetadata(uti: "public.png", width: width, height: height, byteSize: Int64(bytes.count))
        return capture(.image(data: bytes, metadata: metadata))
    }

    @Test func componentsUseIndependentThresholdsAndShareIdenticalBlobs() async throws {
        let store = try open()
        let small = String(repeating: "s", count: 65536)
        let large = String(repeating: "l", count: 65537)
        let rich = capture(.richText(plainText: large, rtf: Data(small.utf8), html: Data(large.utf8)))
        let other = capture(.richText(plainText: small, rtf: Data(large.utf8), html: Data(small.utf8)))
        let original = try image(width: 8, height: 8)
        for item in [capture(.plainText(large)), rich, other, original] {
            try await store.save(item)
            let loaded = try await store.load(item.clip.id)
            #expect(loaded == item)
        }
        let paths = try await store.database.read { db throws -> [String] in
            let inline = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM clip_payloads WHERE length(inline_data) = 65536")
            #expect(inline == 3)
            return try String.fetchAll(db, sql: "SELECT blob_rel_path FROM clip_payloads WHERE inline_data IS NULL")
        }
        #expect(paths.count == 5)
        let shared = paths.filter { $0.hasSuffix(".txt") }
        #expect(shared.count == 2)
        #expect(Set(shared).count == 1)
        let png = try #require(paths.first { $0.hasSuffix(".png") })
        let digest = data.appending(path: png).deletingPathExtension().lastPathComponent
        #expect(digest.count == 64)
        #expect(png == "blobs/\(digest.prefix(2))/\(digest).png")
        #expect(try Data(contentsOf: data.appending(path: png)) == original.payload.components.first?.data)
    }

    @Test func trigramIndexesLongAndExternalTextAndFilePathsWithoutReplicatingBodies() async throws {
        let store = try open()
        let file = FileSnapshot(path: "/secret/项目资料/a", displayName: "a", isDirectory: false, utTypeIdentifier: "public.text")
        for size in [512, 513, 65537] {
            let text = String(repeating: "a", count: size - 4) + "tail"
            try await store.save(capture(.plainText(text)))
        }
        try await store.save(capture(.fileList([file])))
        try await store.database.read { db throws in
            let lengths = try Int.fetchAll(db, sql: "SELECT length(body) FROM clips_fts WHERE clips_fts MATCH 'tail' ORDER BY 1")
            #expect(lengths == [513, 65537])
            let path = try String.fetchOne(db, sql: "SELECT body FROM clips_fts WHERE clips_fts MATCH '项目资'")
            #expect(path == file.path)
            let schema = try String.fetchOne(db, sql: "SELECT sql FROM sqlite_schema WHERE name = 'clips_fts'")
            #expect(schema?.contains("content='clip_search'") == true)
        }
    }

    @Test func duplicateCopiesAndReuseKeepIdentityAndPinPosition() async throws {
        let store = try open()
        let first = try await store.save(capture(.plainText("one")))
        try await store.setPinned(true, for: first.id)
        clock.now.addTimeInterval(1)
        let second = try await store.save(capture(.plainText("two")))
        try await store.setPinned(true, for: second.id)
        clock.now.addTimeInterval(1)
        let merged = try await store.save(capture(.plainText("one")))
        #expect(merged.id == first.id)
        #expect(merged.firstCopiedAt == first.firstCopiedAt)
        #expect(merged.copyCount == 2)
        #expect(merged.pinnedAt == first.firstCopiedAt)
        #expect(merged.lastActivityAt == clock.now)
        let pinned = try await store.recent()
        #expect(pinned.map(\.id) == [second.id, first.id])
        clock.now.addTimeInterval(1)
        try await store.recordPaste(first.id, moveToTop: false)
        let reused = try #require(try await store.load(first.id)?.clip)
        #expect(reused.pasteCount == 1)
        #expect(reused.lastActivityAt == merged.lastActivityAt)
        #expect(reused.pinnedAt == merged.pinnedAt)
        try await store.recordPaste(first.id)
        let promoted = try #require(try await store.load(first.id)?.clip)
        #expect(promoted.pasteCount == 2)
        #expect(promoted.lastActivityAt == clock.now)
        #expect(promoted.pinnedAt == merged.pinnedAt)
        try await store.setPinned(false, for: first.id)
        try await store.setPinned(false, for: second.id)
        clock.now.addTimeInterval(1)
        try await store.recordPaste(second.id, moveToTop: false)
        let unchanged = try await store.recent(limit: 1)
        #expect(unchanged.first?.id == first.id)
        try await store.recordPaste(second.id)
        let reordered = try await store.recent()
        #expect(reordered.map(\.id) == [second.id, first.id])
        #expect(reordered.first?.lastActivityAt == clock.now)
        #expect(reordered.first?.pasteCount == 2)
    }

    @Test func sourceGroupsFollowFirstAttributionActivityAndRetainedNamesThroughRebuild() async throws {
        let store = try open()
        let finder = ClipSource.application(bundleID: "com.apple.finder", displayName: "Finder")
        let localized = ClipSource.application(bundleID: "com.apple.finder", displayName: "访达")
        let notes = ClipSource.application(bundleID: "com.apple.notes", displayName: "Notes")
        let first = try await store.save(capture(.plainText("one"), source: finder))
        let second = try await store.save(capture(.plainText("two"), source: localized))
        let other = try await store.save(capture(.plainText("three"), source: notes))
        try await store.save(capture(.plainText("four"), source: .unknown))
        let cold = try await store.sourceGroups()
        #expect(cold.map(\.source) == [notes, localized, .unknown])
        #expect(cold.map(\.count) == [1, 2, 1])

        clock.now.addTimeInterval(1)
        let duplicate = try await store.save(capture(.plainText("one"), source: notes))
        let unknown = try await store.save(capture(.plainText("four"), source: finder))
        #expect(duplicate.source == finder)
        #expect(unknown.source == .unknown)
        let merged = try await store.sourceGroups()
        #expect(merged.map(\.source) == [finder, notes, .unknown])
        #expect(merged.map(\.count) == [2, 1, 1])
        clock.now.addTimeInterval(1)
        try await store.recordPaste(other.id)
        #expect(try await store.sourceGroups().first?.source == notes)

        let newest = try await store.save(capture(.plainText("newest"), source: localized))
        #expect(try await store.sourceGroups().first?.source == localized)
        try await store.delete(newest.id)
        #expect(try await store.sourceGroups().map(\.source) == [notes, finder, .unknown])
        try await store.delete(second.id)
        #expect(try await store.searchPrefix("app:fd").hits.isEmpty)
        #expect(try await store.searchPrefix("app:finder").hits.map(\.id) == [first.id])
        try await store.setPinned(true, for: first.id)
        try await store.applyRetention(RetentionPolicy(countLimit: 1))
        #expect(try await store.sourceGroups().map(\.source) == [notes, finder])
        try await store.clear(.history)
        #expect(try await store.sourceGroups().map(\.count) == [1])
        try await store.clear(.all)
        #expect(try await store.sourceGroups().isEmpty)
        try await store.save(capture(.plainText("new"), source: localized))
        #expect(try await store.searchPrefix("app:fd").counts[.all] == 1)
        let rebuilt = try await store.sourceGroups()
        #expect(rebuilt.map(\.source) == [localized])
        try await store.close()
        let reopened = try open()
        #expect(try await reopened.sourceGroups() == rebuilt)
    }

    @Test func largeArchivesKeepDistinctSourcesBeyondTheCompactIndexRange() async throws {
        let store = try open()
        try await store.applyRetention(RetentionPolicy(countLimit: nil, byteLimit: nil))
        try await store.database.write { db in
            try db.execute(sql: """
            WITH RECURSIVE archive(n) AS (VALUES(1) UNION ALL SELECT n + 1 FROM archive WHERE n < 65535)
            INSERT INTO clips (id, kind, content_fingerprint, preview_title, plain_text_prefix, pinyin_full,
                               pinyin_initials, source_bundle_id, source_display_name, first_copied_at,
                               last_activity_at, copy_count, paste_count, total_payload_bytes)
            SELECT randomblob(16), 'plainText', n, n, n, '', '', 'org.app.' || n, 'App', 0, 0, 1, 0, 0 FROM archive
            """)
        }
        let source = ClipSource.application(bundleID: "org.last", displayName: "Last")
        let last = try await store.save(capture(.plainText("last"), source: source))
        let unknown = try await store.save(capture(.plainText("unknown"), source: .unknown))
        try await store.warmSearch()
        #expect(try await store.searchPrefix("app:last").hits.map(\.id) == [last.id])
        #expect(try await store.searchPrefix("", source: .unknown).hits.map(\.id) == [unknown.id])
        try await store.delete(last.id)
        let restored = try await store.save(capture(.plainText("again"), source: source))
        #expect(try await store.searchPrefix("", source: source).hits.map(\.id) == [restored.id])
    }

    @Test func thumbnailIsDownsampledOnCaptureAndRegeneratedAfterClearing() async throws {
        let store = try open()
        let original = try image()
        try await store.save(original)
        let files = try FileManager.default.contentsOfDirectory(at: thumbs, includingPropertiesForKeys: nil)
        let url = try #require(files.first)
        #expect(url.lastPathComponent.hasSuffix("_320.png"))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 320)
        #expect(decoded.height == 160)
        let png = try Data(contentsOf: url)
        let cached = try await store.thumbnail(for: original.clip.id)
        #expect(cached == png)
        try await store.clearThumbnails()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let regenerated = try await store.thumbnail(for: original.clip.id)
        #expect(regenerated == png)
        #expect(try Data(contentsOf: url) == png)
    }

    @Test func manualDeletionImmediatelyErasesOnlyUnreferencedCASAndSearchEntries() async throws {
        let store = try open()
        let text = String(repeating: "x", count: 70000) + "needle"
        let plain = try await store.save(capture(.plainText(text)))
        let rich = try await store.save(capture(.richText(plainText: text, rtf: Data([1]), html: nil)))
        let picture = try await store.save(image())
        let file = FileSnapshot(path: "/dir/needle", displayName: "needle", isDirectory: false, utTypeIdentifier: "public.text")
        try await store.save(capture(.fileList([file])))
        let paths = try await store.database.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT blob_rel_path FROM clip_payloads WHERE blob_rel_path IS NOT NULL")
        }
        let imagePath = try #require(paths.first { $0.hasSuffix(".png") })
        let textPath = try #require(paths.first { $0.hasSuffix(".txt") })
        try await store.delete(picture.id)
        #expect(!FileManager.default.fileExists(atPath: data.appending(path: imagePath).path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: thumbs.path).isEmpty)
        try await store.delete(plain.id)
        #expect(FileManager.default.fileExists(atPath: data.appending(path: textPath).path))
        let remaining = try await store.load(rich.id)
        #expect(remaining?.payload.plainText == text)
        try await store.clear(.all)
        #expect(!FileManager.default.fileExists(atPath: data.appending(path: textPath).path))
        let wal = data.appending(component: "db.sqlite-wal")
        #expect(try wal.resourceValues(forKeys: [.fileSizeKey]).fileSize == 0)
        try await store.database.read { db throws in
            for table in ["clip_payloads", "clip_file_snapshots", "clips_fts WHERE clips_fts MATCH 'needle'"] {
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)") == 0)
            }
        }
    }

    @Test(arguments: ["delete", "automatic", "all"], [true, false])
    func damagedExternalTextDoesNotPreventErasure(operation: String, missing: Bool) async throws {
        let store = try open()
        if operation == "automatic" { try await store.applyRetention(RetentionPolicy(countLimit: 1)) }
        let kept = try await store.save(capture(.plainText(String(repeating: "k", count: 600) + "surviving")))
        try await store.setPinned(true, for: kept.id)
        let lost = try await store.save(capture(.plainText(String(repeating: "x", count: 70000) + "forgotten")))
        let files = try #require(FileManager.default.enumerator(at: data, includingPropertiesForKeys: nil)?.allObjects as? [URL])
        let file = try #require(files.first { $0.pathExtension == "txt" })
        if missing { try FileManager.default.removeItem(at: file) }
        else { try Data(repeating: 97, count: 70009).write(to: file) }
        try await store.warmSearch()
        switch operation {
        case "automatic":
            try await store.save(capture(.plainText("latest")))
        case "all": try await store.clear(.all)
        default: try await store.delete(lost.id)
        }
        #expect(try await store.load(lost.id) == nil)
        var ids: [UUID] = []
        for try await page in store.search("surviving") { ids = page.hits.map(\.id) }
        #expect(ids == (operation == "all" ? [] : [kept.id]))
        try await store.save(capture(.plainText("new row")))
        try await store.database.write { db in
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts, rank) VALUES ('integrity-check', 1)")
        }
    }

    @Test(arguments: [8, 70012])
    func corruptedExternalTextIsRejectedAndRepairedOnRecapture(length: Int) async throws {
        let store = try open()
        let payload = ClipPayload.plainText(String(repeating: "a", count: 70000) + " tail-marker")
        let original = try await store.save(capture(payload))
        let files = try #require(FileManager.default.enumerator(at: data, includingPropertiesForKeys: nil)?.allObjects as? [URL])
        let file = try #require(files.first { $0.pathExtension == "txt" })
        try Data(repeating: 98, count: length).write(to: file)
        await #expect(throws: CocoaError(.fileReadCorruptFile)) { try await store.load(original.id) }
        let repaired = try await store.save(capture(payload))
        #expect(repaired.id == original.id && repaired.copyCount == 2)
        let restored = try await store.load(original.id)
        #expect(restored?.payload.plainText.utf8.count == payload.plainText.utf8.count)
        #expect(restored?.payload.plainText.hasSuffix("tail-marker") == true)
    }

    @Test func missingSharedOriginalCanBeErasedAndRestoredByRecapture() async throws {
        let store = try open()
        let text = String(repeating: "x", count: 70000) + "restored"
        let plain = try await store.save(capture(.plainText(text)))
        let rich = capture(.richText(plainText: text, rtf: nil, html: nil))
        try await store.save(rich)
        let files = try #require(FileManager.default.enumerator(at: data, includingPropertiesForKeys: nil)?.allObjects as? [URL])
        try FileManager.default.removeItem(at: #require(files.first { $0.pathExtension == "txt" }))
        try await store.delete(plain.id)
        try await store.save(rich)
        var ids: [UUID] = []
        for try await page in store.search("restored") { ids = page.hits.map(\.id) }
        #expect(ids == [rich.clip.id])
        #expect(try await store.load(rich.clip.id)?.payload == rich.payload)
    }

    @Test func clearingReportsThumbnailFailureAfterErasingAllOriginalsAndTruncatingWAL() async throws {
        let store = try open()
        let manager = FileManager.default
        let original = try image(width: 40)
        try await store.save(original)
        let thumb = try #require(manager.contentsOfDirectory(at: thumbs, includingPropertiesForKeys: nil).first)
        try manager.removeItem(at: thumb)
        try manager.createDirectory(at: thumb, withIntermediateDirectories: false)
        try await store.save(image(width: 60))

        await #expect(throws: POSIXError.self) { try await store.clear(.all) }
        #expect(try await store.recent().isEmpty)
        let files = try #require(manager.enumerator(at: data, includingPropertiesForKeys: nil)?.allObjects as? [URL])
        #expect(files.allSatisfy { $0.pathExtension != "png" })
        let wal = data.appending(component: "db.sqlite-wal")
        #expect(try wal.resourceValues(forKeys: [.fileSizeKey]).fileSize == 0)

        try manager.removeItem(at: thumb)
        try await store.save(original)
        try await store.collectGarbage()
        #expect(try await store.load(original.clip.id) == original)
    }

    @Test func timeWindowsUseLastActivityAndOrdinaryClearsAlwaysKeepPinnedClips() async throws {
        let store = try open()
        let noon = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_720_000_000)).addingTimeInterval(43200)
        clock.now = noon.addingTimeInterval(-86400)
        let yesterday = try await store.save(capture(.plainText("yesterday")))
        let reused = try await store.save(capture(.plainText("reused")))
        clock.now = noon.addingTimeInterval(-7200)
        let morning = try await store.save(capture(.plainText("morning")))
        clock.now = noon.addingTimeInterval(-3600)
        let hour = try await store.save(capture(.plainText("hour")))
        clock.now = noon.addingTimeInterval(-900)
        try await store.save(capture(.plainText("quarter")))
        clock.now = noon
        try await store.recordPaste(reused.id)
        let pinned = try await store.save(capture(.plainText("pinned")))
        try await store.setPinned(true, for: pinned.id)
        try await store.clear(.last15Minutes)
        #expect(try await store.recent().map(\.id) == [pinned.id, hour.id, morning.id, yesterday.id])
        try await store.clear(.lastHour)
        #expect(try await store.recent().map(\.id) == [pinned.id, morning.id, yesterday.id])
        try await store.clear(.today)
        #expect(try await store.recent().map(\.id) == [pinned.id, yesterday.id])
        try await store.clear(.history)
        #expect(try await store.recent().map(\.id) == [pinned.id])
        try await store.clear(.all)
        #expect(try await store.recent().isEmpty)
    }

    private func sqliteBytes() throws -> Int64 {
        try ["db.sqlite", "db.sqlite-wal"].reduce(0) { total, name in
            let size = try #require(data.appending(component: name).resourceValues(forKeys: [.fileSizeKey]).fileSize)
            return total + Int64(size)
        }
    }

    @Test func usageIncludesWALAndCountsOnlyExclusiveCASReferencesOnce() async throws {
        let store = try open()
        let text = String(repeating: "a", count: 65537)
        let one = try await store.save(capture(.plainText(text)))
        let two = try await store.save(capture(.richText(plainText: text, rtf: nil, html: nil)))
        let picture = try await store.save(image())
        let usage = try await store.storageUsage()
        #expect(try usage.historyBytes == sqliteBytes() + 65537 + picture.totalPayloadBytes)
        #expect(usage.pinnedBytes == 0)
        #expect(usage.thumbnailBytes > 0)
        try await store.setPinned(true, for: one.id)
        try await store.setPinned(true, for: picture.id)
        let shared = try await store.storageUsage()
        #expect(try shared.historyBytes + shared.pinnedBytes == sqliteBytes() + picture.totalPayloadBytes)
        #expect(shared.pinnedBytes > picture.totalPayloadBytes)
        #expect(shared.historyBytes > 0)
        try await store.setPinned(true, for: two.id)
        try await store.clearThumbnails()
        let pinned = try await store.storageUsage()
        #expect(pinned.historyBytes == 0)
        #expect(try pinned.pinnedBytes == sqliteBytes() + picture.totalPayloadBytes + 65537)
        #expect(pinned.thumbnailBytes == 0)
    }

    @Test func countAndAgeShareTheirPreviewAndProtectPinnedAndLatestClips() async throws {
        let store = try open()
        let pinned = try await store.save(capture(.plainText("pinned")))
        try await store.setPinned(true, for: pinned.id)
        try await store.save(capture(.plainText("old")))
        clock.now.addTimeInterval(8 * 86400)
        let recent = try await store.save(capture(.plainText("recent")))
        let latest = try await store.save(capture(.plainText("latest")))
        let age = RetentionPolicy(countLimit: nil, retentionDays: 7)
        #expect(try await store.estimateEvictions(for: age) == 1)
        #expect(try await store.recent().count == 4)
        #expect(try await store.applyRetention(age) == 1)
        #expect(try await store.recent().map(\.id) == [pinned.id, latest.id, recent.id])
        let both = RetentionPolicy(countLimit: 1, retentionDays: 7)
        #expect(try await store.estimateEvictions(for: both) == 1)
        #expect(try await store.applyRetention(both) == 1)
        clock.now.addTimeInterval(30 * 86400)
        #expect(try await store.applyRetention(both) == 0)
        #expect(try await store.recent().map(\.id) == [pinned.id, latest.id])
        let next = try await store.save(capture(.plainText("next")))
        #expect(try await store.recent().map(\.id) == [pinned.id, next.id])
    }

    @Test func pinnedFTSAndFileSnapshotsDoNotConsumeTheOrdinaryBudget() async throws {
        let store = try open()
        let first = try await store.save(capture(.plainText("ordinary one")))
        let second = try await store.save(capture(.plainText("ordinary two")))
        try await store.close()
        let reopened = try open()
        let budget = try await reopened.storageUsage().historyBytes
        let policy = RetentionPolicy(countLimit: nil, byteLimit: budget)
        let text = (0 ..< 25000).map { String($0, radix: 36) }.joined(separator: " ")
        var pinned = capture(.plainText(text))
        pinned.clip.pinnedAt = clock.now
        try await reopened.save(pinned)
        var files = capture(.fileList((0 ..< 1000).map {
            FileSnapshot(path: "/collection/folder/\($0).txt", displayName: "\($0).txt", isDirectory: false, utTypeIdentifier: "public.text")
        }))
        files.clip.pinnedAt = clock.now
        try await reopened.save(files)
        #expect(try await reopened.previewRetention(policy).count == 0)
        try await reopened.close()
        let final = try open()
        let usage = try await final.storageUsage()
        #expect(usage.historyBytes <= budget)
        #expect(usage.pinnedBytes > pinned.clip.totalPayloadBytes + files.clip.totalPayloadBytes)
        let preview = try await final.previewRetention(policy)
        #expect(preview.count == 0)
        #expect(try await final.applyRetention(confirming: preview))
        #expect(try await final.recent().filter { $0.pinnedAt == nil }.map(\.id) == [second.id, first.id])
        try await final.setPinned(false, for: pinned.clip.id)
        #expect(try await final.load(first.id) == nil)
    }

    private func highEntropyText() -> String {
        var seed: UInt64 = 97
        let bytes = (0 ..< 256 * 1024).map { _ -> UInt8 in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            return UInt8(seed >> 58) + 32
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    @Test(arguments: [true, false])
    func exclusiveIndexPagesStayWithTheClipsThatOwnThem(indexIsPinned: Bool) async throws {
        let store = try open()
        for text in ["y", "z"] {
            let html = Data(repeating: 120, count: 65536)
            let item = try await store.save(capture(.richText(plainText: String(repeating: text, count: 512), rtf: nil, html: html)))
            if !indexIsPinned { try await store.setPinned(true, for: item.id) }
        }
        try await store.close()
        let opened = try open()
        let baseline = try await opened.storageUsage()
        let budget = baseline.historyBytes + baseline.pinnedBytes + 65536
        let indexed = try await opened.save(capture(.plainText(highEntropyText())))
        if indexIsPinned { try await opened.setPinned(true, for: indexed.id) }
        let live = try await opened.storageUsage()
        #expect((indexIsPinned ? live.historyBytes : live.pinnedBytes) <= budget)
        try await opened.close()
        let current = try open()
        let usage = try await current.storageUsage()
        #expect((indexIsPinned ? usage.historyBytes : usage.pinnedBytes) <= budget)
        #expect(try usage.historyBytes + usage.pinnedBytes == sqliteBytes() + indexed.totalPayloadBytes)
        if indexIsPinned {
            let preview = try await current.previewRetention(RetentionPolicy(byteLimit: budget))
            #expect(preview.count == 0)
            #expect(try await current.applyRetention(confirming: preview))
            try await current.collectGarbage()
            #expect(try await current.recent().count == 3)
        }
    }

    @Test func pinnedHighEntropyTextDoesNotChargeItsLargerIndexToCompressibleHistory() async throws {
        let store = try open()
        for text in ["y", "z"] {
            try await store.save(capture(.plainText(String(repeating: text, count: 128 * 1024))))
        }
        try await store.close()
        let opened = try open()
        let budget = try await opened.storageUsage().historyBytes + 65536
        let pin = try await opened.save(capture(.plainText(highEntropyText())))
        try await opened.setPinned(true, for: pin.id)
        try await opened.close()
        let current = try open()
        let policy = RetentionPolicy(byteLimit: budget)
        #expect(try await current.storageUsage().historyBytes <= budget)
        let preview = try await current.previewRetention(policy)
        #expect(preview.count == 0)
        #expect(try await current.applyRetention(confirming: preview))
        try await current.collectGarbage()
        #expect(try await current.recent().count == 3)
    }

    @Test(arguments: [12000, 4 * 1024 * 1024])
    func pruningTheLastIndexedBodyReclaimsItsSegmentsBeforeRemeasuringQuota(length: Int) async throws {
        let store = try open()
        try await store.save(capture(.plainText(String(repeating: "x", count: length))))
        for text in ["y", "z"] { try await store.save(capture(.plainText(text))) }
        try await store.close()
        let opened = try open()
        let budget = try await opened.storageUsage().historyBytes + 8192
        let policy = length == 12000 ? RetentionPolicy(countLimit: 2, byteLimit: budget) : RetentionPolicy(byteLimit: 1_048_576)
        let preview = try await opened.previewRetention(policy)
        #expect(preview.count == 1)
        #expect(try await opened.applyRetention(confirming: preview))
        #expect(try await opened.previewRetention(policy).count == 0)
        try await opened.collectGarbage()
        try await opened.collectGarbage()
        #expect(try await opened.recent().map(\.previewTitle) == ["z", "y"])
        try await opened.database.write { db in
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts, rank) VALUES ('integrity-check', 1)")
        }
    }

    @Test func countEvictionCanCommitDuringAnOpenStorageSnapshot() async throws {
        let store = try open()
        try await store.applyRetention(RetentionPolicy(countLimit: 1))
        let previous = try await store.save(capture(.plainText(String(repeating: "old", count: 200))))
        let (snapshots, started) = AsyncStream<Void>.makeStream()
        let saved = DispatchSemaphore(value: 0)
        let reader = Task {
            defer { started.finish() }
            try await store.database.read { db in
                let id = try UUID.fetchOne(db, sql: "SELECT id FROM clips")
                started.yield(())
                #expect(saved.wait(timeout: .now() + 3) == .success)
                #expect(id == previous.id)
                #expect(try UUID.fetchOne(db, sql: "SELECT id FROM clips") == id)
            }
        }
        for await _ in snapshots {
            defer { saved.signal() }
            try await store.save(capture(.plainText("latest")))
            break
        }
        try await reader.value
        #expect(try await store.recent().map(\.previewTitle) == ["latest"])
    }

    @Test func automaticEvictionsKeepMergedPostingsConsistentThroughReopenAndManualDeletion() async throws {
        let store = try open()
        try await store.applyRetention(RetentionPolicy(countLimit: 48))
        let body = String(repeating: "func loadHistory() { repository.readHistory() }\n", count: 85)
        for index in 0 ..< 96 {
            try await store.save(capture(.plainText(body + "marker-\(index)")))
        }
        try await store.close()
        let reopened = try open()
        try await reopened.warmSearch()
        for query in ["marker-28", "marker-78"] {
            var matches: [ClipMatch] = []
            for try await page in reopened.search(query) { matches = page.hits }
            #expect(matches.count == (query == "marker-78" ? 1 : 0))
        }
        let newest = try #require(try await reopened.recent(limit: 1).first)
        try await reopened.delete(newest.id)
        try await reopened.collectGarbage()
        try await reopened.database.write { db in
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts, rank) VALUES ('integrity-check', 1)")
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM clips_fts WHERE clips_fts MATCH 'marker'") == 47)
            #expect(try Int.fetchOne(db, sql: "SELECT v FROM clips_fts_config WHERE k = 'secure-delete'") == 1)
        }
    }

    @Test func pruningOneMergedFTSBodyKeepsTheRemainingIndexValid() async throws {
        let store = try open()
        try await store.save(capture(.plainText(String(repeating: "x", count: 256 * 1024))))
        let kept = try await store.save(capture(.plainText(String(repeating: "y", count: 64000))))
        let other = try await store.save(capture(.plainText("short")))
        try await store.delete(other.id)
        try await store.applyRetention(RetentionPolicy(countLimit: 1))
        try await store.database.write { db in
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts, rank) VALUES ('integrity-check', 1)")
        }
        #expect(try await store.recent() == [kept])
    }

    private func saveExternalHTML(_ lengths: [Int], in store: ClipStore, firstProjection: String = "p0") async throws {
        for (index, size) in lengths.enumerated() {
            clock.now.addTimeInterval(1)
            let data = Data(repeating: UInt8(65 + index), count: size)
            let text = index == 0 ? firstProjection : "p\(index)"
            let payload = ClipPayload.richText(plainText: text, rtf: nil, html: data)
            try await store.save(CapturedClip(payload: payload, source: .unknown, copiedAt: clock.now))
        }
    }

    @Test func repeatedPinnedCopiesDoNotEvictHistoryThroughWALGrowth() async throws {
        let store = try open()
        try await saveExternalHTML(Array(repeating: 131_072, count: 23), in: store)
        let payload = ClipPayload.plainText(String(repeating: "p", count: 1024 * 1024))
        let pinned = try await store.save(CapturedClip(payload: payload, source: .unknown, copiedAt: clock.now))
        try await store.setPinned(true, for: pinned.id)
        try await store.close()
        let current = try open()
        let before = try await current.recent().map(\.id)
        let policy = try await RetentionPolicy(byteLimit: current.storageUsage().historyBytes + 65536)
        #expect(try await current.applyRetention(policy) == 0)
        for _ in 0 ..< 20 {
            clock.now.addTimeInterval(1)
            try await current.save(CapturedClip(payload: payload, source: .unknown, copiedAt: clock.now))
        }
        #expect(try await current.recent().map(\.id) == before)
        #expect(try await current.recent().first?.copyCount == 21)
        for _ in 0 ..< 20 { try await current.recordPaste(pinned.id) }
        let preview = try await current.previewRetention(policy)
        #expect(preview.count == 0)
        #expect(try await current.applyRetention(confirming: preview))
        try await current.collectGarbage()
        #expect(try await current.recent().map(\.id) == before)
        try await current.close()
    }

    @Test func sharedDatabasePagesAreNotReclaimedByDeletingOneSmallExternalClip() async throws {
        let store = try open()
        try await saveExternalHTML([65537] + Array(repeating: 131_072, count: 23), in: store, firstProjection: String(repeating: "a", count: 512))
        try await store.close()
        let current = try open()
        let before = try await current.recent()
        let baseline = try await current.storageUsage().historyBytes
        let policy = RetentionPolicy(byteLimit: baseline - 70000)
        let preview = try await current.previewRetention(policy)
        #expect(preview.count == 2)
        #expect(try await current.recent() == before)
        #expect(try await current.storageUsage().historyBytes == baseline)
        #expect(try await current.applyRetention(confirming: preview))
        #expect(try await current.storageUsage().historyBytes <= baseline - 70000)
        let kept = try await current.recent()
        #expect(kept == Array(before.dropLast(preview.count)))
        for _ in 0 ..< 2 {
            clock.now.addTimeInterval(601)
            try await current.collectGarbage()
            #expect(try await current.recent() == kept)
        }
        try await current.close()
    }

    @Test(arguments: [(100, 1), (28000, 2), (35000, 2)])
    func confirmedBudgetDoesNotPruneAgainDuringMaintenanceOrRelaunch(deficit: Int64, expected: Int) async throws {
        let store = try open()
        for index in 0 ..< 6 {
            try await store.save(capture(.plainText(String(repeating: "x", count: 12000) + String(index))))
        }
        try await store.close()
        let reopened = try open()
        let baseline = try await reopened.storageUsage().historyBytes
        let policy = RetentionPolicy(byteLimit: baseline - deficit)
        let preview = try await reopened.previewRetention(policy)
        #expect(preview.count == expected)
        #expect(try await reopened.storageUsage().historyBytes == baseline)
        #expect(try await reopened.applyRetention(confirming: preview))
        let kept = try await reopened.recent()
        #expect(kept.count == 6 - expected)
        #expect(try await reopened.storageUsage().historyBytes <= baseline - deficit)
        #expect(try await reopened.previewRetention(policy).count == 0)
        try await reopened.collectGarbage()
        try await reopened.collectGarbage()
        #expect(try await reopened.recent().map(\.id) == kept.map(\.id))
        try await reopened.close()
        let relaunched = try open()
        #expect(try await relaunched.applyRetention(policy) == 0)
        #expect(try await relaunched.recent().map(\.id) == kept.map(\.id))
        try await relaunched.database.write { db in
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts, rank) VALUES ('integrity-check', 1)")
        }
        try await relaunched.close()
    }

    @Test func budgetEvictsOldestExternalBeforeInlineAndNeverTheLatestOrPinned() async throws {
        let store = try open()
        let pinned = try await store.save(image(width: 12))
        try await store.setPinned(true, for: pinned.id)
        let tiny = try await store.save(capture(.plainText("oldest")))
        clock.now.addTimeInterval(1)
        let oldestBlob = try await store.save(capture(.richText(plainText: "large", rtf: Data(repeating: 1, count: 90000), html: nil)))
        clock.now.addTimeInterval(1)
        let newerBlob = try await store.save(image())
        clock.now.addTimeInterval(1)
        let newest = try await store.save(image(width: 40))
        try await store.close()
        let current = try open()
        let usage = try await current.storageUsage()
        let one = RetentionPolicy(byteLimit: usage.historyBytes - 90000)
        #expect(try await current.estimateEvictions(for: one) == 1)
        #expect(try await current.applyRetention(one) == 1)
        #expect(try await current.load(oldestBlob.id) == nil)
        #expect(try await current.recent().map(\.id) == [pinned.id, newest.id, newerBlob.id, tiny.id])
        let tight = RetentionPolicy(byteLimit: 1)
        #expect(try await current.estimateEvictions(for: tight) == 2)
        #expect(try await current.applyRetention(tight) == 2)
        #expect(try await current.recent().map(\.id) == [pinned.id, newest.id])
        try await current.close()
    }

    @Test func orphanGracePeriodStartsAtEvictionAndSurvivesRelaunch() async throws {
        let store = try open()
        let picture = try await store.save(image())
        let path = try await store.database.read { db in
            try String.fetchOne(db, sql: "SELECT blob_rel_path FROM clip_payloads")
        }
        let blob = try data.appending(path: #require(path))
        let thumb = try #require(FileManager.default.contentsOfDirectory(at: thumbs, includingPropertiesForKeys: nil).first)
        clock.now.addTimeInterval(3600)
        let kept = try await store.save(image(width: 20))
        #expect(try await store.applyRetention(RetentionPolicy(countLimit: 1)) == 1)
        #expect(try await store.load(picture.id) == nil)
        try await store.close()
        let reopened = try open()
        clock.now.addTimeInterval(599)
        try await reopened.collectGarbage()
        #expect(FileManager.default.fileExists(atPath: blob.path))
        #expect(FileManager.default.fileExists(atPath: thumb.path))
        clock.now.addTimeInterval(2)
        try await reopened.collectGarbage()
        #expect(!FileManager.default.fileExists(atPath: blob.path))
        #expect(!FileManager.default.fileExists(atPath: thumb.path))
        #expect(try await reopened.load(kept.id)?.clip == kept)
    }

    @Test(arguments: [CASStage.beforeWrite, .beforeCommit])
    func interruptedCASNeverPublishesPartialData(_ stage: CASStage) async throws {
        let store = try open()
        await store.setCASFault { current in
            if current == stage { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let item = capture(.plainText(String(repeating: "x", count: 65537) + "rollback"))
        await #expect(throws: CocoaError.self) { try await store.save(item) }
        try await store.close()
        let reopened = try open()
        #expect(try await reopened.recent().isEmpty)
        try await reopened.database.read { db throws in
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM clip_payloads") == 0)
            #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM clips_fts WHERE clips_fts MATCH 'rollback'") == 0)
        }
        let files = FileManager.default.enumerator(at: data, includingPropertiesForKeys: nil)?.allObjects as? [URL]
        let blobs = try #require(files).filter { $0.pathExtension == "txt" }
        #expect(blobs.count == (stage == .beforeWrite ? 0 : 1))
        if let orphan = blobs.first {
            #expect(try Data(contentsOf: orphan) == Data(item.payload.plainText.utf8))
            clock.now.addTimeInterval(599)
            try await reopened.collectGarbage()
            #expect(FileManager.default.fileExists(atPath: orphan.path))
            clock.now.addTimeInterval(2)
            try await reopened.collectGarbage()
            #expect(!FileManager.default.fileExists(atPath: orphan.path))
        }
    }

    @Test func concurrentWALCaptureSearchEraseAndSelfPasteStayUnique() async throws {
        let store = try open()
        let board = FakePasteboard()
        let pipeline = CapturePipeline(pasteboard: board, clock: clock)
        let seed = capture(.plainText("pinned"))
        try await store.save(seed)
        try await store.setPinned(true, for: seed.clip.id)
        try await store.warmSearch()
        let start = ContinuousClock.now
        for round in 0 ..< 12 {
            let target = try await store.save(capture(.plainText(String(repeating: "-", count: 513) + "ordinary \(round)")))
            board.copy([["public.utf8-plain-text": Data("pinned".utf8)]])
            let copy = try #require(await pipeline.pollNow())
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0 ..< 3 {
                    group.addTask { try await store.save(copy) }
                    group.addTask {
                        let rows = try await store.recent()
                        #expect(rows.count == Set(rows.map(\.contentFingerprint)).count)
                    }
                }
                group.addTask { try await store.delete(target.id) }
                group.addTask { try await store.clear(.history) }
                group.addTask {
                    for try await page in store.search("ordinary") {
                        #expect(page.hits.isEmpty || page.hits.map(\.id) == [target.id])
                    }
                }
                group.addTask {
                    let selected = try #require(try await store.load(seed.clip.id))
                    try await pipeline.write(selected.payload, source: selected.clip.source)
                    try await store.recordPaste(selected.clip.id)
                    #expect(await pipeline.pollNow() == nil)
                }
                try await group.waitForAll()
            }
        }
        let result = try await store.recent()
        #expect(try await store.searchPrefix("").hits.map(\.id) == result.map(\.id))
        #expect(try await store.searchPrefix("pinned").hits.map(\.id) == [seed.clip.id])
        #expect(result.count == 1)
        #expect(result.first?.id == seed.clip.id)
        #expect(result.first?.copyCount == 37)
        #expect(result.first?.pasteCount == 12)
        #expect(start.duration(to: .now) < .seconds(2))
    }

    @Test func clearPreviewUsesTheSameWindowAndRefusesChangesDuringConfirmation() async throws {
        let store = try open()
        let pinned = try await store.save(capture(.plainText("pin")))
        try await store.setPinned(true, for: pinned.id)
        let older = try await store.save(capture(.plainText("older")))
        clock.now.addTimeInterval(901)
        try await store.save(capture(.plainText("recent")))
        let preview = try await store.previewClear(.last15Minutes)
        #expect(preview.historyCount == 1)
        #expect(preview.pinnedCount == 0)
        clock.now.addTimeInterval(901)
        #expect(try await store.clear(.last15Minutes, confirming: preview))
        #expect(try await store.recent().map(\.id) == [pinned.id, older.id])
        let all = try await store.previewClear(.all)
        #expect(all.historyCount == 1)
        #expect(all.pinnedCount == 1)
        try await store.save(capture(.plainText("arrived during confirmation")))
        let accepted = try await store.clear(.all, confirming: all)
        #expect(!accepted)
        #expect(try await store.recent().count == 3)
    }

    @Test func retentionConfirmationCannotPruneDifferentClipsWithTheSameCount() async throws {
        let store = try open()
        let oldest = try await store.save(capture(.plainText("oldest")))
        clock.now.addTimeInterval(1)
        let latest = try await store.save(capture(.plainText("latest")))
        let policy = RetentionPolicy(countLimit: 1)
        let preview = try await store.previewRetention(policy)
        #expect(preview.count == 1)

        clock.now.addTimeInterval(1)
        try await store.recordPaste(oldest.id)
        #expect(try await !store.applyRetention(confirming: preview))
        #expect(try await store.recent().map(\.id) == [oldest.id, latest.id])
        let revised = try await store.previewRetention(policy)
        #expect(try await store.applyRetention(confirming: revised))
        #expect(try await store.recent().map(\.id) == [oldest.id])
    }

    @Test func cancelledRetentionPreviewPreservesTheOriginalAndPendingClear() async throws {
        let store = try open()
        let original = capture(.plainText(String(repeating: "x", count: 70000)))
        try await store.save(original)
        try await store.save(capture(.plainText("second")))
        try await store.save(capture(.plainText("third")))
        let clear = try await store.previewClear(.history)
        let before = try await store.storageUsage()
        let preview = try await store.previewRetention(RetentionPolicy(byteLimit: 1))
        #expect(preview.count == 2)
        #expect(try await store.storageUsage() == before)
        #expect(try await store.load(original.clip.id) == original)
        #expect(try await store.clear(.history, confirming: clear))
        #expect(try await store.recent().isEmpty)
        try await store.close()
    }

    @Test func sharedBlobOnlyReducesBudgetWhenItsLastOrdinaryReferenceExpires() async throws {
        let store = try open()
        let text = String(repeating: "s", count: 70000)
        try await store.save(capture(.plainText(text)))
        try await store.save(capture(.richText(plainText: text, rtf: Data([1]), html: nil)))
        let latest = try await store.save(capture(.plainText("newest")))
        try await store.close()
        let current = try open()
        let usage = try await current.storageUsage()
        // The two long bodies each own an FTS index share, but only the second eviction frees the shared original.
        let policy = RetentionPolicy(countLimit: 2, byteLimit: usage.historyBytes / 2)
        #expect(try await current.estimateEvictions(for: policy) == 2)
        #expect(try await current.applyRetention(policy) == 2)
        #expect(try await current.recent().map(\.id) == [latest.id])
        try await current.close()
    }

    @Test func missingOrPurgedCacheDoesNotInterruptStatisticsOrClearing() async throws {
        let store = try open()
        let picture = try await store.save(image())
        try FileManager.default.removeItem(at: thumbs)
        #expect(try await store.storageUsage().thumbnailBytes == 0)
        try await store.clearThumbnails()
        #expect(try await store.thumbnail(for: picture.id) != nil)
        #expect(try await store.storageUsage().thumbnailBytes > 0)
    }
}
