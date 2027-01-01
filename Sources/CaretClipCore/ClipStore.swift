import Foundation
import GRDB

package enum CASStage: Sendable {
    case beforeWrite, beforeCommit
}

/// Mutations and CAS reads share the actor. Search reads use concurrent WAL snapshots.
public actor ClipStore {
    package nonisolated let database: DatabasePool
    let dataDirectory: URL
    let thumbnailDirectory: URL
    let clock: any Clock
    var retentionPolicy: RetentionPolicy
    var ordinaryCount: Int?
    // Over-counting shared components here avoids a GROUP BY on the capture hot path.
    var payloadUpperBound: Int64?
    var indexWeights: [UUID: Int64] = [:]
    let thumbnails = NSCache<NSString, NSData>()
    var thumbnailGeneration = 0
    var casFault: (@Sendable (CASStage) throws -> Void)?
    var searchArena: SearchArena?
    var searchObservers: [UUID: AsyncStream<Void>.Continuation] = [:]
    var searchRevision: UInt64 = 0 {
        didSet { for observer in searchObservers.values { observer.yield(()) } }
    }

    var searchWarmup: Task<Void, Error>?

    func searchChanged(_ row: Row) {
        searchRevision &+= 1
        searchArena?.update(row)
    }

    package func setCASFault(_ fault: @escaping @Sendable (CASStage) throws -> Void) {
        casFault = fault
    }

    static func prepareDirectory(_ url: URL) throws {
        var directory = url
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }

    public init(
        dataDirectory: URL = AppIdentity.current.dataDirectory,
        thumbnailDirectory: URL = AppIdentity.current.thumbnailDirectory,
        clock: any Clock,
        retentionPolicy: RetentionPolicy = RetentionPolicy()
    ) throws {
        self.dataDirectory = dataDirectory
        self.thumbnailDirectory = thumbnailDirectory
        self.clock = clock
        self.retentionPolicy = retentionPolicy
        thumbnails.countLimit = 50
        try Self.prepareDirectory(dataDirectory)
        try Self.prepareDirectory(thumbnailDirectory)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            db.add(function: DatabaseFunction("search_bytes", argumentCount: 1, pure: true) { values in
                Data.fromDatabaseValue(values[0])?.searchProjection
            })
            db.add(function: DatabaseFunction("read_blob", argumentCount: 1) { values in
                guard let path = String.fromDatabaseValue(values[0]) else { return nil }
                // Shared references have no tokens until the original has been restored.
                return try StoredComponent.indexedText(path, in: dataDirectory) ?? Data()
            })
            if !db.configuration.readonly {
                try db.execute(sql: "PRAGMA page_size = 4096; PRAGMA auto_vacuum = INCREMENTAL;")
            }
            try db.execute(sql: """
            PRAGMA foreign_keys = ON;
            PRAGMA synchronous = NORMAL;
            PRAGMA busy_timeout = 5000;
            PRAGMA temp_store = MEMORY;
            PRAGMA secure_delete = ON;
            """)
        }
        database = try DatabasePool(path: dataDirectory.appending(component: "db.sqlite").path, configuration: configuration)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("clips") { db in
            try db.execute(sql: """
            CREATE TABLE clips (
                row_id INTEGER PRIMARY KEY,
                id BLOB NOT NULL UNIQUE,
                kind TEXT NOT NULL,
                content_fingerprint TEXT NOT NULL UNIQUE,
                preview_title TEXT NOT NULL,
                plain_text_prefix TEXT NOT NULL,
                pinyin_full TEXT NOT NULL,
                pinyin_initials TEXT NOT NULL,
                source_bundle_id TEXT,
                source_display_name TEXT,
                first_copied_at REAL NOT NULL,
                last_activity_at REAL NOT NULL,
                copy_count INTEGER NOT NULL,
                paste_count INTEGER NOT NULL,
                pinned_at REAL,
                total_payload_bytes INTEGER NOT NULL,
                image_width INTEGER,
                image_height INTEGER,
                image_uti TEXT
            );
            CREATE INDEX clips_activity ON clips(last_activity_at) WHERE pinned_at IS NULL;
            CREATE INDEX clips_history ON clips(pinned_at DESC, CASE WHEN pinned_at IS NULL THEN last_activity_at END DESC, row_id DESC);
            CREATE TABLE clip_payloads (
                clip_id BLOB NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
                role TEXT NOT NULL,
                uti TEXT NOT NULL,
                sha256 TEXT NOT NULL,
                byte_size INTEGER NOT NULL,
                inline_data BLOB,
                blob_rel_path TEXT,
                PRIMARY KEY (clip_id, role),
                CHECK ((inline_data IS NULL) <> (blob_rel_path IS NULL)),
                CHECK ((role = 'image' OR byte_size > 65536) = (blob_rel_path IS NOT NULL))
            ) WITHOUT ROWID;
            CREATE INDEX payload_blobs ON clip_payloads(blob_rel_path) WHERE blob_rel_path IS NOT NULL;
            CREATE TABLE clip_file_snapshots (
                clip_id BLOB NOT NULL REFERENCES clips(id) ON DELETE CASCADE,
                ordinal INTEGER NOT NULL,
                path TEXT NOT NULL,
                display_name TEXT NOT NULL,
                is_directory INTEGER NOT NULL,
                ut_type_identifier TEXT NOT NULL,
                PRIMARY KEY (clip_id, ordinal)
            ) WITHOUT ROWID;
            CREATE VIEW clip_search AS
                SELECT c.row_id, CAST(coalesce(p.inline_data, read_blob(p.blob_rel_path)) AS TEXT) AS body
                FROM clips c JOIN clip_payloads p ON p.clip_id = c.id
                WHERE p.role = 'plainText' AND (p.byte_size > 512 OR c.kind = 'fileList');
            CREATE VIRTUAL TABLE clips_fts USING fts5(
                body, content='clip_search', content_rowid='row_id', tokenize='trigram'
            );
            INSERT INTO clips_fts(clips_fts, rank) VALUES ('secure-delete', 1);
            CREATE TRIGGER index_plain_text AFTER INSERT ON clip_payloads WHEN NEW.role = 'plainText' BEGIN
                INSERT INTO clips_fts(rowid, body)
                SELECT row_id, body FROM clip_search WHERE row_id = (SELECT row_id FROM clips WHERE id = NEW.clip_id);
            END;
            CREATE TRIGGER unindex_plain_text BEFORE DELETE ON clips BEGIN
                INSERT INTO clips_fts(clips_fts, rowid, body)
                SELECT 'delete', row_id, body FROM clip_search WHERE row_id = OLD.row_id;
            END;
            """)
        }
        migrator.registerMigration("searchProjections") { db in
            let update = try db.cachedStatement(sql: """
            UPDATE clips SET preview_title = ?, pinyin_full = ?, pinyin_initials = ? WHERE row_id = ?
            """)
            var lastID: Int64 = 0
            while true {
                let rows = try Row.fetchAll(db, sql: """
                SELECT row_id, preview_title FROM clips
                WHERE row_id > ? AND pinyin_full = '' AND pinyin_initials = '' ORDER BY row_id LIMIT 500
                """, arguments: [lastID])
                guard !rows.isEmpty else { return }
                for row in rows {
                    lastID = row[0]
                    let title: String = row[1]
                    let display = title.clipDisplayText
                    let pinyin = Pinyin.index(title)
                    if title != display || !pinyin.full.isEmpty {
                        try update.execute(arguments: [display, pinyin.full, pinyin.initials, lastID])
                    }
                }
            }
        }
        migrator.registerMigration("searchPastNUL") { db in
            try db.execute(sql: """
            DROP VIEW clip_search;
            CREATE VIEW clip_search AS
                SELECT c.row_id, CAST(search_bytes(coalesce(p.inline_data, read_blob(p.blob_rel_path))) AS TEXT) AS body
                FROM clips c JOIN clip_payloads p ON p.clip_id = c.id
                WHERE p.role = 'plainText' AND (p.byte_size > 512 OR c.kind = 'fileList');
            INSERT INTO clips_fts(clips_fts) VALUES ('rebuild');
            """)
        }
        migrator.registerMigration("positionalInitials") { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT row_id, preview_title, pinyin_initials FROM clips WHERE pinyin_initials != '' AND preview_title GLOB ?
            """, arguments: [Pinyin.polyphonePattern])
            let update = try db.cachedStatement(sql: "UPDATE clips SET pinyin_initials = ? WHERE row_id = ?")
            for row in rows {
                let initials = Pinyin.index(row[1]).initials
                if initials != row[2] as String { try update.execute(arguments: [initials, row[0] as Int64]) }
            }
        }
        migrator.registerMigration("foldedSearchText") { db in
            try db.execute(sql: "INSERT INTO clips_fts(clips_fts) VALUES ('rebuild')")
        }
        try migrator.migrate(database)
        // Opening a GRDB pool writes a WAL frame even without a capture. Keep the post-GC budget stable on relaunch.
        try database.writeWithoutTransaction { db in
            _ = try db.checkpoint(.truncate)
        }
    }

    public func close() throws {
        searchWarmup?.cancel()
        for observer in searchObservers.values { observer.finish() }
        searchObservers.removeAll()
        searchRevision &+= 1
        searchArena = nil
        try database.barrierWriteWithoutTransaction { db in
            _ = try db.checkpoint(.truncate)
        }
        try database.close()
    }
}
