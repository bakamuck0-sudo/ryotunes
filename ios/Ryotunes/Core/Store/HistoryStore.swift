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
    private static let maxListeningDays = 30
    private static let listeningStatsWindow: TimeInterval = 7 * 86_400
    private static let recapMinMs: Int64 = 5 * 60_000
    private static let recapHoursMinMs: Int64 = 20 * 60_000
    private static let recapTopSongs = 10
    private static let recapTopArtists = 5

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

    /// Accrues heard milliseconds onto the newest ledger row of a track
    /// (Go `AddListenMs`). Ignores non-positive durations, empty ids and
    /// radio ids.
    func addListenMs(trackID: String, ms: Int) {
        guard ms > 0, !trackID.isEmpty, !trackID.hasPrefix(Self.radioIDPrefix) else { return }
        try? db.dbQueue.write { database in
            try database.execute(
                sql: """
                    UPDATE plays
                    SET listened_ms = listened_ms + ?
                    WHERE id = (
                        SELECT id FROM plays
                        WHERE track_id = ?
                        ORDER BY played_at DESC, id DESC
                        LIMIT 1
                    )
                    """,
                arguments: [Int64(ms), trackID]
            )
        }
    }

    // MARK: - Queries

    /// Number of recorded plays for `trackID` at or after `since` (unix
    /// seconds). Empty ids and read failures return 0.
    func playCount(trackID: String, since: Date) -> Int {
        guard !trackID.isEmpty else { return 0 }
        do {
            return try db.dbQueue.read { database in
                try Int.fetchOne(
                    database,
                    sql: "SELECT COUNT(*) FROM plays WHERE track_id = ? AND played_at >= ?",
                    arguments: [trackID, Int64(since.timeIntervalSince1970)]
                ) ?? 0
            }
        } catch {
            return 0
        }
    }

    /// Distinct tracks played at or after `since`, newest first. Each track
    /// appears once, carrying the metadata from its latest play. A
    /// non-positive `limit` returns every distinct track.
    func recentUnique(since: Date, limit: Int) -> [Track] {
        let rows = readPlayRows(
            sql: """
                SELECT track_id, song_json, played_at, listened_ms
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
                SELECT track_id, song_json, played_at, listened_ms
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
            sql: "SELECT track_id, song_json, played_at, listened_ms FROM plays ORDER BY played_at ASC, id ASC",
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

    // MARK: - Insights and recap (pass 8)

    /// Plays and known listening time per local calendar day, oldest first
    /// and ending today; `days` is clamped to 1...30. Days without plays are
    /// present with zeros (Go `ListeningDays`).
    func listeningDays(days: Int = 14, now: Date = Date()) -> ListeningDays {
        let calendar = Calendar.current
        let count = max(1, min(days, Self.maxListeningDays))
        let formatter = Self.makeDayFormatter()
        let today = calendar.startOfDay(for: now)
        guard let first = calendar.date(byAdding: .day, value: -(count - 1), to: today) else {
            return ListeningDays(days: [])
        }

        var dates: [String] = []
        dates.reserveCapacity(count)
        var index: [String: Int] = [:]
        for offset in 0..<count {
            let day = calendar.date(byAdding: .day, value: offset, to: first) ?? first
            let date = formatter.string(from: day)
            index[date] = offset
            dates.append(date)
        }

        var plays = [Int](repeating: 0, count: count)
        var seconds = [Int64](repeating: 0, count: count)
        let rows = readPlayRows(
            sql: """
                SELECT track_id, song_json, played_at, listened_ms
                FROM plays
                WHERE played_at >= ? AND played_at <= ?
                """,
            arguments: [
                Int64(first.timeIntervalSince1970),
                Int64(now.timeIntervalSince1970)
            ]
        )
        for row in rows {
            let date = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(row.playedAt)))
            guard let slot = index[date] else { continue }
            plays[slot] += 1
            seconds[slot] += Self.knownDurationSeconds(row.track)
        }

        let result = (0..<count).map { offset in
            DailyListening(
                date: dates[offset],
                plays: plays[offset],
                knownDurationSeconds: seconds[offset]
            )
        }
        return ListeningDays(days: result)
    }

    /// Trailing 7×24 h listening summary (Go `ListeningStats`): plays, known
    /// duration, top 8 artists by play count and top 8 tracks by play count.
    func listeningStats(now: Date = Date()) -> ListeningStats {
        let since = now.addingTimeInterval(-Self.listeningStatsWindow)
        let rows = readPlayRows(
            sql: """
                SELECT track_id, song_json, played_at, listened_ms
                FROM plays
                WHERE played_at >= ? AND played_at <= ?
                ORDER BY played_at ASC, id ASC
                """,
            arguments: [
                Int64(since.timeIntervalSince1970),
                Int64(now.timeIntervalSince1970)
            ]
        )

        struct TrackAggregate {
            var title: String
            var artists: String
            var plays: Int
        }

        var artistCounts: [String: Int] = [:]
        var trackAggregates: [String: TrackAggregate] = [:]
        var knownDuration: Int64 = 0
        for row in rows {
            let artists = row.track.artists.joined(separator: ", ")
            artistCounts[artists, default: 0] += 1
            knownDuration += Self.knownDurationSeconds(row.track)
            if var aggregate = trackAggregates[row.trackID] {
                aggregate.title = row.track.title
                aggregate.artists = artists
                aggregate.plays += 1
                trackAggregates[row.trackID] = aggregate
            } else {
                trackAggregates[row.trackID] = TrackAggregate(
                    title: row.track.title,
                    artists: artists,
                    plays: 1
                )
            }
        }

        let topArtists = Array(
            artistCounts
                .map { ArtistPlayCount(name: $0.key, plays: $0.value) }
                .sorted { lhs, rhs in
                    if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                    return lhs.name < rhs.name
                }
                .prefix(8)
        )
        let topTracks = Array(
            trackAggregates
                .map { (id: $0.key, aggregate: $0.value) }
                .sorted { lhs, rhs in
                    if lhs.aggregate.plays != rhs.aggregate.plays {
                        return lhs.aggregate.plays > rhs.aggregate.plays
                    }
                    if lhs.aggregate.title != rhs.aggregate.title {
                        return lhs.aggregate.title < rhs.aggregate.title
                    }
                    return lhs.id < rhs.id
                }
                .prefix(8)
                .map { entry in
                    TrackPlayCount(
                        title: entry.aggregate.title,
                        artists: entry.aggregate.artists,
                        plays: entry.aggregate.plays
                    )
                }
        )

        return ListeningStats(
            plays: rows.count,
            knownDurationSeconds: knownDuration,
            topArtists: topArtists,
            topTracks: topTracks
        )
    }

    /// The last seven local calendar days from the play ledger (Go
    /// `WeekRecap`): time heard, starts, day bars, previous week, top songs
    /// and artists, first-heard songs and the hour-of-day histogram.
    func weekRecap(now: Date = Date()) -> WeekRecap {
        let calendar = Calendar.current
        let formatter = Self.makeDayFormatter()
        let midnight = calendar.startOfDay(for: now)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: midnight) ?? midnight
        let prevStart = calendar.date(byAdding: .day, value: -7, to: weekStart) ?? weekStart
        let weekStartUnix = Int64(weekStart.timeIntervalSince1970)
        let prevStartUnix = Int64(prevStart.timeIntervalSince1970)
        let firstDate = formatter.string(from: weekStart)
        let lastDate = formatter.string(from: midnight)

        struct RecapPlay {
            let trackID: String
            let playedAt: Int64
            let songJSON: String
            let listenedMs: Int64
        }
        struct SongAggregate {
            let track: Track
            var ms: Int64
            var plays: Int
        }
        struct ArtistAggregate {
            let name: String
            let artistID: String?
            var ms: Int64
            var plays: Int
            var songs: Int
        }

        let countedSince: Int64 = (try? db.dbQueue.read { database in
            try (Int64.fetchOne(database, sql: "SELECT MIN(played_at) FROM plays") ?? 0)
        }) ?? 0

        let rawRows: [RecapPlay] = (try? db.dbQueue.read { database -> [RecapPlay] in
            let rows = try Row.fetchAll(
                database,
                sql: """
                    SELECT track_id, played_at, song_json, listened_ms
                    FROM plays
                    WHERE played_at >= ?
                    ORDER BY id ASC
                    """,
                arguments: [prevStartUnix]
            )
            return rows.map { row in
                let trackID: String = row["track_id"]
                let playedAt: Int64 = row["played_at"]
                let songJSON: String = row["song_json"]
                let listenedMs: Int64 = row["listened_ms"]
                return RecapPlay(
                    trackID: trackID,
                    playedAt: playedAt,
                    songJSON: songJSON,
                    listenedMs: listenedMs
                )
            }
        }) ?? []

        let decoder = JSONDecoder()
        var days = [Int64](repeating: 0, count: 7)
        var hours = [Int64](repeating: 0, count: 24)
        var previousMs: Int64 = -1
        var totalMs: Int64 = 0
        var plays = 0
        var songs: [String: SongAggregate] = [:]
        var artists: [String: ArtistAggregate] = [:]

        for play in rawRows {
            let decoded = try? decoder.decode(Track.self, from: Data(play.songJSON.utf8))
            var ms = play.listenedMs
            if ms == 0, let track = decoded {
                // Rows written before the second counter carry no listened_ms:
                // count the known duration instead.
                ms = Self.fallbackListenMs(track)
            }
            if play.playedAt < weekStartUnix {
                if previousMs < 0 { previousMs = 0 }
                previousMs += ms
                continue
            }
            plays += 1
            totalMs += ms
            let when = Date(timeIntervalSince1970: TimeInterval(play.playedAt))
            let day = Int(when.timeIntervalSince(weekStart) / Self.dayInterval)
            if day >= 0 && day < 7 {
                days[day] += ms
            }
            let hour = calendar.component(.hour, from: when)
            if hour >= 0 && hour < 24 {
                hours[hour] += ms
            }
            if var aggregate = songs[play.trackID] {
                aggregate.ms += ms
                aggregate.plays += 1
                songs[play.trackID] = aggregate
            } else if let track = decoded {
                songs[play.trackID] = SongAggregate(track: track, ms: ms, plays: 1)
            }
        }

        var songCount = 0
        var artistCount = 0
        var newSongs = 0
        var recapSongs: [RecapTrack] = []
        for key in songs.keys.sorted() {
            guard let aggregate = songs[key], aggregate.ms > 0 else { continue }
            songCount += 1
            recapSongs.append(RecapTrack(
                track: aggregate.track,
                ms: aggregate.ms,
                plays: aggregate.plays,
                new: false
            ))
            let artistID: String? = {
                guard let id = aggregate.track.artistID, !id.isEmpty else { return nil }
                return id
            }()
            let artistsName = aggregate.track.artists.joined(separator: ", ")
            let artistKey = artistID ?? artistsName
            if var artist = artists[artistKey] {
                artist.ms += aggregate.ms
                artist.plays += aggregate.plays
                artist.songs += 1
                artists[artistKey] = artist
            } else {
                artists[artistKey] = ArtistAggregate(
                    name: artistsName,
                    artistID: artistID,
                    ms: aggregate.ms,
                    plays: aggregate.plays,
                    songs: 1
                )
            }
        }

        let historyBefore = countedSince > 0 && countedSince < weekStartUnix
        if historyBefore {
            let firstHeard = firstHeardByTrack()
            for index in recapSongs.indices {
                if let at = firstHeard[recapSongs[index].track.id], at >= weekStartUnix {
                    let song = recapSongs[index]
                    recapSongs[index] = RecapTrack(
                        track: song.track,
                        ms: song.ms,
                        plays: song.plays,
                        new: true
                    )
                    newSongs += 1
                }
            }
        }

        var recapArtists: [RecapArtist] = []
        for key in artists.keys.sorted() {
            guard let artist = artists[key] else { continue }
            artistCount += 1
            recapArtists.append(RecapArtist(
                name: artist.name,
                artistID: artist.artistID,
                ms: artist.ms,
                plays: artist.plays,
                songs: artist.songs
            ))
        }

        recapSongs.sort { lhs, rhs in
            if lhs.ms != rhs.ms { return lhs.ms > rhs.ms }
            if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
            return lhs.track.id < rhs.track.id
        }
        recapArtists.sort { lhs, rhs in
            if lhs.ms != rhs.ms { return lhs.ms > rhs.ms }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return (lhs.artistID ?? "") < (rhs.artistID ?? "")
        }
        if recapSongs.count > Self.recapTopSongs {
            recapSongs = Array(recapSongs.prefix(Self.recapTopSongs))
        }
        if recapArtists.count > Self.recapTopArtists {
            recapArtists = Array(recapArtists.prefix(Self.recapTopArtists))
        }

        var busiestDay = 0
        for day in 1..<7 where days[day] > days[busiestDay] {
            busiestDay = day
        }

        var recapHours = hours
        var peakHour = -1
        if totalMs >= Self.recapHoursMinMs {
            var peak = 0
            for hour in 1..<24 where hours[hour] > hours[peak] {
                peak = hour
            }
            peakHour = peak
        } else {
            recapHours = []
        }

        return WeekRecap(
            have: totalMs >= Self.recapMinMs,
            firstDate: firstDate,
            lastDate: lastDate,
            totalMs: totalMs,
            plays: plays,
            days: days,
            previousMs: previousMs,
            songs: recapSongs,
            songCount: songCount,
            artists: recapArtists,
            artistCount: artistCount,
            newSongs: newSongs,
            hours: recapHours,
            peakHour: peakHour,
            busiestDay: busiestDay
        )
    }

    // MARK: - Helpers

    private struct PlayRow {
        let trackID: String
        let track: Track
        let playedAt: Int64
        let listenedMs: Int64
    }

    private static func makeDayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = Calendar.current.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private static func knownDurationSeconds(_ track: Track) -> Int64 {
        guard track.duration.isFinite else { return 0 }
        return Int64(track.duration.rounded())
    }

    private static func fallbackListenMs(_ track: Track) -> Int64 {
        guard track.duration.isFinite else { return 0 }
        return Int64(track.duration * 1000)
    }

    /// Earliest play per track id (Go `firstHeard`).
    private func firstHeardByTrack() -> [String: Int64] {
        do {
            return try db.dbQueue.read { database in
                let rows = try Row.fetchAll(
                    database,
                    sql: "SELECT track_id, MIN(played_at) AS first_at FROM plays GROUP BY track_id",
                    arguments: []
                )
                var result: [String: Int64] = [:]
                for row in rows {
                    let trackID: String = row["track_id"]
                    let at: Int64 = row["first_at"]
                    result[trackID] = at
                }
                return result
            }
        } catch {
            return [:]
        }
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
                    let listenedMs: Int64 = row["listened_ms"]
                    guard let data = songJSON.data(using: .utf8),
                          let track = try? decoder.decode(Track.self, from: data) else {
                        continue
                    }
                    result.append(PlayRow(
                        trackID: trackID,
                        track: track,
                        playedAt: playedAt,
                        listenedMs: listenedMs
                    ))
                }
                return result
            }
        } catch {
            return []
        }
    }
}
