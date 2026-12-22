import Foundation
import GRDB
import XCTest
@testable import Ryotunes

/// Pass 6 history and local playlist store tests. Pure SQLite (in-memory GRDB);
/// no audio, network or main-actor state is needed here.
final class HistoryTests: XCTestCase {

    // MARK: - Fixtures and helpers

    private struct StoredPlaylistRow {
        let trackID: String
        let position: Int
    }

    private func track(_ id: String, title: String? = nil, source: ProviderID = .local) -> Track {
        Track(
            id: id,
            title: title ?? id,
            artists: ["Artist"],
            album: "Album",
            duration: 180,
            source: source
        )
    }

    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: seconds)
    }

    private func insertPlay(_ track: Track, at when: Date, db: AppDatabase) throws {
        let data = try JSONEncoder().encode(track)
        let songJSON = String(decoding: data, as: UTF8.self)
        try db.dbQueue.write { database in
            try database.execute(
                sql: "INSERT INTO plays (track_id, played_at, song_json) VALUES (?, ?, ?)",
                arguments: [track.id, Int64(when.timeIntervalSince1970), songJSON]
            )
        }
    }

    private func totalPlayCount(db: AppDatabase) throws -> Int {
        try db.dbQueue.read { database in
            let count = try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM plays")
            return count ?? 0
        }
    }

    private func playCount(trackID: String, db: AppDatabase) throws -> Int {
        try db.dbQueue.read { database in
            let count = try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM plays WHERE track_id = ?",
                arguments: [trackID]
            )
            return count ?? 0
        }
    }

    private func setUpdatedAt(_ when: Date, playlistID: String, db: AppDatabase) throws {
        try db.dbQueue.write { database in
            try database.execute(
                sql: "UPDATE local_playlists SET updated_at = ? WHERE id = ?",
                arguments: [Int64(when.timeIntervalSince1970), playlistID]
            )
        }
    }

    private func storedRows(in playlistID: String, db: AppDatabase) throws -> [StoredPlaylistRow] {
        try db.dbQueue.read { database in
            let rows = try Row.fetchAll(
                database,
                sql: "SELECT track_id, position FROM local_playlist_tracks WHERE playlist_id = ? ORDER BY position ASC",
                arguments: [playlistID]
            )
            return rows.map { row in
                let trackID: String = row["track_id"]
                let position: Int = row["position"]
                return StoredPlaylistRow(trackID: trackID, position: position)
            }
        }
    }

    // MARK: - HistoryStore: record

    func testRecordWritesTrackIDTimestampAndJSON() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let played = track("LOCAL:song.mp3", title: "Song")

        let before = Int64(Date().timeIntervalSince1970)
        store.record(played)
        let after = Int64(Date().timeIntervalSince1970)

        let row = try db.dbQueue.read { database in
            try Row.fetchOne(database, sql: "SELECT track_id, played_at, song_json FROM plays")
        }
        let stored = try XCTUnwrap(row)
        let trackID: String = stored["track_id"]
        let playedAt: Int64 = stored["played_at"]
        let songJSON: String = stored["song_json"]

        XCTAssertEqual(trackID, played.id)
        XCTAssertGreaterThanOrEqual(playedAt, before)
        XCTAssertLessThanOrEqual(playedAt, after)
        let decoded = try JSONDecoder().decode(Track.self, from: Data(songJSON.utf8))
        XCTAssertEqual(decoded, played)
    }

    func testRecordPrunesRowsOlderThanThirtyDays() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let old = track("LOCAL:old.mp3")
        let staleWithin = track("LOCAL:recent.mp3")
        try insertPlay(old, at: Date().addingTimeInterval(-31 * 86_400), db: db)
        try insertPlay(staleWithin, at: Date().addingTimeInterval(-29 * 86_400), db: db)

        let played = track("LOCAL:now.mp3", title: "Now")
        store.record(played)

        XCTAssertEqual(try playCount(trackID: old.id, db: db), 0)
        XCTAssertEqual(try playCount(trackID: staleWithin.id, db: db), 1)
        XCTAssertEqual(try playCount(trackID: played.id, db: db), 1)

        let recent = store.recentUnique(since: Date().addingTimeInterval(-3600), limit: 10)
        XCTAssertEqual(recent, [played])
        let all = store.recentUnique(since: Date().addingTimeInterval(-40 * 86_400), limit: 10)
        XCTAssertEqual(all, [played, staleWithin])
    }

    func testRecordSkipsRadioAndEmptyIDs() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)

        store.record(track("RYOTUNES_RADIO:uuid-1", source: .radio))
        store.record(track("RYOTUNES_RADIO:uuid-2", source: .youtube))
        store.record(track("", source: .soundcloud))
        store.record(track("sc:track:1", source: .radio))

        XCTAssertEqual(try totalPlayCount(db: db), 0)
        XCTAssertTrue(store.recentUnique(since: .distantPast, limit: 10).isEmpty)

        let ok = track("sc:track:2", source: .soundcloud)
        store.record(ok)
        XCTAssertEqual(try totalPlayCount(db: db), 1)
        XCTAssertEqual(store.recentUnique(since: .distantPast, limit: 10), [ok])
    }

    // MARK: - HistoryStore: recentUnique

    func testRecentUniqueDedupesOrdersAndLimits() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let aOld = track("t:a", title: "A old")
        let aNew = track("t:a", title: "A new")
        let b = track("t:b", title: "B")
        let c = track("t:c", title: "C")
        try insertPlay(aOld, at: date(100), db: db)
        try insertPlay(b, at: date(200), db: db)
        try insertPlay(aNew, at: date(300), db: db)
        try insertPlay(c, at: date(400), db: db)

        XCTAssertEqual(store.recentUnique(since: date(0), limit: 10), [c, aNew, b])
        XCTAssertEqual(store.recentUnique(since: date(0), limit: 2), [c, aNew])
        XCTAssertEqual(store.recentUnique(since: date(0), limit: 0), [c, aNew, b])
        XCTAssertEqual(store.recentUnique(since: date(250), limit: 10), [c, aNew])
        XCTAssertTrue(store.recentUnique(since: date(500), limit: 10).isEmpty)
    }

    // MARK: - HistoryStore: topPlays

    func testTopPlaysRanksByCountThenLatest() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let aOld = track("t:a", title: "A old")
        let aNew = track("t:a", title: "A new")
        let b = track("t:b", title: "B")
        let d = track("t:d", title: "D")
        try insertPlay(aOld, at: date(100), db: db)
        try insertPlay(aOld, at: date(200), db: db)
        try insertPlay(aNew, at: date(300), db: db) // A: 3 plays, latest 300
        try insertPlay(b, at: date(150), db: db)
        try insertPlay(b, at: date(500), db: db) // B: 2 plays, latest 500
        try insertPlay(d, at: date(700), db: db)
        try insertPlay(d, at: date(900), db: db) // D: 2 plays, latest 900

        XCTAssertEqual(store.topPlays(since: date(0), limit: 10), [aNew, d, b])
        XCTAssertEqual(store.topPlays(since: date(0), limit: 2), [aNew, d])
        // Since 250: A has one play (300), B one (500), D two (700, 900).
        XCTAssertEqual(store.topPlays(since: date(250), limit: 10), [d, b, aNew])
        XCTAssertTrue(store.topPlays(since: date(1000), limit: 10).isEmpty)
    }

    // MARK: - HistoryStore: rediscover

    func testRediscoverUsesLatestPlayWindowOldestFirst() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let before = track("t:before")
        let y = track("t:y")
        let z = track("t:z")
        let cameBack = track("t:came-back")
        let oldOnly = track("t:old-only")

        try insertPlay(before, at: date(10), db: db) // latest before the window
        try insertPlay(y, at: date(50), db: db) // in the window
        try insertPlay(z, at: date(80), db: db) // in the window
        try insertPlay(cameBack, at: date(60), db: db) // earlier play in the window...
        try insertPlay(cameBack, at: date(120), db: db) // ...but latest is newer than the window
        try insertPlay(oldOnly, at: date(40), db: db)
        try insertPlay(oldOnly, at: date(20), db: db) // latest is 40, still in the window

        // Window 30...100 (inclusive, matching the Go store).
        XCTAssertEqual(
            store.rediscover(olderThan: date(30), newerThan: date(100), limit: 10),
            [oldOnly, y, z]
        )
        XCTAssertEqual(
            store.rediscover(olderThan: date(30), newerThan: date(100), limit: 2),
            [oldOnly, y]
        )
        XCTAssertTrue(store.rediscover(olderThan: date(200), newerThan: date(300), limit: 10).isEmpty)
    }

    // MARK: - HistoryStore: smart playlists

    func testTracksForSmartIDMapsWindows() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let now = date(1_700_000_000)
        let day: TimeInterval = 86_400

        let onRepeatStar = track("t:repeat")
        let recentOnly = track("t:recent")
        let rediscoverOld = track("t:rediscover-old")
        let rediscoverOlder = track("t:rediscover-older")
        let backAgain = track("t:back-again")

        for offset in [6.0, 5.0, 4.0] {
            try insertPlay(onRepeatStar, at: now.addingTimeInterval(-offset * day), db: db)
        }
        try insertPlay(recentOnly, at: now.addingTimeInterval(-2 * day), db: db)
        try insertPlay(rediscoverOld, at: now.addingTimeInterval(-10 * day), db: db)
        try insertPlay(rediscoverOlder, at: now.addingTimeInterval(-12 * day), db: db)
        try insertPlay(backAgain, at: now.addingTimeInterval(-11 * day), db: db)
        try insertPlay(backAgain, at: now.addingTimeInterval(-3 * day), db: db)

        // On Repeat: top 30 days by count, then latest play.
        XCTAssertEqual(
            store.tracks(forSmartID: HistoryStore.onRepeatPlaylistID, now: now),
            [onRepeatStar, backAgain, recentOnly, rediscoverOld, rediscoverOlder]
        )

        // Recently Played: unique tracks from the last 7 days, newest first.
        XCTAssertEqual(
            store.tracks(forSmartID: HistoryStore.recentlyPlayedPlaylistID, now: now),
            [recentOnly, backAgain, onRepeatStar]
        )

        // Rediscover: latest play between 14 and 7 days ago, oldest first.
        // backAgain played 11 days ago but returned 3 days ago, so it is out.
        XCTAssertEqual(
            store.tracks(forSmartID: HistoryStore.rediscoverPlaylistID, now: now),
            [rediscoverOlder, rediscoverOld]
        )

        // Unknown ids return nil; known ids with no history return empty.
        XCTAssertNil(store.tracks(forSmartID: "RYOTUNES_UNKNOWN", now: now))
        XCTAssertNil(store.tracks(forSmartID: "RYOTUNES_LOCAL_PLAYLIST:abc", now: now))

        let emptyStore = HistoryStore(db: try AppDatabase.inMemory())
        XCTAssertEqual(emptyStore.tracks(forSmartID: HistoryStore.onRepeatPlaylistID, now: now), [])
        XCTAssertEqual(emptyStore.tracks(forSmartID: HistoryStore.recentlyPlayedPlaylistID, now: now), [])
        XCTAssertEqual(emptyStore.tracks(forSmartID: HistoryStore.rediscoverPlaylistID, now: now), [])
    }

    func testClearRemovesAllPlays() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        store.record(track("t:a"))
        store.record(track("t:b"))
        XCTAssertEqual(try totalPlayCount(db: db), 2)

        store.clear()

        XCTAssertEqual(try totalPlayCount(db: db), 0)
        XCTAssertTrue(store.recentUnique(since: .distantPast, limit: 10).isEmpty)
        XCTAssertTrue(store.topPlays(since: .distantPast, limit: 10).isEmpty)
        XCTAssertTrue(store.rediscover(olderThan: .distantPast, newerThan: Date(), limit: 10).isEmpty)
    }

    // MARK: - PlaylistStore: create / list / rename / delete

    func testCreateNormalizesTitleAndGeneratesID() throws {
        let db = try AppDatabase.inMemory()
        let store = PlaylistStore(db: db)
        XCTAssertTrue(store.playlists().isEmpty)

        let playlist = try store.create(title: "  Road Trip  ")
        XCTAssertEqual(playlist.title, "Road Trip")
        XCTAssertTrue(playlist.id.hasPrefix("RYOTUNES_LOCAL_PLAYLIST:"))
        let suffix = String(playlist.id.dropFirst("RYOTUNES_LOCAL_PLAYLIST:".count))
        XCTAssertEqual(suffix.count, 24)
        let hexDigits = CharacterSet(charactersIn: "0123456789abcdef")
        XCTAssertNil(suffix.unicodeScalars.first { !hexDigits.contains($0) })
        XCTAssertEqual(playlist.createdAt, playlist.updatedAt)
        XCTAssertEqual(playlist.trackCount, 0)

        XCTAssertThrowsError(try store.create(title: "   \n\t ")) { error in
            XCTAssertEqual(error as? PlaylistStoreError, .emptyTitle)
        }
        XCTAssertThrowsError(try store.create(title: "")) { error in
            XCTAssertEqual(error as? PlaylistStoreError, .emptyTitle)
        }

        let longTitle = String(repeating: "a", count: 200)
        let longPlaylist = try store.create(title: longTitle)
        XCTAssertEqual(longPlaylist.title.count, 150)
        XCTAssertEqual(longPlaylist.title, String(repeating: "a", count: 150))

        let all = store.playlists()
        XCTAssertEqual(all.count, 2)
        XCTAssertTrue(all.contains(playlist))
        XCTAssertTrue(all.contains(longPlaylist))
    }

    func testPlaylistsOrderByUpdatedAtDescThenTitleCaseInsensitive() throws {
        let db = try AppDatabase.inMemory()
        let store = PlaylistStore(db: db)
        let alpha = try store.create(title: "Alpha")
        let beta = try store.create(title: "beta")
        let gamma = try store.create(title: "Gamma")

        try setUpdatedAt(date(300), playlistID: beta.id, db: db)
        try setUpdatedAt(date(200), playlistID: alpha.id, db: db)
        try setUpdatedAt(date(200), playlistID: gamma.id, db: db)

        let ordered = store.playlists()
        XCTAssertEqual(ordered.map(\.id), [beta.id, alpha.id, gamma.id])
        XCTAssertEqual(ordered.first?.updatedAt, date(300))
        XCTAssertEqual(ordered.map(\.trackCount), [0, 0, 0])
    }

    func testRenameTrimsTitleAndTouchesUpdatedAt() throws {
        let db = try AppDatabase.inMemory()
        let store = PlaylistStore(db: db)
        let playlist = try store.create(title: "Old")
        try setUpdatedAt(date(100), playlistID: playlist.id, db: db)

        try store.rename(id: playlist.id, title: "  New Name  ")
        let renamed = try XCTUnwrap(store.playlists().first { $0.id == playlist.id })
        XCTAssertEqual(renamed.title, "New Name")
        XCTAssertGreaterThan(renamed.updatedAt, date(100))
        XCTAssertEqual(renamed.createdAt, playlist.createdAt)

        XCTAssertThrowsError(try store.rename(id: playlist.id, title: "  ")) { error in
            XCTAssertEqual(error as? PlaylistStoreError, .emptyTitle)
        }
        XCTAssertEqual(store.playlists().first { $0.id == playlist.id }?.title, "New Name")

        let longTitle = String(repeating: "z", count: 160)
        try store.rename(id: playlist.id, title: longTitle)
        XCTAssertEqual(store.playlists().first { $0.id == playlist.id }?.title.count, 150)
    }

    func testDeleteRemovesPlaylistAndItsTracks() throws {
        let db = try AppDatabase.inMemory()
        let store = PlaylistStore(db: db)
        let keep = try store.create(title: "Keep")
        let drop = try store.create(title: "Drop")
        try store.add(track("t:1"), to: keep.id)
        try store.add(track("t:1"), to: drop.id)
        try store.add(track("t:2"), to: drop.id)

        try store.delete(id: drop.id)

        XCTAssertEqual(store.playlists().map(\.id), [keep.id])
        XCTAssertTrue(store.tracks(in: drop.id).isEmpty)
        XCTAssertEqual(store.tracks(in: keep.id).map(\.id), ["t:1"])
        let orphans = try db.dbQueue.read { database in
            let count = try Int.fetchOne(
                database,
                sql: "SELECT COUNT(*) FROM local_playlist_tracks WHERE playlist_id = ?",
                arguments: [drop.id]
            )
            return count ?? 0
        }
        XCTAssertEqual(orphans, 0)

        // Deleting a missing id is a harmless no-op.
        try store.delete(id: "RYOTUNES_LOCAL_PLAYLIST:missing")
    }

    // MARK: - PlaylistStore: tracks

    func testAddAppendsDedupesAndTouchesUpdatedAt() throws {
        let db = try AppDatabase.inMemory()
        let store = PlaylistStore(db: db)
        let playlist = try store.create(title: "Mix")
        let one = track("t:1", title: "One")
        let two = track("t:2", title: "Two")
        let three = track("t:3", title: "Three")

        try store.add(one, to: playlist.id)
        try store.add(two, to: playlist.id)
        try store.add(three, to: playlist.id)

        XCTAssertEqual(store.tracks(in: playlist.id), [one, two, three])
        XCTAssertEqual(store.playlists().first?.trackCount, 3)

        // Adding the same track again is ignored: no duplicate, order kept.
        try store.add(two, to: playlist.id)
        XCTAssertEqual(store.tracks(in: playlist.id), [one, two, three])
        XCTAssertEqual(store.playlists().first?.trackCount, 3)

        let rows = try storedRows(in: playlist.id, db: db)
        XCTAssertEqual(rows.map(\.trackID), ["t:1", "t:2", "t:3"])
        XCTAssertEqual(rows.map(\.position), [0, 1, 2])

        // updated_at moves forward when a new track is appended.
        try setUpdatedAt(date(100), playlistID: playlist.id, db: db)
        let four = track("t:4", title: "Four")
        try store.add(four, to: playlist.id)
        let refreshed = try XCTUnwrap(store.playlists().first { $0.id == playlist.id })
        XCTAssertGreaterThan(refreshed.updatedAt, date(100))
        XCTAssertEqual(refreshed.trackCount, 4)
        XCTAssertEqual(store.tracks(in: playlist.id), [one, two, three, four])

        // Unknown playlist ids read as empty.
        XCTAssertTrue(store.tracks(in: "RYOTUNES_LOCAL_PLAYLIST:missing").isEmpty)
    }

    func testTracksRoundTripFullTrackMetadata() throws {
        let db = try AppDatabase.inMemory()
        let store = PlaylistStore(db: db)
        let playlist = try store.create(title: "Remote")
        let remote = Track(
            id: "tidal:track:123",
            title: "Song",
            artists: ["A", "B"],
            artistID: "tidal:artist:1",
            album: "Album",
            albumID: "tidal:album:9",
            duration: 245.5,
            thumbnailURL: "https://example.com/cover.jpg",
            rating: .liked,
            trackNumber: 3,
            discNumber: 2,
            source: .tidal
        )

        try store.add(remote, to: playlist.id)

        XCTAssertEqual(store.tracks(in: playlist.id), [remote])
    }

    func testRemoveCompactsPositionsAndTouchesUpdatedAt() throws {
        let db = try AppDatabase.inMemory()
        let store = PlaylistStore(db: db)
        let playlist = try store.create(title: "Mix")
        let one = track("t:1")
        let two = track("t:2")
        let three = track("t:3")
        try store.add(one, to: playlist.id)
        try store.add(two, to: playlist.id)
        try store.add(three, to: playlist.id)
        try setUpdatedAt(date(100), playlistID: playlist.id, db: db)

        try store.remove(trackID: two.id, from: playlist.id)

        XCTAssertEqual(store.tracks(in: playlist.id), [one, three])
        let remaining = try storedRows(in: playlist.id, db: db)
        XCTAssertEqual(remaining.map(\.trackID), ["t:1", "t:3"])
        XCTAssertEqual(remaining.map(\.position), [0, 1])
        let refreshed = try XCTUnwrap(store.playlists().first { $0.id == playlist.id })
        XCTAssertGreaterThan(refreshed.updatedAt, date(100))
        XCTAssertEqual(refreshed.trackCount, 2)

        // Removing a track that is not in the playlist leaves it untouched.
        try store.remove(trackID: "t:missing", from: playlist.id)
        XCTAssertEqual(store.tracks(in: playlist.id), [one, three])
        XCTAssertEqual(try storedRows(in: playlist.id, db: db).map(\.position), [0, 1])
    }

    func testReorderMovesTrackRewritesPositionsAndTouchesUpdatedAt() throws {
        let db = try AppDatabase.inMemory()
        let store = PlaylistStore(db: db)
        let playlist = try store.create(title: "Mix")
        for index in 1...4 {
            try store.add(track("t:\(index)"), to: playlist.id)
        }
        try setUpdatedAt(date(100), playlistID: playlist.id, db: db)

        try store.reorder(id: playlist.id, from: 0, to: 2)
        XCTAssertEqual(store.tracks(in: playlist.id).map(\.id), ["t:2", "t:3", "t:1", "t:4"])
        let rows = try storedRows(in: playlist.id, db: db)
        XCTAssertEqual(rows.map(\.trackID), ["t:2", "t:3", "t:1", "t:4"])
        XCTAssertEqual(rows.map(\.position), [0, 1, 2, 3])
        let refreshed = try XCTUnwrap(store.playlists().first { $0.id == playlist.id })
        XCTAssertGreaterThan(refreshed.updatedAt, date(100))

        try store.reorder(id: playlist.id, from: 3, to: 0)
        XCTAssertEqual(store.tracks(in: playlist.id).map(\.id), ["t:4", "t:2", "t:3", "t:1"])

        // Out-of-range destinations clamp to the last position.
        try store.reorder(id: playlist.id, from: 0, to: 99)
        XCTAssertEqual(store.tracks(in: playlist.id).map(\.id), ["t:2", "t:3", "t:1", "t:4"])
        XCTAssertEqual(try storedRows(in: playlist.id, db: db).map(\.position), [0, 1, 2, 3])

        // Invalid source index is a no-op.
        try store.reorder(id: playlist.id, from: 9, to: 0)
        XCTAssertEqual(store.tracks(in: playlist.id).map(\.id), ["t:2", "t:3", "t:1", "t:4"])
    }

    // MARK: - PlaybackController threshold

    func testPlayedThresholdValues() {
        XCTAssertEqual(PlaybackController.playedThreshold(duration: 0.25), 0.125, accuracy: 1e-12)
        XCTAssertEqual(PlaybackController.playedThreshold(duration: 10), 5, accuracy: 1e-12)
        XCTAssertEqual(PlaybackController.playedThreshold(duration: 59), 29.5, accuracy: 1e-12)
        XCTAssertEqual(PlaybackController.playedThreshold(duration: 60), 30, accuracy: 1e-12)
        XCTAssertEqual(PlaybackController.playedThreshold(duration: 180), 30, accuracy: 1e-12)
        XCTAssertEqual(PlaybackController.playedThreshold(duration: 0), 30, accuracy: 1e-12)
        XCTAssertEqual(PlaybackController.playedThreshold(duration: -3), 30, accuracy: 1e-12)
        XCTAssertEqual(PlaybackController.playedThreshold(duration: .nan), 30, accuracy: 1e-12)
        XCTAssertEqual(PlaybackController.playedThreshold(duration: .infinity), 30, accuracy: 1e-12)
    }
}
