import Foundation
import GRDB

/// GRDB wrapper owning the Ryotunes SQLite database.
///
/// All access goes through `dbQueue`, a single serial `DatabaseQueue` opened
/// with WAL journaling, `synchronous=NORMAL`, a 5 second busy timeout, and
/// foreign keys enabled. `AppDatabase` is safe to pass across concurrency
/// domains because GRDB serialises access internally.
///
/// Schema versioning is owned exclusively by GRDB's `DatabaseMigrator`
/// (`grdb_migrations` table). `PRAGMA user_version` is never read or written.
final class AppDatabase: @unchecked Sendable {

    let dbQueue: DatabaseQueue

    init(dbQueue: DatabaseQueue) {
        self.dbQueue = dbQueue
    }

    // MARK: - Opening

    /// Opens `Application Support/Ryotunes/ryotunes.sqlite`, creating the data
    /// directories first, and applies any pending migrations.
    static func openDefault() throws -> AppDatabase {
        try LocalPaths.ensureDirectories()
        return try open(path: LocalPaths.databaseURL.path)
    }

    /// Opens (or creates) the database at `path` and applies pending
    /// migrations. `path` may be `":memory:"` for a throwaway database, or use
    /// `inMemory()`.
    static func open(path: String) throws -> AppDatabase {
        var configuration = Configuration()
        configuration.journalMode = .wal
        configuration.busyMode = .timeout(5)
        configuration.foreignKeysEnabled = true
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
        }
        let queue = try DatabaseQueue(path: path, configuration: configuration)
        let database = AppDatabase(dbQueue: queue)
        try database.migrate()
        return database
    }

    /// In-memory database for tests; applies the same migrations as
    /// `openDefault()`.
    static func inMemory() throws -> AppDatabase {
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)
        configuration.foreignKeysEnabled = true
        let queue = try DatabaseQueue(configuration: configuration)
        let database = AppDatabase(dbQueue: queue)
        try database.migrate()
        return database
    }

    // MARK: - Migrations

    /// Applies pending migrations. Safe to call repeatedly; `open(path:)`,
    /// `openDefault()`, and `inMemory()` already call this.
    func migrate() throws {
        try Self.migrator.migrate(dbQueue)
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            // Key/value settings: every value is stored as a string, mirroring
            // the Go schema (docs/PERSISTENCE.md).
            try db.execute(sql: """
                CREATE TABLE settings (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                )
                """)

            // Imported local tracks. Stores the whole `Track` so a reload is
            // lossless: artists as a JSON array, rating, ids, thumbnail, and
            // track/disc numbers. `path` is relative to `LocalPaths.musicRoot`
            // (POSIX separators); `id` is `"LOCAL:<path>"`.
            try db.execute(sql: """
                CREATE TABLE local_tracks (
                    id TEXT PRIMARY KEY,
                    path TEXT NOT NULL UNIQUE,
                    title TEXT NOT NULL,
                    artists_json TEXT NOT NULL,
                    artist_id TEXT,
                    album TEXT NOT NULL,
                    album_id TEXT,
                    duration REAL NOT NULL,
                    thumbnail_url TEXT,
                    rating TEXT NOT NULL DEFAULT 'none',
                    track_no INTEGER,
                    disc_no INTEGER,
                    mtime REAL NOT NULL,
                    file_size INTEGER NOT NULL DEFAULT 0
                )
                """)
            try db.execute(sql: """
                CREATE INDEX local_tracks_title
                ON local_tracks (title COLLATE NOCASE)
                """)

            // Play history. `track_id` holds the Track.id (`LOCAL:<path>` for
            // local files); `song_json` is the encoded `Track`.
            try db.execute(sql: """
                CREATE TABLE plays (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    track_id TEXT NOT NULL,
                    played_at INTEGER NOT NULL,
                    song_json TEXT NOT NULL
                )
                """)
            try db.execute(sql: """
                CREATE INDEX plays_played_at
                ON plays (played_at)
                """)

            // Device playlists.
            try db.execute(sql: """
                CREATE TABLE local_playlists (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                )
                """)

            // Ordered device-playlist members. `song_json` is the encoded
            // `Track` snapshot.
            try db.execute(sql: """
                CREATE TABLE local_playlist_tracks (
                    playlist_id TEXT NOT NULL,
                    track_id TEXT NOT NULL,
                    position INTEGER NOT NULL,
                    song_json TEXT NOT NULL,
                    PRIMARY KEY (playlist_id, track_id)
                )
                """)
            try db.execute(sql: """
                CREATE INDEX local_playlist_tracks_position
                ON local_playlist_tracks (playlist_id, position)
                """)
        }

        migrator.registerMigration("v2") { db in
            // Lyrics cache. `track_id` is `"m2:" + Track.id` (the matcher
            // version prefix); `lyrics_json` is the encoded `Lyrics` document,
            // or NULL for a negative (not found) lookup. Positive rows never
            // expire; negative rows expire after 24 hours. Written by
            // `LyricsService`.
            try db.execute(sql: """
                CREATE TABLE lyrics_cache (
                    track_id TEXT PRIMARY KEY,
                    lyrics_json TEXT,
                    fetched_at INTEGER NOT NULL
                )
                """)
        }

        migrator.registerMigration("v3") { db in
            // Completed offline downloads. `track_json` is the full encoded
            // `Track`; `file_path` is relative to `LocalPaths.downloadsRoot`
            // (files are named `<uuid>.<ext>`); `created_at` is unix seconds.
            // Only finished files are recorded: in-flight staging files live
            // under `Downloads/.staging/` and are never persisted.
            try db.execute(sql: """
                CREATE TABLE downloads (
                    track_id TEXT PRIMARY KEY,
                    track_json TEXT NOT NULL,
                    file_path TEXT NOT NULL,
                    file_size INTEGER NOT NULL DEFAULT 0,
                    codec TEXT,
                    created_at INTEGER NOT NULL
                )
                """)
            try db.execute(sql: """
                CREATE INDEX downloads_created_at
                ON downloads(created_at)
                """)
        }

        migrator.registerMigration("v4") { db in
            // Heard milliseconds accrued while playing onto the newest play
            // row of a track (pass 8). Legacy rows default to 0; recap falls
            // back to the track's known duration then. Very old or synthetic
            // databases may not carry `plays` yet, so only alter when present.
            if try db.tableExists("plays") {
                try db.execute(sql: "ALTER TABLE plays ADD COLUMN listened_ms INTEGER NOT NULL DEFAULT 0")
            }
        }

        return migrator
    }
}
