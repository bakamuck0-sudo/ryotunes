import Foundation
import GRDB

/// Local play history backed by the `plays` table.
///
/// Each row stores the track id, the play timestamp (unix seconds) and the
/// full `Track` encoded as JSON (`song_json`), so history stays readable even
/// if a provider track later disappears. Radio streams and empty ids have no
/// stable song identity and are never recorded. Every write prunes rows older
/// than 30 days (Go reference: `internal/store/plays.go`).
final class HistoryStore: Sendable {

    /// Smart playlist ids (see ios/ARCHITECTURE.md, pass 6).
    static let onRepeatPlaylistID = "RYOTUNES_ON_REPEAT"
    static let recentlyPlayedPlaylistID = "RYOTUNES_RECENTLY_PLAYED"
    static let rediscoverPlaylistID = "RYOTUNES_REDISCOVER"

    /// Play history retention: 30 days.
    private static let retentionInterval: TimeInterval = 30 * 86_400
    private static let radioIDPrefix = "RYOTUNES_RADIO:"
    private static let dayInterval: TimeInterval = 86_400
    private static let smartPlaylistLimit = 100

    private let db: AppDatabase

    init(db: AppDatabase) {
        self.db = db
    }

    // MARK: - Recording

    /// Appends one eligible play (`plays` row) and prunes rows older than 30
    /// days. Empty ids and radio stations are skipped.
    func record(_ track: Track) {
        guard Self.isPlayEligible(track) else { return }
        guard let data = try? JSONEncoder().encode(track),
              let songJSON = String(data: data, encoding: .utf8) else { return }
        let now = Date()
        let playedAt = Int64(now.timeIntervalSince1970)
        let cutoff = Int64(now.addingTimeInterval(-Self.retentionInterval).timeIntervalSince1970)
        try? db.dbQueue.write { database in
            try database.execute(
                sql: "INSERT INTO plays (track_id, played_at, song_json) VALUES (?, ?, ?)",
                arguments: [track.id, playedAt, songJSON]
            )
            try database.execute(
                sql: "DELETE FROM plays WHERE played_at < ?",
                arguments: [cutoff]
            )
        }
    }

    /// Removes every recorded play.
    func clear() {
        try? db.dbQueue.write { database in
            try database.execute(sql: "DELETE FROM plays")
        }
    }

    // MARK: - Queries

    /// Distinct tracks played at or after `since`, newest first. Each track
    /// appears once, carrying the metadata from its latest play. A
    /// non-positive `limit` returns every distinct track.
    func recentUnique(since: Date, limit: Int) -> [Track] {
        let rows = readPlayRows(
            sql: """
                SELECT track_id, song_json, played_at
                FROM plays
                WHERE played_at >= ?
                ORDER BY played_at DESC, id DESC
                """,
            arguments: [Int64(since.timeIntervalSince1970)]
        )
        var seen = Set<String>()
        var out: [Track] = []
        for row in rows {
            guard seen.insert(row.trackID).inserted else { continue }
            out.append(row.track)
            if limit > 0, out.count >= limit { break }
        }
        return out
    }

    /// Tracks played at or after `since`, ranked by play count (descending)
    /// and then by latest play (descending). Each track carries the metadata
    /// from its latest play. A non-positive `limit` returns every track.
    func topPlays(since: Date, limit: Int) -> [Track] {
        let rows = readPlayRows(
            sql: """
                SELECT track_id, song_json, played_at
                FROM plays
                WHERE played_at >= ?
                ORDER BY played_at ASC, id ASC
                """,
            arguments: [Int64(since.timeIntervalSince1970)]
        )

        struct Aggregate {
            var count: Int
            var latest: Int64
            var track: Track
        }

        var byID: [String: Aggregate] = [:]
        for row in rows {
            if var aggregate = byID[row.trackID] {
                aggregate.count += 1
                // Rows are ordered oldest first, so a later row at the same
                // second (higher id) still wins the "latest" metadata.
                if row.playedAt >= aggregate.latest {
                    aggregate.latest = row.playedAt
                    aggregate.track = row.track
                }
                byID[row.trackID] = aggregate
            } else {
                byID[row.trackID] = Aggregate(count: 1, latest: row.playedAt, track: row.track)
            }
        }

        let ranked = byID.values.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            if lhs.latest != rhs.latest { return lhs.latest > rhs.latest }
            return lhs.track.id < rhs.track.id
        }
        let capped = limit > 0 ? Array(ranked.prefix(limit)) : ranked
        return capped.map(\.track)
    }

    /// Distinct tracks whose latest play falls inside the window
    /// `olderThan...newerThan` (inclusive, matching the Go store), oldest
    /// latest-play first. A non-positive `limit` returns every track.
    func rediscover(olderThan: Date, newerThan: Date, limit: Int) -> [Track] {
        let rows = readPlayRows(
            sql: "SELECT track_id, song_json, played_at FROM plays ORDER BY played_at ASC, id ASC",
            arguments: []
        )

        // Rows arrive oldest first, so the last row seen per track is its
        // latest play (higher id wins on identical timestamps).
        var latest: [String: PlayRow] = [:]
        for row in rows {
            latest[row.trackID] = row
        }

        let olderUnix = Int64(olderThan.timeIntervalSince1970)
        let newerUnix = Int64(newerThan.timeIntervalSince1970)
        let window = latest.values
            .filter { $0.playedAt >= olderUnix && $0.playedAt <= newerUnix }
            .sorted { lhs, rhs in
                if lhs.playedAt != rhs.playedAt { return lhs.playedAt < rhs.playedAt }
                return lhs.trackID < rhs.trackID
            }
        let capped = limit > 0 ? Array(window.prefix(limit)) : window
        return capped.map(\.track)
    }

    /// Resolves one of the three smart playlist ids using the contract windows
    /// (On Repeat: top 30 days; Recently Played: unique 7 days; Rediscover:
    /// latest play 7–14 days ago). Unknown ids return `nil`.
    func tracks(forSmartID id: String, now: Date = Date()) -> [Track]? {
        switch id {
        case Self.onRepeatPlaylistID:
            return topPlays(
                since: now.addingTimeInterval(-30 * Self.dayInterval),
                limit: Self.smartPlaylistLimit
            )
        case Self.recentlyPlayedPlaylistID:
            return recentUnique(
                since: now.addingTimeInterval(-7 * Self.dayInterval),
                limit: Self.smartPlaylistLimit
            )
        case Self.rediscoverPlaylistID:
            return rediscover(
                olderThan: now.addingTimeInterval(-14 * Self.dayInterval),
                newerThan: now.addingTimeInterval(-7 * Self.dayInterval),
                limit: Self.smartPlaylistLimit
            )
        default:
            return nil
        }
    }

    // MARK: - Helpers

    private struct PlayRow {
        let trackID: String
        let track: Track
        let playedAt: Int64
    }

    /// True when a track has a stable identity worth recording: non-empty id
    /// and not a radio stream (`RYOTUNES_RADIO:` prefix or `.radio` source).
    private static func isPlayEligible(_ track: Track) -> Bool {
        guard !track.id.isEmpty else { return false }
        if track.source == .radio { return false }
        return !track.id.hasPrefix(radioIDPrefix)
    }

    /// Reads play rows in the order requested by `sql`, skipping rows whose
    /// `song_json` no longer decodes. Read failures degrade to an empty list.
    private func readPlayRows(sql: String, arguments: StatementArguments) -> [PlayRow] {
        do {
            return try db.dbQueue.read { database in
                let rows = try Row.fetchAll(database, sql: sql, arguments: arguments)
                let decoder = JSONDecoder()
                var result: [PlayRow] = []
                result.reserveCapacity(rows.count)
                for row in rows {
                    let trackID: String = row["track_id"]
                    let songJSON: String = row["song_json"]
                    let playedAt: Int64 = row["played_at"]
                    guard let data = songJSON.data(using: .utf8),
                          let track = try? decoder.decode(Track.self, from: data) else {
                        continue
                    }
                    result.append(PlayRow(trackID: trackID, track: track, playedAt: playedAt))
                }
                return result
            }
        } catch {
            return []
        }
    }
}
