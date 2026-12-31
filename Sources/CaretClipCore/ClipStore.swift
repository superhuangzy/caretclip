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
    let thumbnails = NSCache<NSString, NSData>()
    var thumbnailGeneration = 0
    var casFault: (@Sendable (CASStage) throws -> Void)?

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
            db.add(function: DatabaseFunction("read_blob", argumentCount: 1) { values in
                guard let path = String.fromDatabaseValue(values[0]) else { return nil }
                return try Data(contentsOf: StoredComponent.url(path, in: dataDirectory))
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
        try migrator.migrate(database)
    }

    public func close() throws {
        try database.barrierWriteWithoutTransaction { db in
            _ = try db.checkpoint(.truncate)
        }
        try database.close()
    }
}
