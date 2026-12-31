import Foundation
import GRDB

public struct StorageUsage: Sendable, Equatable {
    public let historyBytes: Int64
    public let pinnedBytes: Int64
    public let thumbnailBytes: Int64
}

public struct RetentionPreview: Sendable {
    public let policy: RetentionPolicy
    fileprivate let ids: [UUID]
    public var count: Int { ids.count }
}

private struct StorageAllocation {
    let history: Int64
    let pinned: Int64
    let ordinaryBlobs: Int64
    private let candidates: [(id: UUID, bytes: Int64)]

    init(_ db: Database, sqliteBytes: Int64, indexWeights: inout [UUID: Int64]) throws {
        let index = try Self.indexShares(db, cache: &indexWeights)
        let otherBytes = sqliteBytes - index.values.reduce(0, +)
        // Attribute each exclusive CAS file once, to its newest reference. Mixed ownership is outside both quotas.
        let rows = try Row.fetchCursor(db, sql: """
        WITH ranked AS (
            SELECT p.clip_id, p.byte_size,
                   row_number() OVER (PARTITION BY p.blob_rel_path ORDER BY c.last_activity_at DESC, c.row_id DESC) AS position,
                   min(c.pinned_at IS NULL) OVER blob = max(c.pinned_at IS NULL) OVER blob AS exclusive
            FROM clip_payloads p JOIN clips c ON c.id = p.clip_id
            WHERE p.blob_rel_path IS NOT NULL
            WINDOW blob AS (PARTITION BY p.blob_rel_path)
        ), blobs AS (
            SELECT clip_id, sum(CASE WHEN position = 1 AND exclusive THEN byte_size ELSE 0 END) AS bytes
            FROM ranked GROUP BY clip_id
        ), weights AS (
            SELECT c.id, c.pinned_at, c.last_activity_at, c.row_id, b.bytes,
                length(c.id) + length(c.content_fingerprint) +
                length(CAST(c.preview_title || c.plain_text_prefix || c.pinyin_full || c.pinyin_initials ||
                            coalesce(c.source_bundle_id, '') || coalesce(c.source_display_name, '') AS BLOB)) +
                coalesce((SELECT sum(coalesce(length(p.inline_data), 0) +
                    CASE WHEN ? AND p.role = 'plainText' AND (p.byte_size > 512 OR c.kind = 'fileList') THEN p.byte_size ELSE 0 END)
                    FROM clip_payloads p WHERE p.clip_id = c.id), 0) +
                coalesce((SELECT sum(length(CAST(path || display_name || ut_type_identifier AS BLOB)))
                    FROM clip_file_snapshots WHERE clip_id = c.id), 0) AS weight
            FROM clips c LEFT JOIN blobs b ON c.id = b.clip_id
        )
        SELECT id, pinned_at IS NOT NULL AS pinned, bytes, weight, sum(weight) OVER () AS total
        FROM weights ORDER BY last_activity_at, row_id
        """, arguments: [index.isEmpty])
        var pinnedDatabase: Int64 = 0
        var pinnedBlobs: Int64 = 0
        var historyBlobs: Int64 = 0
        var ordinary: [(id: UUID, bytes: Int64, external: Bool)] = []
        var cumulativeWeight: Int64 = 0
        var allocated: Int64 = 0
        while let row = try rows.next() {
            // Apportion the remaining shared pages and WAL frames by logical bytes.
            let id: UUID = row["id"]
            cumulativeWeight += row["weight"] as Int64
            let total: Int64 = row["total"]
            let throughRow = Int64(Double(otherBytes) * Double(cumulativeWeight) / Double(total))
            let share = throughRow - allocated + (index[id] ?? 0)
            allocated = throughRow
            let external: Int64? = row["bytes"]
            if row["pinned"] as Bool {
                pinnedDatabase += share
                pinnedBlobs += external ?? 0
            } else {
                historyBlobs += external ?? 0
                ordinary.append((id, share + (external ?? 0), external != nil))
            }
        }
        history = sqliteBytes - pinnedDatabase + historyBlobs
        pinned = pinnedDatabase + pinnedBlobs
        ordinaryBlobs = historyBlobs
        let eligible = ordinary.dropLast()
        candidates = (eligible.filter(\.external) + eligible.filter { !$0.external }).map { ($0.id, $0.bytes) }
    }

    /// Charge actual FTS pages to their owners. Only a shared index needs per-body compression measurements.
    private static func indexShares(_ db: Database, cache: inout [UUID: Int64]) throws -> [UUID: Int64] {
        guard try Bool.fetchOne(db, sql: """
        SELECT EXISTS(SELECT 1 FROM clips WHERE pinned_at IS NOT NULL)
           AND EXISTS(SELECT 1 FROM clips WHERE pinned_at IS NULL)
        """) == true else { return [:] }
        let bodies = try Row.fetchAll(db, sql: """
        SELECT c.id, c.row_id, c.pinned_at IS NOT NULL AS pinned, p.byte_size
        FROM clips c JOIN clip_payloads p ON p.clip_id = c.id
        WHERE p.role = 'plainText' AND (p.byte_size > 512 OR c.kind = 'fileList')
        """)
        guard let first = bodies.first else { return [:] }
        let owner: Bool = first["pinned"]
        if bodies.contains(where: { $0["pinned"] as Bool != owner }) {
            try measureIndexWeights(db, bodies: bodies, cache: &cache)
        }
        var remainingBytes = try Int64.fetchOne(db, sql: """
        SELECT sum(pgsize) FROM dbstat WHERE aggregate = 1 AND name GLOB 'clips_fts_*'
        """) ?? 0
        let weights = bodies.map { body -> (id: UUID, weight: Int64) in
            let id: UUID = body["id"]
            return (id, cache[id] ?? body["byte_size"])
        }
        var remainingWeight = weights.reduce(Int64(0)) { $0 + $1.weight }
        var shares: [UUID: Int64] = [:]
        for (id, weight) in weights where weight > 0 {
            let share = Int64(Double(remainingBytes) * Double(weight) / Double(remainingWeight))
            shares[id] = share
            remainingBytes -= share
            remainingWeight -= weight
        }
        return shares
    }

    private static func measureIndexWeights(_ db: Database, bodies: [Row], cache: inout [UUID: Int64]) throws {
        var scratch: DatabaseQueue?
        let projection = try db.cachedStatement(sql: "SELECT CAST(body AS BLOB) FROM clip_search WHERE row_id = ?")
        for body in bodies {
            let id: UUID = body["id"]
            let rowID: Int64 = body["row_id"]
            if cache[id] == nil {
                guard let bytes = try Data.fetchOne(projection, arguments: [rowID]), !bytes.isEmpty else { continue }
                if scratch == nil {
                    scratch = try DatabaseQueue()
                    try scratch?.writeWithoutTransaction { db in
                        try db.execute(sql: """
                        PRAGMA temp_store = MEMORY;
                        PRAGMA secure_delete = ON;
                        CREATE VIRTUAL TABLE sample USING fts5(body, content='', tokenize='trigram');
                        """)
                    }
                }
                cache[id] = try scratch?.writeWithoutTransaction { db in
                    try db.execute(sql: "INSERT INTO sample(rowid, body) VALUES (?, CAST(? AS TEXT))", arguments: [rowID, bytes])
                    let size = try Int64.fetchOne(db, sql: "SELECT sum(length(block)) FROM sample_data")
                    try db.execute(sql: "INSERT INTO sample(sample) VALUES ('delete-all')")
                    return size
                }
            }
        }
    }

    func evict(over limit: Int64, ids: inout [UUID]) {
        let required = Set(ids)
        var deficit = history - limit
        for clip in candidates where required.contains(clip.id) {
            deficit -= clip.bytes
        }
        for clip in candidates where !required.contains(clip.id) {
            guard deficit > 0 else { break }
            ids.append(clip.id)
            deficit -= clip.bytes
        }
    }
}

public extension ClipStore {
    func estimateEvictions(for policy: RetentionPolicy) throws -> Int {
        try previewRetention(policy).count
    }

    func previewRetention(_ policy: RetentionPolicy) throws -> RetentionPreview {
        var ids = try candidates(for: policy)
        if let limit = policy.byteLimit, (ordinaryCount ?? 0) > 1 {
            let sqlite = try sqliteBytes()
            if try sqlite > availableSQLiteBytes(limit) {
                let allocation = try database.read { db in try StorageAllocation(db, sqliteBytes: sqlite, indexWeights: &indexWeights) }
                payloadUpperBound = allocation.ordinaryBlobs
                allocation.evict(over: max(0, limit), ids: &ids)
            }
        }
        return RetentionPreview(policy: policy, ids: ids)
    }

    /// A paste or pin can change which clips will be pruned without changing the count.
    func applyRetention(confirming preview: RetentionPreview) throws -> Bool {
        let current = try previewRetention(preview.policy)
        guard current.ids == preview.ids else { return false }
        try apply(current)
        return true
    }

    @discardableResult
    func applyRetention(_ policy: RetentionPolicy) throws -> Int {
        let preview = try previewRetention(policy)
        try apply(preview)
        return preview.count
    }

    private func apply(_ preview: RetentionPreview) throws {
        if !preview.ids.isEmpty {
            try erase(preview.ids, automatic: true)
            if let limit = preview.policy.byteLimit {
                // Count- and age-based deletions can also push the WAL over a tight budget.
                let available = try availableSQLiteBytes(limit)
                if try sqliteBytes() > available { try reclaimPages(under: available) }
            }
        }
        retentionPolicy = preview.policy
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
        guard excess > 0 || policy.retentionDays != nil else { return [] }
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
            return ids
        }
    }

    private func availableSQLiteBytes(_ limit: Int64) throws -> Int64 {
        if payloadUpperBound == nil {
            payloadUpperBound = try database.read { db in
                try Int64.fetchOne(db, sql: "SELECT sum(byte_size) FROM clip_payloads WHERE blob_rel_path IS NOT NULL") ?? 0
            }
        }
        return max(0, limit) - (payloadUpperBound ?? 0)
    }

    internal func sqliteBytes() throws -> Int64 {
        try ["db.sqlite", "db.sqlite-wal"].reduce(0) { total, name in
            let url = dataDirectory.appending(component: name)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return total + ((attributes[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    func storageUsage() throws -> StorageUsage {
        let sqlite = try sqliteBytes()
        let allocation = try database.read { db in try StorageAllocation(db, sqliteBytes: sqlite, indexWeights: &indexWeights) }
        let thumbBytes = try thumbnailFiles().reduce(Int64(0)) { total, file in
            try total + Int64(file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        return StorageUsage(historyBytes: allocation.history, pinnedBytes: allocation.pinned, thumbnailBytes: thumbBytes)
    }
}
