import Foundation
import GRDB
import os

struct SearchArena: Sendable {
    private struct Slot: Sendable {
        let rowID: Int64
        let id: UUID
        let kind: ClipKind
        var activity: Double
        var pin: Double?
        var frequency: Int
        let mask: UInt64
        var start: Int
        let bodyLength: Int
        let fullLength: Int
        let initialsLength: Int
        let sourceLength: Int

        var body: Range<Int> { start ..< start + bodyLength }
        var full: Range<Int> { body.upperBound ..< body.upperBound + fullLength }
        var initials: Range<Int> { full.upperBound ..< full.upperBound + initialsLength }
        var source: Range<Int> { initials.upperBound ..< initials.upperBound + sourceLength }
    }

    private var slots: [Slot] = []
    private var bytes: [UInt8] = []
    private var unused = 0

    init(_ db: Database, firstPage: Bool = false) throws {
        var sql = """
        SELECT row_id, id, kind, last_activity_at, pinned_at, plain_text_prefix, pinyin_full,
               pinyin_initials, source_display_name, copy_count + paste_count FROM clips
        """
        if firstPage {
            // Even a page filled with pins needs the default selection and all nine ordinary slots before Cycle.
            sql += """
             WHERE row_id IN (
                SELECT row_id FROM (SELECT row_id FROM clips ORDER BY pinned_at DESC,
                    CASE WHEN pinned_at IS NULL THEN last_activity_at END DESC, row_id DESC LIMIT 50)
                UNION
                SELECT row_id FROM (SELECT row_id FROM clips WHERE pinned_at IS NULL ORDER BY last_activity_at DESC, row_id DESC LIMIT 9)
            )
            """
        } else {
            sql += " ORDER BY row_id"
        }
        let rows = try Row.fetchCursor(db, sql: sql)
        while let row = try rows.next() {
            guard let kind = ClipKind(rawValue: row[2]) else { throw CocoaError(.fileReadCorruptFile) }
            append(rowID: row[0], id: row[1], kind: kind, activity: row[3], pin: row[4], frequency: row[9],
                   body: row[5], full: row[6], initials: row[7], source: row[8] ?? "")
        }
    }

    private mutating func append(rowID: Int64, id: UUID, kind: ClipKind, activity: Double, pin: Double?, frequency: Int,
                                 body: String, full: String, initials: String, source: String)
    {
        let start = bytes.count
        let bodyLength = appendText(body)
        bytes.append(contentsOf: full.utf8)
        bytes.append(contentsOf: initials.utf8)
        let sourceLength = appendText(source)
        slots.append(Slot(rowID: rowID, id: id, kind: kind, activity: activity, pin: pin, frequency: frequency,
                          mask: SearchQuery.mask(bytes[start...]), start: start, bodyLength: bodyLength,
                          fullLength: full.utf8.count, initialsLength: initials.utf8.count, sourceLength: sourceLength))
    }

    /// The complete arena follows SQLite row_id order, including after deletions and rowid reuse.
    private func index(of rowID: Int64) -> Int? {
        var lower = 0
        var upper = slots.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if slots[middle].rowID == rowID { return middle }
            if slots[middle].rowID < rowID { lower = middle + 1 } else { upper = middle }
        }
        return nil
    }

    mutating func update(_ row: Row) {
        let rowID: Int64 = row["row_id"]
        let frequency = (row["copy_count"] as Int) + (row["paste_count"] as Int)
        if let index = index(of: rowID) {
            slots[index].pin = row["pinned_at"]
            slots[index].activity = row["last_activity_at"]
            slots[index].frequency = frequency
        } else if let kind = ClipKind(rawValue: row["kind"]) {
            append(rowID: rowID, id: row["id"], kind: kind, activity: row["last_activity_at"],
                   pin: row["pinned_at"], frequency: frequency, body: row["plain_text_prefix"],
                   full: row["pinyin_full"], initials: row["pinyin_initials"], source: row["source_display_name"] ?? "")
        }
    }

    mutating func erase(_ ids: [UUID]) {
        let removed = Set(ids)
        slots.removeAll { slot in
            guard removed.contains(slot.id) else { return false }
            let range = slot.start ..< slot.source.upperBound
            for index in range { bytes[index] = 0 }
            unused += range.count
            return true
        }
        guard unused > bytes.count / 4 else { return }
        var packed: [UInt8] = []
        packed.reserveCapacity(bytes.count - unused)
        for index in slots.indices {
            let slot = slots[index]
            slots[index].start = packed.count
            packed.append(contentsOf: bytes[slot.start ..< slot.source.upperBound])
        }
        bytes = packed
        unused = 0
    }

    private mutating func appendText(_ value: String) -> Int {
        let text = value.unicodeScalars.contains { $0.value > 127 && $0.properties.isUppercase } ? value.lowercased() : value
        bytes.append(contentsOf: text.utf8)
        return text.utf8.count
    }

    private func match(_ term: SearchQuery.Term, in slot: Slot, bytes: UnsafeBufferPointer<UInt8>, fuzzy: inout FuzzyMatcher) -> SearchScore? {
        let body = bytes[slot.body]
        if let position = term.position(in: body) {
            return SearchScore(.exact, tier: 6, position: position, length: body.count, size: term.text.count)
        }
        if let score = fuzzy.score(term.text, in: body) { return SearchScore(.fuzzy, tier: 5, quality: score) }
        if let position = term.position(in: bytes[slot.full], phonetic: true) {
            return SearchScore(.pinyin, tier: 4, position: position, length: slot.fullLength, size: term.pinyin.count)
        }
        if let position = term.position(in: bytes[slot.initials], phonetic: true) {
            return SearchScore(.initials, tier: 3, position: position, length: slot.initialsLength, size: term.pinyin.count)
        }
        if let score = fuzzy.score(term.pinyin, in: bytes[slot.initials]) {
            return SearchScore(.initials, tier: 2, quality: score)
        }
        if let position = term.position(in: bytes[slot.source]) {
            return SearchScore(.source, tier: 1, position: position, length: slot.sourceLength, size: term.text.count)
        }
        return nil
    }

    private func rank(_ slot: Slot, query: SearchQuery, now: Double, bytes: UnsafeBufferPointer<UInt8>,
                      fuzzy: inout FuzzyMatcher, body: String? = nil) -> RankedClip?
    {
        let pinned = slot.pin != nil
        if query.terms.isEmpty {
            let hit = ClipMatch(id: slot.id, kind: slot.kind, isPinned: pinned, channel: nil)
            return RankedClip(hit: hit, score: pinned ? 1 : 0, date: slot.pin ?? slot.activity, rowID: slot.rowID)
        }
        var weakest: SearchScore?
        var quality = 0
        for index in query.terms.indices {
            var score = match(query.terms[index], in: slot, bytes: bytes, fuzzy: &fuzzy)
            if let body, score == nil || (slot.kind != .fileList && score?.channel != .exact) {
                score = query.terms[index].deepMatch(in: body, path: slot.kind == .fileList) ?? score
            }
            guard let score else { return nil }
            if score.tier < (weakest?.tier ?? Int.max) || score.channel == .path { weakest = score }
            quality += score.quality
        }
        guard let weakest else { return nil }
        let hit = ClipMatch(id: slot.id, kind: slot.kind, isPinned: pinned, channel: weakest.channel)
        let recency = Int(600 / (1 + max(0, now - slot.activity) / 86400))
        let frequency = min(200, Int(40 * log1p(Double(max(0, slot.frequency)))))
        // Even the largest combined adjustment (300 + 600 + 200 + 250) stays below one tier.
        let rank = weakest.tier * 1500 + quality / query.terms.count + recency + frequency + (pinned ? 250 : 0)
        return RankedClip(hit: hit, score: rank, date: slot.activity, rowID: slot.rowID)
    }

    func supplement(_ hot: RankedResults, in db: Database, pattern: String, query: SearchQuery, now: Double) throws -> ClipSearchResults {
        let rows = try Row.fetchCursor(db, sql: """
        SELECT c.row_id, c.body FROM clips_fts JOIN clip_search c ON c.row_id = clips_fts.rowid
        WHERE clips_fts MATCH ?
        """, arguments: [pattern])
        var combined = hot
        var fuzzy = FuzzyMatcher()
        while let row = try rows.next() {
            try Task.checkCancellation()
            guard let index = index(of: row[0]) else { continue }
            let slot = slots[index]
            bytes.withUnsafeBufferPointer { buffer in
                let previous = rank(slot, query: query, now: now, bytes: buffer, fuzzy: &fuzzy)
                if let previous, previous.hit.channel == .exact || slot.kind == .fileList { return }
                if let match = rank(slot, query: query, now: now, bytes: buffer, fuzzy: &fuzzy, body: row[1]) {
                    if let previous {
                        if match > previous { combined.promote(match) }
                    } else {
                        combined.include(match)
                    }
                }
            }
        }
        return combined.page
    }

    func search(_ input: String, filter: ClipFilter, limit: Int, now: Double, serial: Bool = false) -> RankedResults {
        @Sendable func scan(_ range: Range<Int>) -> RankedResults {
            // Shard-local terms avoid cross-core reference count traffic on every candidate.
            let query = SearchQuery(input)
            var result = RankedResults(filter: filter, limit: limit)
            var fuzzy = FuzzyMatcher()
            // Borrow one buffer per shard to avoid contending on the array's reference count for each field.
            bytes.withUnsafeBufferPointer { buffer in
                for index in range.reversed() {
                    let slot = slots[index]
                    guard slot.mask & query.mask == query.mask else { continue }
                    if let candidate = rank(slot, query: query, now: now, bytes: buffer, fuzzy: &fuzzy) {
                        result.include(candidate)
                    }
                }
            }
            return result
        }
        guard !serial, slots.count >= 4000 else { return scan(slots.indices) }
        let result = OSAllocatedUnfairLock(initialState: RankedResults(filter: filter, limit: limit))
        DispatchQueue.concurrentPerform(iterations: 4) { shard in
            let part = scan(shard * slots.count / 4 ..< (shard + 1) * slots.count / 4)
            result.withLock { $0.merge(part) }
        }
        return result.withLock { $0 }
    }
}
