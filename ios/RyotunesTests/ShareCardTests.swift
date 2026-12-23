import CoreGraphics
import Foundation
import GRDB
import XCTest
@testable import Ryotunes

/// Pass 10 share-card core tests: format/style specs, rarity thresholds,
/// builder rules (featured credit split, fallbacks, clamping, lyrics) and the
/// presenter/play-count helpers.
final class ShareCardTests: XCTestCase {

    // MARK: - Helpers

    private func makeTrack(
        id: String = "track-1",
        title: String = "Song",
        artists: [String] = ["Artist"],
        album: String = "Album",
        duration: Double = 180,
        thumbnailURL: String? = nil
    ) -> Track {
        Track(
            id: id,
            title: title,
            artists: artists,
            album: album,
            duration: duration,
            thumbnailURL: thumbnailURL,
            source: .local
        )
    }

    private func makeLyrics(synced: Bool, lines: [LyricsLine]) -> Lyrics {
        Lyrics(source: "LRCLIB", synced: synced, lines: lines)
    }

    private func build(
        track: Track,
        position: Double = 0,
        style: ShareCardStyle = .holo,
        format: ShareCardFormat = .story,
        lyrics: Lyrics? = nil,
        plays30d: Int = 0,
        serial: Int? = 42
    ) -> ShareCardModel {
        ShareCardBuilder.build(
            track: track,
            position: position,
            style: style,
            format: format,
            lyrics: lyrics,
            plays30d: plays30d,
            serial: serial
        )
    }

    // MARK: - Styles and formats

    func testStyleTitles() {
        XCTAssertEqual(ShareCardStyle.allCases.map(\.title), ["Holo card", "Lyrics"])
        XCTAssertEqual(ShareCardStyle.holo.title, "Holo card")
        XCTAssertEqual(ShareCardStyle.lyrics.title, "Lyrics")
    }

    func testFormatTitlesHintsSizesAndInsets() {
        XCTAssertEqual(ShareCardFormat.allCases.map(\.title), ["Story", "Post", "Square", "Wide"])

        XCTAssertEqual(ShareCardFormat.story.hint, "Reels, TikTok, Shorts, Stories")
        XCTAssertEqual(ShareCardFormat.post.hint, "X, Instagram, Threads, Bluesky")
        XCTAssertEqual(ShareCardFormat.square.hint, "Discord, Telegram, WhatsApp")
        XCTAssertEqual(ShareCardFormat.wide.hint, "X, Mastodon, YouTube posts")

        XCTAssertEqual(ShareCardFormat.story.pixelSize, CGSize(width: 1080, height: 1920))
        XCTAssertEqual(ShareCardFormat.post.pixelSize, CGSize(width: 1080, height: 1350))
        XCTAssertEqual(ShareCardFormat.square.pixelSize, CGSize(width: 1080, height: 1080))
        XCTAssertEqual(ShareCardFormat.wide.pixelSize, CGSize(width: 1600, height: 900))

        let story = ShareCardFormat.story.safeInsets
        XCTAssertEqual(story.left, 120)
        XCTAssertEqual(story.top, 160)
        XCTAssertEqual(story.right, 120)
        XCTAssertEqual(story.bottom, 200)

        let post = ShareCardFormat.post.safeInsets
        XCTAssertEqual(post.left, 100)
        XCTAssertEqual(post.top, 84)
        XCTAssertEqual(post.right, 100)
        XCTAssertEqual(post.bottom, 84)

        let square = ShareCardFormat.square.safeInsets
        XCTAssertEqual(square.left, 96)
        XCTAssertEqual(square.top, 80)
        XCTAssertEqual(square.right, 96)
        XCTAssertEqual(square.bottom, 80)

        let wide = ShareCardFormat.wide.safeInsets
        XCTAssertEqual(wide.left, 110)
        XCTAssertEqual(wide.top, 96)
        XCTAssertEqual(wide.right, 110)
        XCTAssertEqual(wide.bottom, 96)
    }

    // MARK: - Rarity

    func testRarityThresholds() {
        XCTAssertEqual(ShareCardRarity.forPlays(0), .common)
        XCTAssertEqual(ShareCardRarity.forPlays(2), .common)
        XCTAssertEqual(ShareCardRarity.forPlays(3), .rare)
        XCTAssertEqual(ShareCardRarity.forPlays(5), .rare)
        XCTAssertEqual(ShareCardRarity.forPlays(6), .epic)
        XCTAssertEqual(ShareCardRarity.forPlays(11), .epic)
        XCTAssertEqual(ShareCardRarity.forPlays(12), .legendary)
        XCTAssertEqual(ShareCardRarity.forPlays(24), .legendary)
        XCTAssertEqual(ShareCardRarity.forPlays(25), .mythic)
        XCTAssertEqual(ShareCardRarity.forPlays(500), .mythic)
        XCTAssertEqual(ShareCardRarity.forPlays(-1), .common)

        XCTAssertEqual(
            ShareCardRarity.allCases.map(\.title),
            ["Common", "Rare", "Epic", "Legendary", "Mythic"]
        )
    }

    // MARK: - Builder: credits and fallbacks

    func testFeatureSplitVariations() {
        let parenthetical = build(track: makeTrack(title: "Song (feat. Guest)"))
        XCTAssertEqual(parenthetical.title, "Song")
        XCTAssertEqual(parenthetical.artists, "Artist, Guest")

        let ftParen = build(track: makeTrack(title: "Song (ft. Guest)"))
        XCTAssertEqual(ftParen.title, "Song")
        XCTAssertEqual(ftParen.artists, "Artist, Guest")

        let bareFeat = build(track: makeTrack(title: "Song feat. Guest"))
        XCTAssertEqual(bareFeat.title, "Song")
        XCTAssertEqual(bareFeat.artists, "Artist, Guest")

        let bareFt = build(track: makeTrack(title: "Song ft. Guest"))
        XCTAssertEqual(bareFt.title, "Song")
        XCTAssertEqual(bareFt.artists, "Artist, Guest")

        let mixedCase = build(track: makeTrack(title: "Song (FEAT. Guest)"))
        XCTAssertEqual(mixedCase.title, "Song")
        XCTAssertEqual(mixedCase.artists, "Artist, Guest")

        let bareMixedCase = build(track: makeTrack(title: "Song FT. Guest"))
        XCTAssertEqual(bareMixedCase.title, "Song")
        XCTAssertEqual(bareMixedCase.artists, "Artist, Guest")

        let multipleArtists = build(track: makeTrack(
            title: "Song (feat. Guest)",
            artists: ["Artist One", "Artist Two"]
        ))
        XCTAssertEqual(multipleArtists.title, "Song")
        XCTAssertEqual(multipleArtists.artists, "Artist One, Artist Two, Guest")

        let noFeature = build(track: makeTrack(title: "Plain Song"))
        XCTAssertEqual(noFeature.title, "Plain Song")
        XCTAssertEqual(noFeature.artists, "Artist")
    }

    func testFeatureSplitWhenArtistsEmpty() {
        let model = build(track: makeTrack(title: "Song (feat. Guest)", artists: []))
        XCTAssertEqual(model.title, "Song")
        XCTAssertEqual(model.artists, "Guest")
    }

    func testFallbacksAndTrim() {
        let blank = build(track: makeTrack(
            title: "   ",
            artists: [],
            album: "   "
        ))
        XCTAssertEqual(blank.title, "Unknown title")
        XCTAssertEqual(blank.artists, "Unknown artist")
        XCTAssertNil(blank.album)

        let blankTitleWithFeature = build(track: makeTrack(
            title: "  (feat. Guest)  ",
            artists: ["Artist"],
            album: "  Album Name  "
        ))
        XCTAssertEqual(blankTitleWithFeature.title, "Unknown title")
        XCTAssertEqual(blankTitleWithFeature.artists, "Artist, Guest")
        XCTAssertEqual(blankTitleWithFeature.album, "Album Name")

        let trimmed = build(track: makeTrack(
            title: "  Song  ",
            artists: ["  Artist  "],
            album: "  Album  "
        ))
        XCTAssertEqual(trimmed.title, "Song")
        XCTAssertEqual(trimmed.artists, "Artist")
        XCTAssertEqual(trimmed.album, "Album")
    }

    func testBrandSiteAndArtwork() {
        let plain = build(track: makeTrack(thumbnailURL: "   "))
        XCTAssertEqual(plain.brandName, "Ryotunes")
        XCTAssertEqual(plain.site, "ryoku.dev")
        XCTAssertNil(plain.artworkURL)

        let withArt = build(track: makeTrack(thumbnailURL: "https://example.com/cover.jpg"))
        XCTAssertEqual(withArt.artworkURL, URL(string: "https://example.com/cover.jpg"))
    }

    // MARK: - Builder: timing, serial, rarity

    func testPositionClampedAndDurationCopied() {
        let track = makeTrack(duration: 200)

        let negative = build(track: track, position: -10)
        XCTAssertEqual(negative.duration, 200)
        XCTAssertEqual(negative.position, 0)

        let past = build(track: track, position: 250)
        XCTAssertEqual(past.duration, 200)
        XCTAssertEqual(past.position, 200)

        let inside = build(track: track, position: 42.5)
        XCTAssertEqual(inside.position, 42.5)
    }

    func testSerialRangeAndExplicitSerial() {
        let track = makeTrack()
        for _ in 0..<50 {
            let model = ShareCardBuilder.build(
                track: track,
                position: 0,
                style: .holo,
                format: .story,
                lyrics: nil,
                plays30d: 0,
                serial: nil
            )
            XCTAssertGreaterThanOrEqual(model.serial, 1)
            XCTAssertLessThanOrEqual(model.serial, 9999)
        }
        let explicit = build(track: track, serial: 123)
        XCTAssertEqual(explicit.serial, 123)
    }

    func testRarityFromPlays() {
        let track = makeTrack()
        XCTAssertEqual(build(track: track, plays30d: 0).rarity, .common)
        XCTAssertEqual(build(track: track, plays30d: 3).rarity, .rare)
        XCTAssertEqual(build(track: track, plays30d: 6).rarity, .epic)
        XCTAssertEqual(build(track: track, plays30d: 12).rarity, .legendary)
        XCTAssertEqual(build(track: track, plays30d: 25).rarity, .mythic)
    }

    func testStyleAndFormatPassedThrough() {
        let model = build(track: makeTrack(), style: .lyrics, format: .wide)
        XCTAssertEqual(model.style, .lyrics)
        XCTAssertEqual(model.format, .wide)
    }

    // MARK: - Builder: lyrics

    private var timedLines: [LyricsLine] {
        [
            LyricsLine(timeMS: 1_000, text: "First line"),
            LyricsLine(timeMS: 5_000, text: "Second line"),
            LyricsLine(timeMS: 9_000, text: "   "),
            LyricsLine(timeMS: 12_000, text: "Fourth line")
        ]
    }

    func testSyncedLyricsCurrentAndNext() {
        let lyrics = makeLyrics(synced: true, lines: timedLines)
        let track = makeTrack(duration: 60)

        // Before the first timed line falls back to the first line.
        let before = build(track: track, position: 0, lyrics: lyrics)
        XCTAssertEqual(before.lyricLine, "First line")
        XCTAssertEqual(before.lyricNextLine, "Second line")

        // Exactly on a boundary selects that line.
        let atSecond = build(track: track, position: 5, lyrics: lyrics)
        XCTAssertEqual(atSecond.lyricLine, "Second line")
        XCTAssertEqual(atSecond.lyricNextLine, "Fourth line")

        // Between lines keeps the last started line; next skips empty line.
        let between = build(track: track, position: 10, lyrics: lyrics)
        XCTAssertEqual(between.lyricLine, "Second line")
        XCTAssertEqual(between.lyricNextLine, "Fourth line")

        // At the last line there is no next line.
        let last = build(track: track, position: 30, lyrics: lyrics)
        XCTAssertEqual(last.lyricLine, "Fourth line")
        XCTAssertNil(last.lyricNextLine)
    }

    func testSyncedLyricsSkipsEmptyTimedLineForCurrent() {
        let lyrics = makeLyrics(synced: true, lines: [
            LyricsLine(timeMS: 0, text: "One"),
            LyricsLine(timeMS: 2_000, text: ""),
            LyricsLine(timeMS: 4_000, text: "Three")
        ])
        let model = build(track: makeTrack(), position: 3, lyrics: lyrics)
        XCTAssertEqual(model.lyricLine, "One")
        XCTAssertEqual(model.lyricNextLine, "Three")
    }

    func testPlainUnsyncedAndAbsentLyricsAreNil() {
        let plain = makeLyrics(synced: false, lines: [
            LyricsLine(timeMS: nil, text: "Plain line one"),
            LyricsLine(timeMS: nil, text: "Plain line two")
        ])
        let plainModel = build(track: makeTrack(), position: 5, lyrics: plain)
        XCTAssertNil(plainModel.lyricLine)
        XCTAssertNil(plainModel.lyricNextLine)

        let unsyncedWithTimes = makeLyrics(synced: false, lines: timedLines)
        let unsyncedModel = build(track: makeTrack(), position: 5, lyrics: unsyncedWithTimes)
        XCTAssertNil(unsyncedModel.lyricLine)
        XCTAssertNil(unsyncedModel.lyricNextLine)

        let absentModel = build(track: makeTrack(), position: 5, lyrics: nil)
        XCTAssertNil(absentModel.lyricLine)
        XCTAssertNil(absentModel.lyricNextLine)

        let syncedButUntimed = makeLyrics(synced: true, lines: [
            LyricsLine(timeMS: nil, text: "No timing")
        ])
        let untimedModel = build(track: makeTrack(), position: 5, lyrics: syncedButUntimed)
        XCTAssertNil(untimedModel.lyricLine)
        XCTAssertNil(untimedModel.lyricNextLine)
    }

    func testLyricSelectionUsesClampedPosition() {
        let lyrics = makeLyrics(synced: true, lines: timedLines)
        let track = makeTrack(duration: 6)
        // Position past duration clamps to 6 s, so "Second line" is current.
        let model = build(track: track, position: 99, lyrics: lyrics)
        XCTAssertEqual(model.position, 6)
        XCTAssertEqual(model.lyricLine, "Second line")
        XCTAssertEqual(model.lyricNextLine, "Fourth line")
    }

    // MARK: - Presenter

    @MainActor
    func testPresenterPresentAndDismiss() {
        let presenter = ShareCardPresenter()
        XCTAssertNil(presenter.request)

        let track = makeTrack(id: "track-present")
        presenter.present(track)
        XCTAssertNotNil(presenter.request)
        XCTAssertEqual(presenter.request?.track, track)
        let firstID = presenter.request?.id
        XCTAssertNotNil(firstID)
        XCTAssertEqual(presenter.request?.track, track)

        presenter.present(track)
        XCTAssertNotEqual(presenter.request?.id, firstID)

        presenter.dismiss()
        XCTAssertNil(presenter.request)
    }

    // MARK: - HistoryStore.playCount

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

    func testPlayCountFiltersByTrackAndSince() throws {
        let db = try AppDatabase.inMemory()
        let store = HistoryStore(db: db)
        let trackA = makeTrack(id: "A")
        let trackB = makeTrack(id: "B")

        let now = Date(timeIntervalSince1970: 1_000_000)
        let old = now.addingTimeInterval(-40 * 86_400)
        let recent = now.addingTimeInterval(-86_400)

        try insertPlay(trackA, at: old, db: db)
        try insertPlay(trackA, at: recent, db: db)
        try insertPlay(trackA, at: now, db: db)
        try insertPlay(trackB, at: now, db: db)

        let since30d = now.addingTimeInterval(-30 * 86_400)
        XCTAssertEqual(store.playCount(trackID: "A", since: since30d), 2)
        XCTAssertEqual(store.playCount(trackID: "B", since: since30d), 1)
        XCTAssertEqual(store.playCount(trackID: "A", since: now), 1)
        XCTAssertEqual(store.playCount(trackID: "A", since: now.addingTimeInterval(1)), 0)
        XCTAssertEqual(store.playCount(trackID: "missing", since: since30d), 0)
        XCTAssertEqual(store.playCount(trackID: "", since: since30d), 0)
    }
}
