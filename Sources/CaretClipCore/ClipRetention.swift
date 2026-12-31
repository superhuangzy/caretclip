import Foundation
import GRDB

public struct StorageUsage: Sendable, Equatable {
    public let historyBytes: Int64
    public let pinnedBytes: Int64
    public let thumbnailBytes: Int64
}

extension ClipStore {
    public func estimateEvictions(for policy: RetentionPolicy) throws -> Int {
        try candidates(for: policy).count
    }

    @discardableResult
    public func applyRetention(_ policy: RetentionPolicy) throws -> Int {
        let ids = try candidates(for: policy)
        if !ids.isEmpty { try erase(ids, automatic: true) }
        retentionPolicy = policy
        return ids.count
    }

    private func candidates(for policy: RetentionPolicy) throws -> [UUID] {
        if ordinaryCount == nil {
            ordinaryCount = try database.read { db in
                try Int.fetchOne(db, sql: "SELECT count(*) FROM clips WHERE pinned_at IS NULL")
            }
        }
        let count = ordinaryCount ?? 0
        guard count > 1 else { return [] }
        let excess = count - max(1, policy.countLimit ?? count)
        let deficit = try budgetDeficit(policy.byteLimit)
        guard excess > 0 || policy.retentionDays != nil || deficit > 0 else { return [] }
        return try database.read { db in
            var ids: [UUID] = []
            if let days = policy.retentionDays {
                let cutoff = clock.now.addingTimeInterval(-Double(days) * 86400)
                ids = try UUID.fetchAll(db, sql: """
                SELECT id FROM clips INDEXED BY clips_activity
                WHERE pinned_at IS NULL AND last_activity_at < ?
                ORDER BY last_activity_at, row_id LIMIT ?
                """, arguments: [cutoff.timeIntervalSinceReferenceDate, count - 1])
            }
            if ids.count < excess {
                ids = try UUID.fetchAll(db, sql: """
                SELECT id FROM clips INDEXED BY clips_activity WHERE pinned_at IS NULL
                ORDER BY last_activity_at, row_id LIMIT ?
                """, arguments: [excess])
            }
            if deficit > 0 {
                try evictForBudget(db, deficit: deficit, ids: &ids)
            }
            return ids
        }
    }

    private func budgetDeficit(_ limit: Int64?) throws -> Int64 {
        guard let limit else { return 0 }
        let available = try max(0, limit) - sqliteBytes()
        if let payloadUpperBound, payloadUpperBound <= available { return 0 }
        let actual = try database.read(payloadUsage).history
        payloadUpperBound = actual
        return actual - available
    }

    private func evictForBudget(_ db: Database, deficit: Int64, ids: inout [UUID]) throws {
        // A shared blob is reclaimed by its newest reference, or never if a pin owns it.
        let rows = try Row.fetchAll(db, sql: """
        WITH ranked AS (
            SELECT p.clip_id, p.byte_size,
                   row_number() OVER (PARTITION BY p.blob_rel_path
                                      ORDER BY c.pinned_at DESC, c.last_activity_at DESC, c.row_id DESC) AS position
            FROM clip_payloads p JOIN clips c ON c.id = p.clip_id
            WHERE p.blob_rel_path IS NOT NULL
        ), blobs AS (
            SELECT clip_id, sum(CASE WHEN position > 1 THEN byte_size ELSE 0 END) AS shared
            FROM ranked GROUP BY clip_id
        )
        SELECT c.id, c.total_payload_bytes - coalesce(b.shared, 0) AS reclaimed
        FROM clips c LEFT JOIN blobs b ON c.id = b.clip_id
        WHERE c.pinned_at IS NULL AND c.row_id <> (
            SELECT row_id FROM clips INDEXED BY clips_activity WHERE pinned_at IS NULL
            ORDER BY last_activity_at DESC, row_id DESC LIMIT 1
        )
        ORDER BY (b.clip_id IS NOT NULL) DESC, c.last_activity_at, c.row_id
        """)
        let required = Set(ids)
        var remaining = deficit
        for row in rows where required.contains(row["id"]) {
            remaining -= row["reclaimed"] as Int64
        }
        for row in rows where !required.contains(row["id"]) {
            guard remaining > 0 else { break }
            ids.append(row["id"])
            remaining -= row["reclaimed"] as Int64
        }
    }

    func sqliteBytes() throws -> Int64 {
        try ["db.sqlite", "db.sqlite-wal"].reduce(0) { total, name in
            let url = dataDirectory.appending(component: name)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return total + ((attributes[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    func payloadUsage(_ db: Database) throws -> (history: Int64, pinned: Int64) {
        let row = try Row.fetchOne(db, sql: """
        SELECT sum(bytes) FILTER (WHERE pinned = 0) AS history,
               sum(bytes) FILTER (WHERE ordinary = 0) AS pinned
        FROM (
            SELECT max(p.byte_size) AS bytes, max(c.pinned_at IS NOT NULL) AS pinned,
                   max(c.pinned_at IS NULL) AS ordinary
            FROM clip_payloads p JOIN clips c ON c.id = p.clip_id
            WHERE p.blob_rel_path IS NOT NULL
            GROUP BY p.blob_rel_path
        )
        """)
        let pinnedInline = try Int64.fetchOne(db, sql: """
        SELECT sum(p.byte_size) FROM clips c JOIN clip_payloads p ON p.clip_id = c.id
        WHERE c.pinned_at IS NOT NULL AND p.blob_rel_path IS NULL
        """) ?? 0
        return ((row?["history"] ?? 0) - pinnedInline, (row?["pinned"] ?? 0) + pinnedInline)
    }

    public func storageUsage() throws -> StorageUsage {
        let payloads = try database.read(payloadUsage)
        let thumbBytes = try thumbnailFiles().reduce(Int64(0)) { total, file in
            try total + Int64(file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        return try StorageUsage(historyBytes: sqliteBytes() + payloads.history, pinnedBytes: payloads.pinned, thumbnailBytes: thumbBytes)
    }
}
