import Foundation
import GRDB

extension Clip {
    func insert(into db: Database, prefix: String) throws -> Row {
        let bundleID: String?
        let displayName: String?
        switch source {
        case let .application(bundle, name):
            bundleID = bundle
            displayName = name
        case .unknown:
            bundleID = nil
            displayName = nil
        }
        let statement = try db.cachedStatement(sql: """
        INSERT INTO clips (
            id, kind, content_fingerprint, preview_title, plain_text_prefix, pinyin_full, pinyin_initials,
            source_bundle_id, source_display_name, first_copied_at, last_activity_at, copy_count, paste_count,
            pinned_at, total_payload_bytes, image_width, image_height, image_uti
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING *
        """)
        guard let row = try Row.fetchOne(statement, arguments: [
            id, kind.rawValue, contentFingerprint, previewTitle, prefix, pinyinFull, indexedInitials,
            bundleID, displayName, firstCopiedAt.timeIntervalSinceReferenceDate, lastActivityAt.timeIntervalSinceReferenceDate,
            copyCount, pasteCount, pinnedAt?.timeIntervalSinceReferenceDate, totalPayloadBytes,
            imageMetadata?.width, imageMetadata?.height, imageMetadata?.uti,
        ]) else { throw CocoaError(.fileWriteUnknown) }
        for (ordinal, file) in fileSnapshots.enumerated() {
            let insert = try db.cachedStatement(sql: """
            INSERT INTO clip_file_snapshots (clip_id, ordinal, path, display_name, is_directory, ut_type_identifier)
            VALUES (?, ?, ?, ?, ?, ?)
            """)
            try insert.execute(arguments: [id, ordinal, file.path, file.displayName, file.isDirectory, file.utTypeIdentifier])
        }
        return row
    }

    init(row: Row, db: Database) throws {
        let id: UUID = row["id"]
        guard let kind = ClipKind(rawValue: row["kind"]) else { throw CocoaError(.fileReadCorruptFile) }
        var source = ClipSource.unknown
        if let bundleID: String = row["source_bundle_id"] {
            source = .application(bundleID: bundleID, displayName: row["source_display_name"])
        }
        var image: ImageMetadata?
        if let uti: String = row["image_uti"] {
            image = ImageMetadata(uti: uti, width: row["image_width"], height: row["image_height"], byteSize: row["total_payload_bytes"])
        }
        var files: [FileSnapshot] = []
        if kind == .fileList {
            files = try Row.fetchAll(db, sql: "SELECT * FROM clip_file_snapshots WHERE clip_id = ? ORDER BY ordinal", arguments: [id]).map {
                FileSnapshot(path: $0["path"], displayName: $0["display_name"], isDirectory: $0["is_directory"], utTypeIdentifier: $0["ut_type_identifier"])
            }
        }
        let pinned: Double? = row["pinned_at"]
        self.init(
            id: id, kind: kind, contentFingerprint: row["content_fingerprint"], previewTitle: row["preview_title"],
            pinyinFull: row["pinyin_full"], indexedInitials: row["pinyin_initials"], source: source,
            firstCopiedAt: Date(timeIntervalSinceReferenceDate: row["first_copied_at"]),
            lastActivityAt: Date(timeIntervalSinceReferenceDate: row["last_activity_at"]),
            copyCount: row["copy_count"], pasteCount: row["paste_count"], pinnedAt: pinned.map(Date.init(timeIntervalSinceReferenceDate:)),
            totalPayloadBytes: row["total_payload_bytes"], imageMetadata: image, fileSnapshots: files
        )
    }
}

extension ClipPayload {
    var searchPrefix: String {
        let text = preview
        guard text.utf8.count > 512 else { return text }
        var bytes = text.utf8.prefix(512)
        while !bytes.isEmpty {
            if let prefix = String(bytes: bytes, encoding: .utf8) { return prefix }
            bytes = bytes.dropLast()
        }
        return ""
    }
}

public extension ClipStore {
    @discardableResult
    func save(_ capture: CapturedClip) async throws -> Clip {
        let saved = try commit(capture)
        try applyRetention(retentionPolicy)
        if saved.kind == .image {
            // The original is committed. A failed preview can be retried at render time.
            _ = try? await thumbnail(for: saved.id)
        }
        return saved
    }

    private func commit(_ capture: CapturedClip) throws -> Clip {
        let clip = capture.clip
        let components = capture.payload.components.map(StoredComponent.init)
        let fault = casFault
        casFault = nil
        var writtenText: String?
        for part in components where part.path != nil {
            try fault?(.beforeWrite)
            if try part.writeBlob(in: dataDirectory, at: clock.now), part.component.role == .plainText {
                writtenText = part.path
            }
        }
        let (saved, inserted, row) = try database.write { db in
            if let writtenText, try Int.fetchOne(db, sql: "SELECT 1 FROM clip_payloads WHERE blob_rel_path = ? LIMIT 1", arguments: [writtenText]) != nil {
                // A re-capture restored an original shared with older rows that lacked its FTS tokens.
                try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES ('rebuild')")
            }
            let update = try db.cachedStatement(sql: """
            UPDATE clips SET copy_count = copy_count + 1, last_activity_at = ?
            WHERE content_fingerprint = ? RETURNING *
            """)
            if let row = try Row.fetchOne(update, arguments: [clip.lastActivityAt.timeIntervalSinceReferenceDate, clip.contentFingerprint]) {
                return try (Clip(row: row, db: db), false, row)
            }
            let row = try clip.insert(into: db, prefix: capture.payload.searchPrefix)
            for part in components { try part.insert(into: db, clipID: clip.id) }
            try fault?(.beforeCommit)
            return (clip, true, row)
        }
        searchChanged(row)
        if inserted, saved.pinnedAt == nil {
            ordinaryCount? += 1
            for part in components where part.path != nil {
                payloadUpperBound? += Int64(part.component.data.count)
            }
        }
        return saved
    }

    func setPinned(_ pinned: Bool, for id: UUID) throws {
        let row = try database.write { db in
            try Row.fetchOne(db, sql: """
            UPDATE clips SET pinned_at = CASE WHEN ? THEN coalesce(pinned_at, ?) END WHERE id = ? RETURNING *
            """, arguments: [pinned, clock.now.timeIntervalSinceReferenceDate, id])
        }
        if let row { searchChanged(row) }
        ordinaryCount = nil
        payloadUpperBound = nil
        if !pinned { try applyRetention(retentionPolicy) }
    }

    func recordPaste(_ id: UUID, moveToTop: Bool = true) throws {
        let row = try database.write { db in
            try Row.fetchOne(db, sql: """
            UPDATE clips SET paste_count = paste_count + 1, last_activity_at = coalesce(?, last_activity_at) WHERE id = ? RETURNING *
            """, arguments: [moveToTop ? clock.now.timeIntervalSinceReferenceDate : nil, id])
        }
        if let row { searchChanged(row) }
    }

    nonisolated func recent(limit: Int = 50) async throws -> [Clip] {
        try await database.read { db in
            try Row.fetchAll(db, sql: """
            SELECT * FROM clips
            ORDER BY pinned_at DESC, CASE WHEN pinned_at IS NULL THEN last_activity_at END DESC, row_id DESC
            LIMIT ?
            """, arguments: [max(0, limit)]).map { try Clip(row: $0, db: db) }
        }
    }

    private func readComponent(_ part: Row) throws -> Data {
        guard let path: String = part["blob_rel_path"] else { return part["inline_data"] }
        let data = try Data(contentsOf: StoredComponent.url(path, in: dataDirectory))
        guard data.count == part["byte_size"], StoredComponent.digest(data) == part["sha256"] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    func loadPlainText(_ id: UUID) throws -> String? {
        try Task.checkCancellation()
        return try database.read { db in
            let part = try Row.fetchOne(db, sql: """
            SELECT inline_data, blob_rel_path, byte_size, sha256 FROM clip_payloads
            WHERE clip_id = ? AND role = 'plainText'
            """, arguments: [id])
            guard let part else { return nil }
            guard let text = try String(data: readComponent(part), encoding: .utf8) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return text
        }
    }

    func load(_ id: UUID) throws -> CapturedClip? {
        try database.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM clips WHERE id = ?", arguments: [id]) else { return nil }
            let clip = try Clip(row: row, db: db)
            if clip.kind == .fileList { return CapturedClip(clip: clip, payload: .fileList(clip.fileSnapshots)) }
            var bytes: [String: Data] = [:]
            for part in try Row.fetchAll(db, sql: "SELECT * FROM clip_payloads WHERE clip_id = ?", arguments: [id]) {
                bytes[part["role"]] = try readComponent(part)
            }
            if let metadata = clip.imageMetadata, let data = bytes["image"] {
                return CapturedClip(clip: clip, payload: .image(data: data, metadata: metadata))
            }
            guard let data = bytes["plainText"], let text = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let payload: ClipPayload = clip.kind == .richText
                ? .richText(plainText: text, rtf: bytes["rtf"], html: bytes["html"])
                : .plainText(text)
            return CapturedClip(clip: clip, payload: payload)
        }
    }
}
