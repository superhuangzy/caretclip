import Darwin
import Foundation
import GRDB

/// A committed deletion cannot be rolled back. Finish every independent cleanup before reporting failure.
struct ErasureCleanup {
    private(set) var failure: (any Error)?

    mutating func attempt(_ operation: () throws -> Void) {
        do { try operation() }
        catch { failure = failure ?? error }
    }
}

public enum ClearScope: Sendable {
    case last15Minutes, lastHour, today, history, all

    fileprivate func predicate(at now: Date) -> SQL {
        let since: Date
        switch self {
        case .last15Minutes: since = now.addingTimeInterval(-900)
        case .lastHour: since = now.addingTimeInterval(-3600)
        case .today: since = Calendar.current.startOfDay(for: now)
        case .history: return "pinned_at IS NULL"
        case .all: return "1"
        }
        return "pinned_at IS NULL AND last_activity_at >= \(since.timeIntervalSinceReferenceDate)"
    }
}

public struct ClearPreview: Sendable {
    public let historyCount: Int
    public let pinnedCount: Int
    fileprivate let scope: ClearScope
    fileprivate let date: Date
    fileprivate let revision: UInt64
}

public extension ClipStore {
    func delete(_ id: UUID) throws {
        try erase([id])
    }

    /// The pin check and deletion share one uninterrupted turn of the store actor.
    internal func deleteIfUnpinned(_ id: UUID) throws -> Bool {
        let pinned = try database.read { db in
            try Bool.fetchOne(db, sql: "SELECT pinned_at IS NOT NULL FROM clips WHERE id = ?", arguments: [id])
        }
        guard pinned != true else { return false }
        try delete(id)
        return true
    }

    func previewClear(_ scope: ClearScope) throws -> ClearPreview {
        let now = clock.now
        return try database.writeWithoutTransaction { db in
            let counts = try db.cachedStatement(literal: """
            SELECT count(*) - count(pinned_at) AS history, count(pinned_at) AS pinned
            FROM clips WHERE \(scope.predicate(at: now))
            """)
            let row = try Row.fetchOne(counts)
            return ClearPreview(historyCount: row?["history"] ?? 0, pinnedCount: row?["pinned"] ?? 0,
                                scope: scope, date: now, revision: searchRevision)
        }
    }

    /// False means history changed while the confirmation dialog was open.
    @discardableResult
    func clear(_ scope: ClearScope, confirming preview: ClearPreview? = nil) throws -> Bool {
        let ids: [UUID]? = try database.writeWithoutTransaction { db in
            if let preview, preview.scope != scope || preview.revision != searchRevision { return nil }
            let predicate = scope.predicate(at: preview?.date ?? clock.now)
            let selection = try db.cachedStatement(literal: "SELECT id FROM clips WHERE \(predicate)")
            return try UUID.fetchAll(selection)
        }
        guard let ids else { return false }
        try erase(ids, clearing: scope)
        return true
    }

    func collectGarbage() throws {
        // Merge the FTS deletion markers from automatic retention during the regular maintenance pass.
        try database.write { db in try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES ('optimize')") }
        try reclaimPages()
        try applyRetention(retentionPolicy)
        try sweep(until: clock.now.addingTimeInterval(-600))
    }

    internal func reclaimPages(under available: Int64? = nil) throws {
        try database.barrierWriteWithoutTransaction { db in
            var free = try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0
            guard free > 0 || available != nil else { return }
            repeat {
                try db.execute(sql: "PRAGMA incremental_vacuum(500)")
                _ = try db.checkpoint(.truncate)
                guard let available, try sqliteBytes() > available else { break }
                let remaining = try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0
                guard remaining > 0, remaining < free else { break }
                free = remaining
            } while true
        }
    }

    private func sweep(until cutoff: Date) throws {
        let blobs = dataDirectory.appending(component: "blobs")
        let manager = FileManager.default
        guard manager.fileExists(atPath: blobs.path) else { return }
        let referenced = try database.read { db in
            try String.fetchSet(db, sql: "SELECT blob_rel_path FROM clip_payloads WHERE blob_rel_path IS NOT NULL")
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        var cleanup = ErasureCleanup()
        for shard in try manager.contentsOfDirectory(at: blobs, includingPropertiesForKeys: [.isDirectoryKey]) {
            guard shard.lastPathComponent.wholeMatch(of: /[0-9a-f]{2}/) != nil else { continue }
            var files: [URL] = []
            cleanup.attempt {
                if try shard.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    files = try manager.contentsOfDirectory(at: shard, includingPropertiesForKeys: Array(keys))
                }
            }
            for file in files {
                let path = "blobs/\(shard.lastPathComponent)/\(file.lastPathComponent)"
                guard !referenced.contains(path) else { continue }
                cleanup.attempt {
                    let values = try file.resourceValues(forKeys: keys)
                    if values.isRegularFile == true, let date = values.contentModificationDate, date <= cutoff {
                        try removeBlob(file)
                    }
                }
            }
        }
        if let failure = cleanup.failure { throw failure }
    }

    internal func erase(_ ids: [UUID], automatic: Bool = false, deferIndexCompaction: Bool = false, clearing scope: ClearScope? = nil) throws {
        let removedAt = clock.now
        let directory = dataDirectory
        var cleanup = ErasureCleanup()
        func remove(_ db: Database) throws {
            var paths: Set<String> = []
            try db.inTransaction {
                if scope == .all {
                    paths = try String.fetchSet(db, sql: "SELECT blob_rel_path FROM clip_payloads WHERE blob_rel_path IS NOT NULL")
                    // Clear the external content before its deletion trigger can request an unavailable original.
                    try db.execute(sql: """
                    DELETE FROM clip_payloads;
                    DELETE FROM clips;
                    INSERT INTO clips_fts(clips_fts) VALUES ('delete-all');
                    """)
                    return .commit
                }
                paths = try Self.deleteRows(ids, in: db, directory: directory, deferIndexCompaction: deferIndexCompaction)
                let referenced = try db.cachedStatement(sql: "SELECT 1 FROM clip_payloads WHERE blob_rel_path = ? LIMIT 1")
                paths = try paths.filter { try Int.fetchOne(referenced, arguments: [$0]) == nil }
                if automatic {
                    // Persist the grace period from the last reference, regardless of the original capture date.
                    for path in paths {
                        let url = try StoredComponent.url(path, in: directory)
                        do {
                            try FileManager.default.setAttributes([.modificationDate: removedAt], ofItemAtPath: url.path)
                        } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
                            continue
                        }
                    }
                }
                return .commit
            }
            searchRevision &+= 1
            searchArena?.erase(ids)
            for id in ids { indexWeights[id] = nil }
            if automatic {
                ordinaryCount? -= ids.count
                if !paths.isEmpty { payloadUpperBound = nil }
                return
            }
            ordinaryCount = nil
            payloadUpperBound = nil
            for path in paths {
                cleanup.attempt { try removeBlob(StoredComponent.url(path, in: directory)) }
            }
            cleanup.attempt { try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES ('optimize')") }
            cleanup.attempt { try db.execute(sql: "PRAGMA incremental_vacuum") }
            cleanup.attempt { _ = try db.checkpoint(.truncate) }
        }
        // Only manual deletion unlinks files that an active WAL snapshot can still reference.
        if automatic { try database.writeWithoutTransaction(remove) }
        else { try database.barrierWriteWithoutTransaction(remove) }
        if scope == .all || scope == .history {
            cleanup.attempt { try sweep(until: .distantFuture) }
            if scope == .all { cleanup.attempt { try clearThumbnails() } }
        }
        if let failure = cleanup.failure { throw failure }
    }

    /// Shared by the committed deletion and the rollback-only retention estimate.
    internal static func deleteRows(_ ids: [UUID], in db: Database, directory: URL, deferIndexCompaction: Bool) throws -> Set<String> {
        var paths: Set<String> = []
        let parts = try db.cachedStatement(sql: """
        SELECT p.blob_rel_path, p.role FROM clip_payloads p JOIN clips c ON c.id = p.clip_id
        WHERE p.clip_id = ? AND (p.blob_rel_path IS NOT NULL OR (p.role = 'plainText' AND (p.byte_size > 512 OR c.kind = 'fileList')))
        """)
        let delete = try db.cachedStatement(sql: "DELETE FROM clips WHERE id = ?")
        var rebuild = false
        var removedIndexedBody = false
        for id in ids {
            for part in try Row.fetchAll(parts, arguments: [id]) {
                let indexed = part[1] as String == "plainText"
                if indexed, !removedIndexedBody {
                    // FTS5's in-place deletion on SQLite 3.43 needs a full index check. Use normal postings for
                    // automatic eviction and restore the manual deletion mode in the same transaction.
                    if deferIndexCompaction { try db.execute(sql: "INSERT INTO clips_fts(clips_fts, rank) VALUES ('secure-delete', 0)") }
                    removedIndexedBody = true
                }
                guard let path: String = part[0] else { continue }
                paths.insert(path)
                guard indexed else { continue }
                if try StoredComponent.indexedText(path, in: directory) == nil {
                    // FTS5 needs the original tokens to unindex a row. Rebuild once from the surviving rows.
                    try db.execute(sql: "DELETE FROM clip_payloads WHERE clip_id = ? AND role = 'plainText'", arguments: [id])
                    rebuild = true
                }
            }
            try delete.execute(arguments: [id])
        }
        if removedIndexedBody {
            if deferIndexCompaction { try db.execute(sql: "INSERT INTO clips_fts(clips_fts, rank) VALUES ('secure-delete', 1)") }
            try repairIndex(db, rebuild: rebuild, deferIndexCompaction: deferIndexCompaction)
        }
        return paths
    }

    private static func repairIndex(_ db: Database, rebuild: Bool, deferIndexCompaction: Bool) throws {
        // SQLite 3.43 secure-delete can leave malformed FTS segments, even when other documents survive.
        if try Int.fetchOne(db, sql: "SELECT 1 FROM clip_search LIMIT 1") == nil {
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES ('delete-all')")
            return
        }
        if !rebuild {
            if deferIndexCompaction { return }
            do {
                try db.execute(sql: "INSERT INTO clips_fts(clips_fts, rank) VALUES ('integrity-check', 0)")
                return
            } catch let error as DatabaseError where error.resultCode == .SQLITE_CORRUPT {
                // Rebuild from the surviving external content in this transaction.
            }
        }
        try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES ('rebuild')")
    }

    private func removeBlob(_ blob: URL) throws {
        let thumb = thumbnailURL(for: blob)
        thumbnails.removeObject(forKey: thumb.lastPathComponent as NSString)
        var cleanup = ErasureCleanup()
        cleanup.attempt { try unlinkIfPresent(blob) }
        cleanup.attempt { try unlinkIfPresent(thumb) }
        if let failure = cleanup.failure { throw failure }
    }

    internal func unlinkIfPresent(_ url: URL) throws {
        if unlink(url.path) != 0, errno != ENOENT { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
}
