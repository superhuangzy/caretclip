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
    fileprivate let changes: Int
}

public extension ClipStore {
    func delete(_ id: UUID) throws {
        try erase([id])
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
                                scope: scope, date: now, changes: db.totalChangesCount)
        }
    }

    /// False means history changed while the confirmation dialog was open.
    @discardableResult
    func clear(_ scope: ClearScope, confirming preview: ClearPreview? = nil) throws -> Bool {
        let ids: [UUID]? = try database.writeWithoutTransaction { db in
            if let preview, preview.scope != scope || preview.changes != db.totalChangesCount { return nil }
            let predicate = scope.predicate(at: preview?.date ?? clock.now)
            let selection = try db.cachedStatement(literal: "SELECT id FROM clips WHERE \(predicate)")
            return try UUID.fetchAll(selection)
        }
        guard let ids else { return false }
        try erase(ids, clearing: scope)
        return true
    }

    func collectGarbage() throws {
        try applyRetention(retentionPolicy)
        var cleanup = ErasureCleanup()
        cleanup.attempt { try sweep(until: clock.now.addingTimeInterval(-600)) }
        cleanup.attempt {
            try database.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA incremental_vacuum(500)")
            }
        }
        if let failure = cleanup.failure { throw failure }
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

    internal func erase(_ ids: [UUID], automatic: Bool = false, clearing scope: ClearScope? = nil) throws {
        let removedAt = clock.now
        let directory = dataDirectory
        var cleanup = ErasureCleanup()
        try database.barrierWriteWithoutTransaction { db in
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
                let blobs = try db.cachedStatement(sql: """
                SELECT blob_rel_path, role FROM clip_payloads WHERE clip_id = ? AND blob_rel_path IS NOT NULL
                """)
                let delete = try db.cachedStatement(sql: "DELETE FROM clips WHERE id = ?")
                var rebuild = false
                for id in ids {
                    for part in try Row.fetchAll(blobs, arguments: [id]) {
                        let path: String = part[0]
                        paths.insert(path)
                        guard part[1] as String == "plainText" else { continue }
                        let url = try StoredComponent.url(path, in: directory)
                        if !FileManager.default.fileExists(atPath: url.path) {
                            // FTS5 needs the original tokens to unindex a row. Rebuild once from the surviving rows.
                            try db.execute(sql: "DELETE FROM clip_payloads WHERE clip_id = ? AND role = 'plainText'", arguments: [id])
                            rebuild = true
                        }
                    }
                    try delete.execute(arguments: [id])
                }
                if rebuild {
                    try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES ('rebuild')")
                } else if try Int.fetchOne(db, sql: "SELECT 1 FROM clips LIMIT 1") == nil {
                    // SQLite 3.43 secure-delete can leave a corrupt empty FTS segment after the final deletion.
                    try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES ('delete-all')")
                }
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
        if scope == .all || scope == .history {
            cleanup.attempt { try sweep(until: .distantFuture) }
            if scope == .all { cleanup.attempt { try clearThumbnails() } }
        }
        if let failure = cleanup.failure { throw failure }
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
