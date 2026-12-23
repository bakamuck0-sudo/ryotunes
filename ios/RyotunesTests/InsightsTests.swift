import Foundation
import GRDB
import XCTest
@testable import Ryotunes

/// Pass 8 listening insights tests: `listeningDays`, `listeningStats` and
/// `weekRecap` against an in-memory ledger. No audio or network is involved.
final class InsightsTests: XCTestCase {

    // MARK: - Fixtures and helpers

    private func track(
        _ id: String,
        title: String? = nil,
        artists: [String] = ["Artist"],
        artistID: String? = nil,
        duration: Double = 180
    ) -> Track {
        Track(
            id: id,
            title: title ?? id,
            artists: artists,
            artistID: artistID,
            duration: duration,
            source: .youtube
        )
    }

    private func localDate(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int = 0,
        _ minute: Int = 0
    ) -> Date {
        let calendar = Calendar.current
        let components = DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return calendar.date(from: components)!
    }

    private func addingDays(_ days: Int, to date: Date) -> Date {
        Calendar.current.date(byAdding: .day, value: days, to: date)!
    }

    private func insertPlay(
        _ track: Track,
        at when: Date,
        listenedMs: Int64 = 0,
        db: AppDatabase
    ) throws {
        let data = try JSONEncoder().encode(track)
        let songJSON = String(decoding: data, as: UTF8.self)
        try db.dbQueue.write { database in
            try database.execute(
                sql: "INSERT INTO plays (track_id, played_at, song_json, listened_ms) VALUES (?, ?, ?, ?)",
                arguments: [track.id, Int64(when.timeIntervalSince1970), songJSON, listenedMs]
            )
        }
    }

    // MARK: - listeningDays

    func testListeningDaysEmptyReturnsZeroFilledSeries() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let now = localDate(2026, 12, 4, 13, 0)

        let series = store.listeningDays(now: now)
        XCTAssertEqual(series.days.count, 14)
        XCTAssertEqual(series.days.first?.date, "2026-11-21")
        XCTAssertEqual(series.days.last?.date, "2026-12-04")
        XCTAssertTrue(series.days.allSatisfy { $0.plays == 0 && $0.knownDurationSeconds == 0 })

        let single = store.listeningDays(days: 1, now: now)
        XCTAssertEqual(single.days, [DailyListening(date: "2026-12-04", plays: 0, knownDurationSeconds: 0)])

        let clamped = store.listeningDays(days: 400, now: now)
        XCTAssertEqual(clamped.days.count, 30)
        XCTAssertEqual(clamped.days.first?.date, "2026-11-05")
        XCTAssertEqual(clamped.days.last?.date, "2026-12-04")

        let zero = store.listeningDays(days: 0, now: now)
        XCTAssertEqual(zero.days.count, 1)
        XCTAssertEqual(zero.days.first?.date, "2026-12-04")
    }

    func testListeningDaysBoundsWindowAndUsesKnownDuration() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let now = localDate(2026, 11, 16, 1, 30)
        let first = localDate(2026, 11, 14, 0, 0)
        let played = track("t:a", duration: 180)

        try insertPlay(played, at: first, listenedMs: 500_000, db: db) // included, day 0
        try insertPlay(played, at: first.addingTimeInterval(-1), db: db) // before window
        try insertPlay(played, at: now, db: db) // included, today
        try insertPlay(played, at: now.addingTimeInterval(60), db: db) // after now

        let series = store.listeningDays(days: 3, now: now)
        XCTAssertEqual(series.days, [
            DailyListening(date: "2026-11-14", plays: 1, knownDurationSeconds: 180),
            DailyListening(date: "2026-11-15", plays: 0, knownDurationSeconds: 0),
            DailyListening(date: "2026-11-16", plays: 1, knownDurationSeconds: 180)
        ])
    }

    func testListeningDaysCountsPlaysWithoutDuration() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let now = localDate(2026, 12, 4, 13, 0)
        let unknown = track("t:none", duration: 0)
        try insertPlay(unknown, at: now, db: db)

        let series = store.listeningDays(days: 1, now: now)
        XCTAssertEqual(series.days, [
            DailyListening(date: "2026-12-04", plays: 1, knownDurationSeconds: 0)
        ])
    }

    // MARK: - listeningStats

    func testListeningStatsWindowGroupsAndLatestMetadata() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let now = localDate(2026, 12, 4, 13, 0)
        let old = track("t:a", title: "Old", artists: ["Alpha"], duration: 180.6)
        let latest = track("t:a", title: "New", artists: ["Beta"], duration: 180.6)
        let outside = track("t:b", title: "Outside", artists: ["Gamma"], duration: 180)

        // Exactly 7×24 h old is inside the window; one second older is not.
        try insertPlay(old, at: now.addingTimeInterval(-7 * 86_400), db: db)
        try insertPlay(latest, at: now, db: db)
        try insertPlay(outside, at: now.addingTimeInterval(-7 * 86_400 - 1), db: db)

        let stats = store.listeningStats(now: now)
        XCTAssertEqual(stats.plays, 2)
        XCTAssertEqual(stats.knownDurationSeconds, 362)
        XCTAssertEqual(stats.topArtists, [
            ArtistPlayCount(name: "Alpha", plays: 1),
            ArtistPlayCount(name: "Beta", plays: 1)
        ])
        XCTAssertEqual(stats.topTracks, [
            TrackPlayCount(title: "New", artists: "Beta", plays: 2)
        ])
    }

    func testListeningStatsCapsAtEight() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let now = localDate(2026, 12, 4, 13, 0)
        for index in 1...9 {
            let item = track(
                "t:\(index)",
                title: "Title \(index)",
                artists: ["Artist \(index)"],
                duration: 100
            )
            try insertPlay(item, at: now, db: db)
        }

        let stats = store.listeningStats(now: now)
        XCTAssertEqual(stats.plays, 9)
        XCTAssertEqual(stats.knownDurationSeconds, 900)
        XCTAssertEqual(stats.topArtists.count, 8)
        XCTAssertEqual(stats.topArtists.map(\.name), (1...8).map { "Artist \($0)" })
        XCTAssertEqual(stats.topTracks.count, 8)
        XCTAssertEqual(stats.topTracks.map(\.title), (1...8).map { "Title \($0)" })
    }

    func testListeningStatsEmpty() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let stats = store.listeningStats(now: localDate(2026, 12, 4, 13, 0))
        XCTAssertEqual(stats, ListeningStats(
            plays: 0,
            knownDurationSeconds: 0,
            topArtists: [],
            topTracks: []
        ))
    }

    // MARK: - weekRecap: empty and previous week

    func testWeekRecapEmptyLedger() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let fixed = localDate(2026, 12, 4, 13, 0)

        let recap = store.weekRecap(now: fixed)
        XCTAssertFalse(recap.have)
        XCTAssertEqual(recap.firstDate, "2026-11-28")
        XCTAssertEqual(recap.lastDate, "2026-12-04")
        XCTAssertEqual(recap.totalMs, 0)
        XCTAssertEqual(recap.plays, 0)
        XCTAssertEqual(recap.days, [Int64](repeating: 0, count: 7))
        XCTAssertEqual(recap.previousMs, -1)
        XCTAssertEqual(recap.songs, [])
        XCTAssertEqual(recap.songCount, 0)
        XCTAssertEqual(recap.artists, [])
        XCTAssertEqual(recap.artistCount, 0)
        XCTAssertEqual(recap.newSongs, 0)
        XCTAssertEqual(recap.hours, [])
        XCTAssertEqual(recap.peakHour, -1)
        XCTAssertEqual(recap.busiestDay, 0)
    }

    func testWeekRecapPreviousMsUsesPriorWeekRows() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let fixed = localDate(2026, 12, 4, 13, 0)
        let counted = track("yt-b", title: "B", artists: ["B"], duration: 0)
        let fallback = track("yt-c", title: "C", artists: ["C"], duration: 100)
        let tooOld = track("yt-old", title: "Old", artists: ["Old"], duration: 0)

        try insertPlay(counted, at: addingDays(-8, to: fixed), listenedMs: 50_000, db: db)
        try insertPlay(fallback, at: addingDays(-12, to: fixed), listenedMs: 0, db: db)
        try insertPlay(tooOld, at: addingDays(-20, to: fixed), listenedMs: 999_000, db: db)

        let recap = store.weekRecap(now: fixed)
        XCTAssertEqual(recap.previousMs, 150_000)
        XCTAssertEqual(recap.totalMs, 0)
        XCTAssertEqual(recap.plays, 0)
        XCTAssertFalse(recap.have)
    }

    func testWeekRecapPreviousMsZeroWhenPriorRowHasNoTime() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let fixed = localDate(2026, 12, 4, 13, 0)
        let silent = track("yt-b", title: "B", artists: ["B"], duration: 0)
        try insertPlay(silent, at: addingDays(-8, to: fixed), listenedMs: 0, db: db)

        XCTAssertEqual(store.weekRecap(now: fixed).previousMs, 0)
    }

    func testWeekRecapPreviousMsMinusOneWhenOnlyOlderRows() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let fixed = localDate(2026, 12, 4, 13, 0)
        let tooOld = track("yt-old", title: "Old", artists: ["Old"], duration: 0)
        try insertPlay(tooOld, at: addingDays(-20, to: fixed), listenedMs: 999_000, db: db)

        XCTAssertEqual(store.weekRecap(now: fixed).previousMs, -1)
    }

    // MARK: - weekRecap: thresholds

    func testWeekRecapHaveAndHoursThresholds() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let fixed = localDate(2026, 12, 4, 13, 0)
        let x = track("yt-x", title: "X", artists: ["A"], duration: 0)
        try insertPlay(x, at: fixed, listenedMs: 299_999, db: db)

        var recap = store.weekRecap(now: fixed)
        XCTAssertFalse(recap.have)
        XCTAssertEqual(recap.hours, [])
        XCTAssertEqual(recap.peakHour, -1)

        store.addListenMs(trackID: "yt-x", ms: 1)
        recap = store.weekRecap(now: fixed)
        XCTAssertTrue(recap.have)
        XCTAssertEqual(recap.totalMs, 300_000)
        XCTAssertEqual(recap.hours, [])
        XCTAssertEqual(recap.peakHour, -1)

        let db2 = try AppDatabase.inMemory()
        let store2 = HistoryStore(db: db2)
        let y = track("yt-y", title: "Y", artists: ["A"], duration: 0)
        try insertPlay(y, at: fixed, listenedMs: 1_199_999, db: db2)

        var recap2 = store2.weekRecap(now: fixed)
        XCTAssertTrue(recap2.have)
        XCTAssertEqual(recap2.hours, [])
        XCTAssertEqual(recap2.peakHour, -1)

        store2.addListenMs(trackID: "yt-y", ms: 1)
        recap2 = store2.weekRecap(now: fixed)
        XCTAssertEqual(recap2.totalMs, 1_200_000)
        XCTAssertEqual(recap2.hours.count, 24)
        XCTAssertEqual(recap2.peakHour, 13)
        XCTAssertEqual(recap2.hours[13], 1_200_000)
    }

    // MARK: - weekRecap: songs, artists, flags

    func testWeekRecapListenedMsFallbackAndOverride() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let fixed = localDate(2026, 12, 4, 13, 0)
        let fallback = track("yt-fallback", title: "Fallback", artists: ["A"], duration: 120)
        let counted = track("yt-counted", title: "Counted", artists: ["B"], duration: 120)
        try insertPlay(fallback, at: fixed, listenedMs: 0, db: db)
        try insertPlay(counted, at: fixed, listenedMs: 30_000, db: db)

        let recap = store.weekRecap(now: fixed)
        XCTAssertEqual(recap.songs.map(\.track.id), ["yt-fallback", "yt-counted"])
        XCTAssertEqual(recap.songs[0].ms, 120_000)
        XCTAssertEqual(recap.songs[1].ms, 30_000)
        XCTAssertEqual(recap.totalMs, 150_000)
    }

    func testWeekRecapNewFlagsCountedBeforeCapping() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let fixed = localDate(2026, 12, 4, 13, 0)
        let old = track("yt-old", title: "Old", artists: ["Old Artist"], duration: 0)
        try insertPlay(old, at: addingDays(-20, to: fixed), db: db)
        try insertPlay(old, at: fixed, listenedMs: 1_000, db: db)
        for index in 0..<11 {
            let item = track(
                String(format: "yt-new-%02d", index),
                title: "New \(index)",
                artists: ["New Artist"],
                duration: 0
            )
            try insertPlay(item, at: fixed, listenedMs: 1_000, db: db)
        }

        let recap = store.weekRecap(now: fixed)
        XCTAssertEqual(recap.songCount, 12)
        XCTAssertEqual(recap.songs.count, 10)
        XCTAssertEqual(recap.newSongs, 11)
        XCTAssertTrue(recap.songs.allSatisfy { $0.new })

        // Without any ledger row before weekStart nothing is "new".
        let freshDB = try AppDatabase.inMemory()
        let freshStore = HistoryStore(db: freshDB)
        try insertPlay(track("yt-first", duration: 0), at: fixed, listenedMs: 5_000, db: freshDB)
        let fresh = freshStore.weekRecap(now: fixed)
        XCTAssertEqual(fresh.newSongs, 0)
        XCTAssertEqual(fresh.songs.count, 1)
        XCTAssertFalse(fresh.songs[0].new)
    }

    func testWeekRecapGroupsArtistsByArtistID() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let fixed = localDate(2026, 12, 4, 13, 0)
        let one = track("yt-1", title: "One", artists: ["Name One"], artistID: "artist:1", duration: 0)
        let two = track("yt-2", title: "Two", artists: ["Name Two"], artistID: "artist:1", duration: 0)
        try insertPlay(one, at: fixed, listenedMs: 1_000, db: db)
        try insertPlay(two, at: fixed, listenedMs: 1_000, db: db)

        let recap = store.weekRecap(now: fixed)
        XCTAssertEqual(recap.artistCount, 1)
        XCTAssertEqual(recap.artists.count, 1)
        XCTAssertEqual(recap.artists[0].artistID, "artist:1")
        XCTAssertEqual(recap.artists[0].ms, 2_000)
        XCTAssertEqual(recap.artists[0].plays, 2)
        XCTAssertEqual(recap.artists[0].songs, 2)
    }

    func testWeekRecapArtistSortAndCap() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let fixed = localDate(2026, 12, 4, 13, 0)
        let leader = track("yt-b", title: "B", artists: ["B Artist"], duration: 0)
        try insertPlay(leader, at: fixed, listenedMs: 2_000, db: db)
        for (index, name) in ["A Artist", "C Artist", "D Artist", "E Artist", "F Artist"].enumerated() {
            let item = track("yt-\(index)", title: name, artists: [name], duration: 0)
            try insertPlay(item, at: fixed, listenedMs: 1_000, db: db)
        }

        let recap = store.weekRecap(now: fixed)
        XCTAssertEqual(recap.artistCount, 6)
        XCTAssertEqual(recap.artists.map(\.name), [
            "B Artist", "A Artist", "C Artist", "D Artist", "E Artist"
        ])
    }

    func testWeekRecapSkippedSongCountsAsPlayOnly() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let fixed = localDate(2026, 12, 4, 13, 0)
        let skipped = track("yt-skip", title: "Skipped", artists: ["Nobody"], duration: 0)
        try insertPlay(skipped, at: fixed, listenedMs: 0, db: db)

        let recap = store.weekRecap(now: fixed)
        XCTAssertEqual(recap.plays, 1)
        XCTAssertEqual(recap.totalMs, 0)
        XCTAssertEqual(recap.songCount, 0)
        XCTAssertTrue(recap.songs.isEmpty)
        XCTAssertEqual(recap.artistCount, 0)
        XCTAssertTrue(recap.artists.isEmpty)
    }

    func testWeekRecapBusiestDayAndPeakHourPickFirstMax() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let fixed = localDate(2026, 12, 4, 13, 0)
        let firstDay = localDate(2026, 11, 28, 5, 0) // day 0, hour 5
        let laterDay = localDate(2026, 12, 1, 10, 0) // day 3, hour 10
        let a = track("yt-a", title: "A", artists: ["A"], duration: 0)
        let b = track("yt-b", title: "B", artists: ["B"], duration: 0)
        try insertPlay(a, at: firstDay, listenedMs: 1_200_000, db: db)
        try insertPlay(b, at: laterDay, listenedMs: 1_200_000, db: db)

        let recap = store.weekRecap(now: fixed)
        XCTAssertEqual(recap.days[0], 1_200_000)
        XCTAssertEqual(recap.days[3], 1_200_000)
        XCTAssertEqual(recap.busiestDay, 0)
        XCTAssertEqual(recap.hours[5], 1_200_000)
        XCTAssertEqual(recap.hours[10], 1_200_000)
        XCTAssertEqual(recap.peakHour, 5)
    }
}
