import Foundation
import GRDB

/// One on-device playlist row (`local_playlists`) with its member count.
struct DevicePlaylist: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    let createdAt: Date
    var updatedAt: Date
    var trackCount: Int
}

/// Errors thrown by `PlaylistStore` mutations.
enum PlaylistStoreError: Error, LocalizedError, Equatable, Sendable {
    case emptyTitle
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .emptyTitle:
            return "Playlist title must not be empty."
        case .encodingFailed:
            return "Could not save the track."
        }
    }
}

/// On-device playlists backed by `local_playlists` and
/// `local_playlist_tracks` (Go reference: `internal/store/local.go`,
/// `internal/store/playlists.go`).
///
/// Track members store a full `Track` snapshot (`song_json`) ordered by
/// `position` (0..n-1, kept contiguous by `remove` and `reorder`). Every
/// mutation that changes membership, order or title touches `updated_at`.
/// Timestamps are stored as unix seconds.
final class PlaylistStore: Sendable {

    static let idPrefix = "RYOTUNES_LOCAL_PLAYLIST:"
    static let maxTitleLength = 150
    private static let randomSuffixLength = 24

    private let db: AppDatabase

    init(db: AppDatabase) {
        self.db = db
    }

    // MARK: - Playlists

    /// Device playlists ordered by most recent update, then title
    /// (case-insensitive).
    func playlists() -> [DevicePlaylist] {
        do {
            return try db.dbQueue.read { database in
                let rows = try Row.fetchAll(database, sql: """
                    SELECT p.id, p.title, p.created_at, p.updated_at,
                           COUNT(t.track_id) AS track_count
                    FROM local_playlists p
                    LEFT JOIN local_playlist_tracks t ON t.playlist_id = p.id
                    GROUP BY p.id, p.title, p.created_at, p.updated_at
                    ORDER BY p.updated_at DESC, p.title COLLATE NOCASE ASC
                    """)
                return rows.map { row in
                    let id: String = row["id"]
                    let title: String = row["title"]
                    let createdAt: Int64 = row["created_at"]
                    let updatedAt: Int64 = row["updated_at"]
                    let trackCount: Int = row["track_count"]
                    return DevicePlaylist(
                        id: id,
                        title: title,
                        createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt)),
                        updatedAt: Date(timeIntervalSince1970: TimeInterval(updatedAt)),
                        trackCount: trackCount
                    )
                }
            }
        } catch {
            return []
        }
    }

    /// Creates a playlist with a randomized id
    /// (`"RYOTUNES_LOCAL_PLAYLIST:"` + 24 lowercase hex chars). The title is
    /// trimmed and limited to 150 characters; an empty title throws
    /// `PlaylistStoreError.emptyTitle`.
    @discardableResult
    func create(title: String) throws -> DevicePlaylist {
        let normalized = try Self.normalizedTitle(title)
        let now = Self.nowUnix()
        let id = Self.idPrefix + Self.randomHex(length: Self.randomSuffixLength)
        let timestamp = Date(timeIntervalSince1970: TimeInterval(now))
        let playlist = DevicePlaylist(
            id: id,
            title: normalized,
            createdAt: timestamp,
            updatedAt: timestamp,
            trackCount: 0
        )
        try db.dbQueue.write { database in
            try database.execute(
                sql: "INSERT INTO local_playlists (id, title, created_at, updated_at) VALUES (?, ?, ?, ?)",
                arguments: [id, normalized, now, now]
            )
        }
        return playlist
    }

    /// Renames a playlist and touches `updated_at`. The title is trimmed and
    /// limited to 150 characters; an empty title throws
    /// `PlaylistStoreError.emptyTitle`.
    func rename(id: String, title: String) throws {
        let normalized = try Self.normalizedTitle(title)
        let now = Self.nowUnix()
        try db.dbQueue.write { database in
            try database.execute(
                sql: "UPDATE local_playlists SET title = ?, updated_at = ? WHERE id = ?",
                arguments: [normalized, now, id]
            )
        }
    }

    /// Deletes a playlist and all of its member rows. Deleting a missing id
    /// is a no-op.
    func delete(id: String) throws {
        try db.dbQueue.write { database in
            try database.execute(
                sql: "DELETE FROM local_playlist_tracks WHERE playlist_id = ?",
                arguments: [id]
            )
            try database.execute(
                sql: "DELETE FROM local_playlists WHERE id = ?",
                arguments: [id]
            )
        }
    }

    // MARK: - Tracks

    /// Members in playlist order, decoding each `song_json` snapshot.
    func tracks(in id: String) -> [Track] {
        do {
            return try db.dbQueue.read { database in
                let rows = try Row.fetchAll(
                    database,
                    sql: "SELECT song_json FROM local_playlist_tracks WHERE playlist_id = ? ORDER BY position ASC",
                    arguments: [id]
                )
                let decoder = JSONDecoder()
                var out: [Track] = []
                out.reserveCapacity(rows.count)
                for row in rows {
                    let songJSON: String = row["song_json"]
                    guard let data = songJSON.data(using: .utf8),
                          let track = try? decoder.decode(Track.self, from: data) else {
                        continue
                    }
                    out.append(track)
                }
                return out
            }
        } catch {
            return []
        }
    }

    /// Appends `track` unless the playlist already holds it (`INSERT OR
    /// IGNORE` on the `(playlist_id, track_id)` primary key), then touches
    /// `updated_at` when a row was actually added.
    func add(_ track: Track, to id: String) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(track)
        } catch {
            throw PlaylistStoreError.encodingFailed
        }
        let songJSON = String(decoding: data, as: UTF8.self)
        let now = Self.nowUnix()
        try db.dbQueue.write { database in
            try database.execute(
                sql: """
                    INSERT OR IGNORE INTO local_playlist_tracks (playlist_id, track_id, position, song_json)
                    VALUES (?, ?, COALESCE((SELECT MAX(position) + 1 FROM local_playlist_tracks WHERE playlist_id = ?), 0), ?)
                    """,
                arguments: [id, track.id, id, songJSON]
            )
            if database.changesCount > 0 {
                try database.execute(
                    sql: "UPDATE local_playlists SET updated_at = ? WHERE id = ?",
                    arguments: [now, id]
                )
            }
        }
    }

    /// Removes one member, compacts the remaining positions to 0..n-1 and
    /// touches `updated_at`. Removing a track that is not in the playlist is
    /// a no-op apart from the timestamp.
    func remove(trackID: String, from id: String) throws {
        let now = Self.nowUnix()
        try db.dbQueue.write { database in
            try database.execute(
                sql: "DELETE FROM local_playlist_tracks WHERE playlist_id = ? AND track_id = ?",
                arguments: [id, trackID]
            )
            try Self.rewritePositions(in: id, database: database)
            try database.execute(
                sql: "UPDATE local_playlists SET updated_at = ? WHERE id = ?",
                arguments: [now, id]
            )
        }
    }

    /// Moves the member at `from` to `to`, rewriting positions 0..n-1 in one
    /// transaction and touching `updated_at`. An out-of-range destination
    /// clamps to the last position; an out-of-range source is a no-op.
    func reorder(id: String, from: Int, to: Int) throws {
        let now = Self.nowUnix()
        try db.dbQueue.write { database in
            var trackIDs = try String.fetchAll(
                database,
                sql: "SELECT track_id FROM local_playlist_tracks WHERE playlist_id = ? ORDER BY position ASC, rowid ASC",
                arguments: [id]
            )
            guard trackIDs.indices.contains(from) else { return }
            let target = min(max(to, 0), trackIDs.count - 1)
            let moved = trackIDs.remove(at: from)
            trackIDs.insert(moved, at: target)
            for (position, trackID) in trackIDs.enumerated() {
                try database.execute(
                    sql: "UPDATE local_playlist_tracks SET position = ? WHERE playlist_id = ? AND track_id = ?",
                    arguments: [position, id, trackID]
                )
            }
            try database.execute(
                sql: "UPDATE local_playlists SET updated_at = ? WHERE id = ?",
                arguments: [now, id]
            )
        }
    }

    // MARK: - Helpers

    private static func nowUnix() -> Int64 {
        Int64(Date().timeIntervalSince1970)
    }

    /// Trims, rejects empty titles, and caps the length at
    /// `maxTitleLength` characters.
    private static func normalizedTitle(_ title: String) throws -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PlaylistStoreError.emptyTitle }
        return String(trimmed.prefix(maxTitleLength))
    }

    /// `length` lowercase hex characters derived from a random UUID
    /// (12 random bytes for the 24-character playlist suffix).
    private static func randomHex(length: Int) -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return String(hex.prefix(length))
    }

    /// Rewrites `position` to 0..n-1 following the current order.
    private static func rewritePositions(in playlistID: String, database: Database) throws {
        let trackIDs = try String.fetchAll(
            database,
            sql: "SELECT track_id FROM local_playlist_tracks WHERE playlist_id = ? ORDER BY position ASC, rowid ASC",
            arguments: [playlistID]
        )
        for (position, trackID) in trackIDs.enumerated() {
            try database.execute(
                sql: "UPDATE local_playlist_tracks SET position = ? WHERE playlist_id = ? AND track_id = ?",
                arguments: [position, playlistID, trackID]
            )
        }
    }
}
