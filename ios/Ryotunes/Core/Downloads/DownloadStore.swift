import Foundation
import GRDB

/// Completed offline downloads backed by the `downloads` table.
///
/// Each row stores the full `Track` as JSON (`track_json`), the file's POSIX
/// path relative to `downloadsRoot`, its byte size, the stream codec and the
/// completion timestamp (unix seconds). Only finished files are recorded:
/// in-flight staging files live under `downloadsRoot/.staging/` and are owned
/// by `DownloadManager`.
///
/// `DownloadStore` is `Sendable` (it only holds the GRDB wrapper and a root
/// URL), so `localFileURL(for:)` can be captured in the playback resolver's
/// `@Sendable` closures.
final class DownloadStore: Sendable {

    private let db: AppDatabase
    private let downloadsRoot: URL

    init(db: AppDatabase, downloadsRoot: URL = LocalPaths.downloadsRoot) {
        self.db = db
        self.downloadsRoot = downloadsRoot
    }

    // MARK: - Queries

    /// Every completed download, newest first (`created_at DESC`, tie-broken
    /// by `track_id`). Rows whose `track_json` no longer decodes are skipped.
    func all() -> [DownloadedTrack] {
        do {
            return try db.dbQueue.read { database in
                let rows = try Row.fetchAll(database, sql: """
                    SELECT track_id, track_json, file_path, file_size, codec, created_at
                    FROM downloads
                    ORDER BY created_at DESC, track_id ASC
                    """)
                let decoder = JSONDecoder()
                var out: [DownloadedTrack] = []
                out.reserveCapacity(rows.count)
                for row in rows {
                    if let item = Self.decode(row: row, decoder: decoder) {
                        out.append(item)
                    }
                }
                return out
            }
        } catch {
            return []
        }
    }

    /// One download record by track id, or `nil` when missing, corrupt, or on
    /// a database error.
    func record(for trackID: String) -> DownloadedTrack? {
        do {
            return try db.dbQueue.read { database in
                guard let row = try Row.fetchOne(
                    database,
                    sql: """
                        SELECT track_id, track_json, file_path, file_size, codec, created_at
                        FROM downloads
                        WHERE track_id = ?
                        """,
                    arguments: [trackID]
                ) else {
                    return nil
                }
                return Self.decode(row: row, decoder: JSONDecoder())
            }
        } catch {
            return nil
        }
    }

    /// Resolves the downloaded file for `track` to an existing URL inside
    /// `downloadsRoot`. Returns `nil` when the track has no download record,
    /// the stored path escapes `downloadsRoot`, or the file is missing.
    func localFileURL(for track: Track) -> URL? {
        guard let record = record(for: track.id) else { return nil }
        guard let url = LocalPaths.resolve(relativePath: record.filePath, under: downloadsRoot) else {
            return nil
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Total bytes of all completed downloads (0 when empty or on error).
    func totalSize() -> Int64 {
        do {
            return try db.dbQueue.read { database in
                let total = try Int64.fetchOne(
                    database,
                    sql: "SELECT COALESCE(SUM(file_size), 0) FROM downloads"
                )
                return total ?? 0
            }
        } catch {
            return 0
        }
    }

    // MARK: - Mutations

    /// Inserts or replaces the download row for `track`.
    func save(
        track: Track,
        relativePath: String,
        fileSize: Int64,
        codec: String?,
        createdAt: Date = Date()
    ) throws {
        let data = try JSONEncoder().encode(track)
        let trackJSON = String(decoding: data, as: UTF8.self)
        let createdAtUnix = Int64(createdAt.timeIntervalSince1970)
        try db.dbQueue.write { database in
            try database.execute(
                sql: """
                    INSERT INTO downloads (track_id, track_json, file_path, file_size, codec, created_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(track_id) DO UPDATE SET
                        track_json = excluded.track_json,
                        file_path = excluded.file_path,
                        file_size = excluded.file_size,
                        codec = excluded.codec,
                        created_at = excluded.created_at
                    """,
                arguments: [track.id, trackJSON, relativePath, fileSize, codec, createdAtUnix]
            )
        }
    }

    /// Removes one download row. Deleting a missing id is a no-op.
    func delete(trackID: String) throws {
        try db.dbQueue.write { database in
            try database.execute(
                sql: "DELETE FROM downloads WHERE track_id = ?",
                arguments: [trackID]
            )
        }
    }

    /// Removes every download row. Files on disk are managed by
    /// `DownloadManager.removeAll()`.
    func deleteAll() throws {
        try db.dbQueue.write { database in
            try database.execute(sql: "DELETE FROM downloads")
        }
    }

    // MARK: - Helpers

    private static func decode(row: Row, decoder: JSONDecoder) -> DownloadedTrack? {
        let trackJSON: String = row["track_json"]
        let filePath: String = row["file_path"]
        let fileSize: Int64 = row["file_size"]
        let codec: String? = row["codec"]
        let createdAt: Int64 = row["created_at"]
        guard let data = trackJSON.data(using: .utf8),
              let track = try? decoder.decode(Track.self, from: data) else {
            return nil
        }
        return DownloadedTrack(
            track: track,
            filePath: filePath,
            fileSize: fileSize,
            codec: codec,
            createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt))
        )
    }
}
