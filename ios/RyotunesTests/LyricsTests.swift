import Foundation
import GRDB
import XCTest
@testable import Ryotunes

// MARK: - Stub URLProtocol

/// URLProtocol stub used to exercise `LyricsService` without touching the
/// network. Named differently from the other test stubs so all test files can
/// coexist in the module. Supports an optional delivery delay (asynchronous,
/// so concurrent requests are never serialised by a blocked protocol) which
/// lets tests simulate slow peers and cancellation.
final class LyricsStubURLProtocol: URLProtocol {

    struct Stub {
        let status: Int
        let headers: [String: String]
        let body: Data
        let delay: TimeInterval

        init(
            status: Int = 200,
            headers: [String: String] = [:],
            body: Data = Data(),
            delay: TimeInterval = 0
        ) {
            self.status = status
            self.headers = headers
            self.body = body
            self.delay = delay
        }
    }

    /// Set by each test; reset in `tearDown()`. Tests run serially.
    static var handler: ((URLRequest) throws -> Stub)?
    /// Optional observer called from `stopLoading()` (task cancellation).
    static var onStop: ((URLRequest) -> Void)?

    private let lock = NSLock()
    private var stopped = false

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func markStopped() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = LyricsStubURLProtocol.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let stub: Stub
        do {
            stub = try handler(request)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        if stub.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + stub.delay) { [weak self] in
                self?.deliver(stub)
            }
        } else {
            deliver(stub)
        }
    }

    private func deliver(_ stub: Stub) {
        guard !isStopped else { return }
        let url = request.url ?? URL(string: "https://stub.invalid/")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: stub.status,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        markStopped()
        LyricsStubURLProtocol.onStop?(request)
    }
}

// MARK: - Helpers

private final class LyricsRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    func record(_ request: URLRequest) {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        requests.removeAll()
    }

    func snapshot() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    func count() -> Int {
        snapshot().count
    }

    func urls() -> [URL] {
        snapshot().compactMap { $0.url }
    }
}

private final class LyricsTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        current = start
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

private final class LyricsCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private func lyricsJSON(_ object: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
}

private func lyricsJSON(_ objects: [[String: Any]]) -> Data {
    (try? JSONSerialization.data(withJSONObject: objects)) ?? Data()
}

private func lyricsQueryItems(of url: URL) -> [String: String] {
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    var out: [String: String] = [:]
    for item in components?.queryItems ?? [] {
        out[item.name] = item.value ?? ""
    }
    return out
}

// MARK: - Tests

final class LyricsTests: XCTestCase {

    private var tempDir: URL!
    private var musicRoot: URL!
    private var db: AppDatabase!
    private var log: LyricsRequestLog!
    private var clock: LyricsTestClock!

    private let fixedStart = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LyricsTests-\(UUID().uuidString)", isDirectory: true)
        musicRoot = tempDir.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicRoot, withIntermediateDirectories: true)
        db = try AppDatabase.open(path: tempDir.appendingPathComponent("lyrics-tests.sqlite").path)
        log = LyricsRequestLog()
        clock = LyricsTestClock(fixedStart)
    }

    override func tearDown() {
        LyricsStubURLProtocol.handler = nil
        LyricsStubURLProtocol.onStop = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        super.tearDown()
    }

    // MARK: - Test helpers

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LyricsStubURLProtocol.self]
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }

    private func makeService(
        settings: SettingsStore? = nil,
        youtubeLyrics: (@Sendable (Track) async -> Lyrics?)? = nil
    ) -> LyricsService {
        let clock = self.clock!
        return LyricsService(
            db: db,
            session: makeSession(),
            now: { clock.now() },
            musicRoot: musicRoot,
            settings: settings,
            youtubeLyrics: youtubeLyrics
        )
    }

    private func makeTrack(
        id: String = "sc:track:1",
        title: String = "Never Gonna Give You Up",
        artists: [String] = ["Rick Astley"],
        album: String = "Whenever You Need Somebody",
        duration: Double = 213,
        source: ProviderID = .soundcloud,
        localPath: String? = nil
    ) -> Track {
        Track(
            id: id,
            title: title,
            artists: artists,
            album: album,
            duration: duration,
            source: source,
            localPath: localPath
        )
    }

    private func cachedRow(trackID: String) throws -> (json: String?, fetchedAt: Int64)? {
        let key = "m2:" + trackID
        return try db.dbQueue.read { database in
            guard let row = try Row.fetchOne(
                database,
                sql: "SELECT lyrics_json, fetched_at FROM lyrics_cache WHERE track_id = ?",
                arguments: [key]
            ) else {
                return nil
            }
            let json: String? = row["lyrics_json"]
            let fetchedAt: Int64 = row["fetched_at"]
            return (json, fetchedAt)
        }
    }

    // MARK: - Parser: LRC

    func testLRCParsesStampFormatsAndSkipsMetadata() {
        let text = """
        [ar: Rick Astley]
        [ti:Never Gonna Give You Up]
        [by:someone]
        [00:01]one
        [00:02.5]two
        [00:03.25]three
        [00:04.125]four
        """
        let lyrics = LyricsParser.parseLRC(text, source: "LRCLIB")
        XCTAssertEqual(lyrics.source, "LRCLIB")
        XCTAssertTrue(lyrics.synced)
        XCTAssertFalse(lyrics.instrumental)
        XCTAssertEqual(lyrics.lines.map(\.text), ["one", "two", "three", "four"])
        XCTAssertEqual(lyrics.lines.map(\.timeMS), [1000, 2500, 3250, 4125] as [Int?])
        XCTAssertTrue(lyrics.lines.allSatisfy { $0.endTimeMS == nil && $0.words.isEmpty })
    }

    func testLRCMultipleStampsOffsetEmptyCuesAndStableSort() {
        let text = """
        [offset:+500]
        [00:10.00][00:20.00]chorus
        [00:05.00]verse
        [00:15.00]
        [00:10.00]second chorus
        """
        let lyrics = LyricsParser.parseLRC(text, source: "Test")
        XCTAssertTrue(lyrics.synced)
        // Offset shifts every stamp; equal times keep their original order.
        XCTAssertEqual(lyrics.lines.map(\.text), ["verse", "chorus", "second chorus", "", "chorus"])
        XCTAssertEqual(lyrics.lines.map(\.timeMS), [5500, 10500, 10500, 15500, 20500] as [Int?])
    }

    func testLRCNegativeOffsetClampsAtZero() {
        let text = """
        [offset:-2000]
        [00:01.00]early
        [00:03.00]later
        """
        let lyrics = LyricsParser.parseLRC(text, source: "Test")
        XCTAssertEqual(lyrics.lines.map(\.text), ["early", "later"])
        XCTAssertEqual(lyrics.lines.map(\.timeMS), [0, 1000] as [Int?])
    }

    func testLRCEnhancedWordTimings() {
        let text = "[00:10.00]<00:10.00>Hello <00:10.50>world <00:11.00>again"
        let lyrics = LyricsParser.parseLRC(text, source: "Test")
        XCTAssertEqual(lyrics.lines.count, 1)
        let line = lyrics.lines[0]
        XCTAssertEqual(line.timeMS, 10000)
        XCTAssertNil(line.endTimeMS)
        XCTAssertEqual(line.text, "Hello world again")
        XCTAssertEqual(line.words.map(\.text), ["Hello ", "world ", "again"])
        XCTAssertEqual(line.words.map(\.startMS), [10000, 10500, 11000] as [Int?])
        XCTAssertEqual(line.words.map(\.endMS), [10500, 11000, 11000] as [Int?])
        XCTAssertTrue(lyrics.synced)
    }

    func testLRCCommaStampsAndParenthesizedWords() {
        let text = """
        [1000,2000]line with end
        [00:05.00](0,500)Hello (500,500)world
        """
        let lyrics = LyricsParser.parseLRC(text, source: "Test")
        XCTAssertEqual(lyrics.lines.count, 2)
        XCTAssertEqual(lyrics.lines[0].timeMS, 1000)
        XCTAssertEqual(lyrics.lines[0].endTimeMS, 3000)
        XCTAssertEqual(lyrics.lines[0].text, "line with end")
        let second = lyrics.lines[1]
        XCTAssertEqual(second.text, "Hello world")
        XCTAssertEqual(second.words.map(\.text), ["Hello ", "world"])
        XCTAssertEqual(second.words.map(\.startMS), [5000, 5500] as [Int?])
        XCTAssertEqual(second.words.map(\.endMS), [5500, 6000] as [Int?])
    }

    func testLRCEmptyInputHasNoLines() {
        let lyrics = LyricsParser.parseLRC("", source: "Test")
        XCTAssertFalse(lyrics.synced)
        XCTAssertTrue(lyrics.lines.isEmpty)
    }

    // MARK: - Parser: TTML

    func testTTMLParsesLinesWordsBreaksAndDuration() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:tts="http://www.w3.org/ns/ttml#styling">
          <body dur="215.5s">
            <div>
              <p begin="00:00:10.000" end="00:00:13.000"><span begin="10.0s" end="10.5s">Hello </span><span begin="10.5s" end="11s">world</span><br/>second line</p>
              <p begin="20s" end="22s">Plain line</p>
              <p begin="1500ms" end="2500ms">Millisecond line</p>
              <p begin="01:02.50" end="01:05.00">LRC time</p>
            </div>
          </body>
        </tt>
        """
        let lyrics = try XCTUnwrap(LyricsParser.parseTTML(xml, source: "lrc.red"))
        XCTAssertEqual(lyrics.source, "lrc.red")
        XCTAssertTrue(lyrics.synced)
        XCTAssertFalse(lyrics.instrumental)
        XCTAssertEqual(lyrics.lines.count, 4)
        // Lines are sorted by start time.
        XCTAssertEqual(lyrics.lines.map(\.timeMS), [1500, 10000, 20000, 62500] as [Int?])
        XCTAssertEqual(lyrics.lines.map(\.endTimeMS), [2500, 13000, 22000, 65000] as [Int?])
        XCTAssertEqual(
            lyrics.lines.map(\.text),
            ["Millisecond line", "Hello world\nsecond line", "Plain line", "LRC time"]
        )

        let wordLine = lyrics.lines[1]
        XCTAssertEqual(wordLine.words.count, 2)
        XCTAssertEqual(wordLine.words[0], LyricsWord(text: "Hello ", startMS: 10000, endMS: 10500))
        XCTAssertEqual(wordLine.words[1], LyricsWord(text: "world", startMS: 10500, endMS: 11000))
        XCTAssertTrue(lyrics.lines[0].words.isEmpty)

        XCTAssertEqual(try XCTUnwrap(LyricsParser.ttmlDuration(xml)), 215.5, accuracy: 0.0001)
        XCTAssertEqual(LyricsParser.parseTTMLDocument(xml)?.bodyDuration ?? 0, 215.5, accuracy: 0.0001)

        let fromData = LyricsParser.parseTTML(Data(xml.utf8))
        XCTAssertEqual(fromData?.source, "TTML")
        XCTAssertEqual(fromData?.lines.count, 4)
    }

    func testTTMLMissingLinesAndInstrumentalHelper() {
        XCTAssertNil(LyricsParser.parseTTML("<tt xmlns=\"http://www.w3.org/ns/ttml\"><body dur=\"10s\"></body></tt>"))
        XCTAssertNil(LyricsParser.parseTTML(""))
        XCTAssertNil(LyricsParser.ttmlDuration("<tt><body></body></tt>"))

        let instrumental = LyricsParser.instrumental(source: "LRCLIB")
        XCTAssertEqual(instrumental, Lyrics(source: "LRCLIB", synced: false, instrumental: true, lines: []))
        XCTAssertTrue(instrumental.instrumental)
        XCTAssertFalse(instrumental.synced)
        XCTAssertTrue(instrumental.lines.isEmpty)
    }

    // MARK: - Parser: plain

    func testPlainLyricsTrimAndSyncFlag() {
        let text = "  First line  \nSecond line\t\n\nThird line\r\n"
        let lyrics = LyricsParser.parsePlain(text, source: "LRCLIB")
        XCTAssertEqual(lyrics.source, "LRCLIB")
        XCTAssertFalse(lyrics.synced)
        XCTAssertFalse(lyrics.instrumental)
        XCTAssertEqual(lyrics.lines.map(\.text), ["First line", "Second line", "", "Third line"])
        XCTAssertTrue(lyrics.lines.allSatisfy { $0.timeMS == nil && $0.endTimeMS == nil && $0.words.isEmpty })

        let empty = LyricsParser.parsePlain("   \n\t\n", source: "LRCLIB")
        XCTAssertTrue(empty.lines.isEmpty)
        XCTAssertFalse(empty.synced)
    }

    // MARK: - Matcher

    func testNormalizeFoldsCaseDiacriticsAndPunctuation() {
        XCTAssertEqual(LyricsMatcher.normalize("  Beyoncé — Halo!! (Live) "), "beyonce halo live")
        XCTAssertEqual(LyricsMatcher.normalize("Café\u{0301}"), "cafe")
        XCTAssertEqual(LyricsMatcher.normalize("Ｆｕｌｌｗｉｄｔｈ １２３"), "fullwidth 123")
        XCTAssertEqual(LyricsMatcher.normalize("ﬁre"), "fire")
        XCTAssertEqual(LyricsMatcher.normalize(""), "")
    }

    func testCleanTitleStripsDecorationFeatAndDetectsVariants() {
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song (Official Video)").title, "Song")
        XCTAssertFalse(LyricsMatcher.cleanTitle("Song (Official Video)").variant)
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song [Lyrics] (feat. Guest)").title, "Song")
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song【MV】").title, "Song")
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song (Remastered 2011)").title, "Song")
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song (Live) - Remastered 2011").title, "Song (Live)")
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song ((Official Video))").title, "Song")
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song (Remix (Radio Edit))").title, "Song (Remix (Radio Edit))")
        XCTAssertEqual(LyricsMatcher.cleanTitle("Artist - Topic").title, "Artist")
        XCTAssertEqual(LyricsMatcher.cleanTitle("ArtistVEVO").title, "Artist")
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song ft. Guest").title, "Song")
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song feat Guest").title, "Song")

        let slowed = LyricsMatcher.cleanTitle("Song (Slowed + Reverb)")
        XCTAssertEqual(slowed.title, "Song")
        XCTAssertTrue(slowed.variant)

        let spedUp = LyricsMatcher.cleanTitle("Song sped up")
        XCTAssertEqual(spedUp.title, "Song")
        XCTAssertTrue(spedUp.variant)

        let nightcore = LyricsMatcher.cleanTitle("Song [Nightcore]")
        XCTAssertEqual(nightcore.title, "Song")
        XCTAssertTrue(nightcore.variant)

        let eightD = LyricsMatcher.cleanTitle("Song (8D Audio)")
        XCTAssertEqual(eightD.title, "Song")
        XCTAssertTrue(eightD.variant)

        let daycore = LyricsMatcher.cleanTitle("Song - Daycore")
        XCTAssertEqual(daycore.title, "Song")
        XCTAssertTrue(daycore.variant)

        // "Live" and "Remix" are different recordings, not decoration.
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song (Live)").title, "Song (Live)")
        XCTAssertFalse(LyricsMatcher.cleanTitle("Song (Live)").variant)
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song (Remix)").title, "Song (Remix)")
        XCTAssertEqual(LyricsMatcher.cleanTitle("Song (Speed Up)").title, "Song")
        XCTAssertTrue(LyricsMatcher.cleanTitle("Song (Speed Up)").variant)
        XCTAssertEqual(LyricsMatcher.cleanTitle("【MV】Song").title, "Song")
        let onlyTempo = LyricsMatcher.cleanTitle("Sped Up")
        XCTAssertEqual(onlyTempo.title, "Sped Up")
        XCTAssertFalse(onlyTempo.variant)
    }

    func testArtistsOverlap() {
        XCTAssertTrue(LyricsMatcher.artistsOverlap("Rick Astley", "Rick Astley"))
        XCTAssertTrue(LyricsMatcher.artistsOverlap("Rick Astley, Someone", "rick astley"))
        XCTAssertTrue(LyricsMatcher.artistsOverlap("A & B", "B"))
        XCTAssertTrue(LyricsMatcher.artistsOverlap("A feat. B", "B"))
        XCTAssertTrue(LyricsMatcher.artistsOverlap("A x B", "A"))
        XCTAssertTrue(LyricsMatcher.artistsOverlap("A / B", "B"))
        XCTAssertTrue(LyricsMatcher.artistsOverlap("A with B", "A"))
        XCTAssertTrue(LyricsMatcher.artistsOverlap("Taylor Swift", "TaylorSwift"))
        XCTAssertTrue(LyricsMatcher.artistsOverlap("", "Anyone"))
        XCTAssertTrue(LyricsMatcher.artistsOverlap("Anyone", ""))
        XCTAssertFalse(LyricsMatcher.artistsOverlap("Rick Astley", "Rick Ross"))
        XCTAssertEqual(LyricsMatcher.firstArtist("Rick Astley, Someone & Else"), "Rick Astley")
        XCTAssertEqual(LyricsMatcher.firstArtist("A feat. B"), "A")
        XCTAssertEqual(LyricsMatcher.firstArtist("Solo"), "Solo")
    }

    func testDiceSimilarity() {
        XCTAssertEqual(LyricsMatcher.diceSimilarity("Hello World", "hello world"), 1.0, accuracy: 0.0001)
        XCTAssertEqual(LyricsMatcher.diceSimilarity("abc", "xyz"), 0.0, accuracy: 0.0001)
        XCTAssertEqual(LyricsMatcher.diceSimilarity("", "abc"), 0.0, accuracy: 0.0001)
        XCTAssertGreaterThan(LyricsMatcher.diceSimilarity("never gonna give you up", "never gonna give u up"), 0.72)
        XCTAssertLessThan(LyricsMatcher.diceSimilarity("completely different", "another song entirely"), 0.5)
    }

    func testRetimeScalesLinesAndWordsAndStripsOutOfRange() {
        let lyrics = Lyrics(
            source: "Test",
            synced: true,
            instrumental: false,
            lines: [
                LyricsLine(
                    timeMS: 1000,
                    endTimeMS: 2000,
                    text: "Hi",
                    words: [LyricsWord(text: "Hi", startMS: 1000, endMS: 1500)]
                )
            ]
        )
        let slowed = LyricsMatcher.retime(lyrics, ratio: 1.2)
        XCTAssertEqual(slowed.lines[0].timeMS, 1200)
        XCTAssertEqual(slowed.lines[0].endTimeMS, 2400)
        XCTAssertEqual(slowed.lines[0].words[0].startMS, 1200)
        XCTAssertEqual(slowed.lines[0].words[0].endMS, 1800)
        XCTAssertTrue(slowed.synced)

        let identity = LyricsMatcher.retime(lyrics, ratio: 1.0)
        XCTAssertEqual(identity, lyrics)

        let stripped = LyricsMatcher.retime(lyrics, ratio: 2.0)
        XCTAssertFalse(stripped.synced)
        XCTAssertNil(stripped.lines[0].timeMS)
        XCTAssertNil(stripped.lines[0].endTimeMS)
        XCTAssertTrue(stripped.lines[0].words.isEmpty)
        XCTAssertEqual(stripped.lines[0].text, "Hi")

        let instrumental = LyricsParser.instrumental(source: "LRCLIB")
        XCTAssertEqual(LyricsMatcher.retime(instrumental, ratio: 2.0), instrumental)
    }

    func testMatchSelectsByTitleArtistAndDuration() {
        let query = LyricsQuery(title: "Never Gonna Give You Up", artists: "Rick Astley", duration: 213)
        XCTAssertNotNil(LyricsMatcher.match(
            query: query,
            candidateTitle: "Never Gonna Give You Up",
            artist: "Rick Astley",
            duration: 214
        ))
        XCTAssertNil(LyricsMatcher.match(
            query: query,
            candidateTitle: "Never Gonna Give You Up",
            artist: "Rick Astley",
            duration: 230
        ))
        XCTAssertNil(LyricsMatcher.match(
            query: query,
            candidateTitle: "Another Song",
            artist: "Rick Astley",
            duration: 213
        ))
        XCTAssertNil(LyricsMatcher.match(
            query: query,
            candidateTitle: "Never Gonna Give You Up",
            artist: "Someone Else",
            duration: 213
        ))
        XCTAssertEqual(
            LyricsMatcher.match(query: query, candidateTitle: "Never Gonna Give You Up", artist: "Rick Astley", duration: nil),
            LyricsTiming.asIs
        )
        XCTAssertTrue(LyricsMatcher.matches(
            query: query,
            candidateTitle: "Never Gonna Give You Up",
            artist: "Rick Astley",
            duration: 214
        ))

        let variantQuery = LyricsQuery(title: "Never Gonna Give You Up", artists: "Rick Astley", duration: 260, variant: true)
        let slowed = LyricsMatcher.match(
            query: variantQuery,
            candidateTitle: "Never Gonna Give You Up",
            artist: "Rick Astley",
            duration: 213
        )
        XCTAssertEqual(slowed?.ratio ?? 0, 260.0 / 213.0, accuracy: 0.0001)
        XCTAssertEqual(slowed?.unsynced, false)

        let extreme = LyricsMatcher.match(
            query: LyricsQuery(title: "Never Gonna Give You Up", artists: "Rick Astley", duration: 1000, variant: true),
            candidateTitle: "Never Gonna Give You Up",
            artist: "Rick Astley",
            duration: 213
        )
        XCTAssertEqual(extreme, LyricsTiming(ratio: nil, unsynced: true))
    }

    func testMakeQueryCleansArtistsTitleAndVariant() {
        let plain = LyricsMatcher.makeQuery(
            title: "Never Gonna Give You Up (Official Video)",
            artists: ["Rick Astley - Topic"],
            album: "Whenever You Need Somebody",
            duration: 213
        )
        XCTAssertEqual(plain.title, "Never Gonna Give You Up")
        XCTAssertEqual(plain.artists, "Rick Astley")
        XCTAssertEqual(plain.album, "Whenever You Need Somebody")
        XCTAssertEqual(plain.duration, 213)
        XCTAssertFalse(plain.variant)

        let variant = LyricsMatcher.makeQuery(
            title: "Never Gonna Give You Up (Slowed + Reverb)",
            artists: ["Rick Astley"],
            album: "",
            duration: 260
        )
        XCTAssertEqual(variant.title, "Never Gonna Give You Up")
        XCTAssertTrue(variant.variant)
        XCTAssertNil(variant.album)

        let upload = LyricsMatcher.makeQuery(
            title: "Rick Astley - Never Gonna Give You Up",
            artists: ["Some Uploader"],
            album: "",
            duration: 213
        )
        XCTAssertEqual(upload.title, "Never Gonna Give You Up")
        XCTAssertEqual(upload.artists, "Rick Astley")

        let unknownDuration = LyricsMatcher.makeQuery(title: "Song", artists: [], album: nil, duration: 0)
        XCTAssertNil(unknownDuration.duration)
        XCTAssertEqual(unknownDuration.title, "Song")

        // A fan-channel slowed upload: swap "Artist - Title" and flag the variant.
        let slowedUpload = LyricsMatcher.makeQuery(
            title: "PIXY - LEGACY (slowed + reverb)",
            artists: ["GAJ3K"],
            album: nil,
            duration: 163
        )
        XCTAssertEqual(slowedUpload.title, "LEGACY")
        XCTAssertEqual(slowedUpload.artists, "PIXY")
        XCTAssertTrue(slowedUpload.variant)
    }

    func testPickPrefersNearestNameMatchWithinTolerance() {
        let query = LyricsQuery(title: "Shape of You", artists: "Ed Sheeran", duration: 233)
        let picked = LyricsMatcher.pick(query: query, candidates: [
            LyricsCandidate(title: "Castle on the Hill", artists: "Ed Sheeran", duration: 233),
            LyricsCandidate(title: "Shape of You (DJ Edit)", artists: "Ed Sheeran", duration: 233.2),
            LyricsCandidate(title: "Shape of You", artists: "Ed Sheeran", duration: 231.2),
            LyricsCandidate(title: "shape-of you", artists: "Ed Sheeran", duration: 233.7),
        ])
        XCTAssertEqual(picked?.index, 3)
        XCTAssertEqual(picked?.timing, LyricsTiming.asIs)
        XCTAssertNil(LyricsMatcher.pick(query: query, candidates: [
            LyricsCandidate(title: "Shape of You", artists: "Ed Sheeran", duration: 263),
        ]))
    }

    // MARK: - Service: LRCLIB exact

    func testLRCLIBExactHitParsedAndCached() async throws {
        let log = self.log!
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            guard url.host == "lrclib.net" else {
                return LyricsStubURLProtocol.Stub(status: 404)
            }
            XCTAssertEqual(url.path, "/api/get")
            let query = lyricsQueryItems(of: url)
            XCTAssertEqual(query["track_name"], "Never Gonna Give You Up")
            XCTAssertEqual(query["artist_name"], "Rick Astley")
            XCTAssertEqual(query["album_name"], "Whenever You Need Somebody")
            XCTAssertEqual(query["duration"], "213")
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Ryotunes/1.0.0 (iOS)")
            return LyricsStubURLProtocol.Stub(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: lyricsJSON([
                    "instrumental": false,
                    "syncedLyrics": "[00:01.00]Hello\n[00:03.50]World",
                    "plainLyrics": "Hello\nWorld",
                    "duration": 213,
                ])
            )
        }
        let track = makeTrack()
        let service = makeService()
        let lyrics = await service.lyrics(for: track)

        XCTAssertEqual(lyrics?.source, "LRCLIB")
        XCTAssertEqual(lyrics?.synced, true)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["Hello", "World"])
        XCTAssertEqual(lyrics?.lines.map(\.timeMS), [1000, 3500] as [Int?])

        let row = try XCTUnwrap(cachedRow(trackID: track.id))
        let json = try XCTUnwrap(row.json)
        let cached = try JSONDecoder().decode(Lyrics.self, from: Data(json.utf8))
        XCTAssertEqual(cached, lyrics)
        XCTAssertEqual(row.fetchedAt, Int64(clock.now().timeIntervalSince1970))
    }

    func testLRCLIBPlainLyricsUsedWhenSyncedIsAbsent() async throws {
        LyricsStubURLProtocol.handler = { request in
            let url = request.url!
            if url.host == "lrclib.net" && url.path == "/api/get" {
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON(["plainLyrics": "Plain line one\nPlain line two"])
                )
            }
            return LyricsStubURLProtocol.Stub(status: 500)
        }
        let service = makeService()
        let lyrics = await service.lyrics(for: makeTrack(id: "sc:track:plain"))
        XCTAssertEqual(lyrics?.source, "LRCLIB")
        XCTAssertEqual(lyrics?.synced, false)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["Plain line one", "Plain line two"])
    }

    func testLRCLIBInstrumentalResult() async throws {
        LyricsStubURLProtocol.handler = { request in
            let url = request.url!
            if url.host == "lrclib.net" && url.path == "/api/get" {
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON([
                        "instrumental": true,
                        "syncedLyrics": NSNull(),
                        "plainLyrics": NSNull(),
                    ])
                )
            }
            return LyricsStubURLProtocol.Stub(status: 500)
        }
        let service = makeService()
        let lyrics = await service.lyrics(for: makeTrack(id: "sc:track:instrumental"))
        XCTAssertEqual(lyrics?.source, "LRCLIB")
        XCTAssertEqual(lyrics?.instrumental, true)
        XCTAssertEqual(lyrics?.synced, false)
        XCTAssertTrue((lyrics?.lines ?? []).isEmpty)
    }

    func testVariantTrackOmitsDurationAndRetimesSyncedLyrics() async throws {
        let log = self.log!
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            if url.host == "lrclib.net" && url.path == "/api/get" {
                let query = lyricsQueryItems(of: url)
                XCTAssertEqual(query["track_name"], "Never Gonna Give You Up")
                XCTAssertNil(query["duration"])
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON([
                        "syncedLyrics": "[00:10.00]Line one\n[00:20.00]Line two",
                        "duration": 200,
                    ])
                )
            }
            return LyricsStubURLProtocol.Stub(status: 500)
        }
        let track = makeTrack(
            id: "sc:track:slowed",
            title: "Never Gonna Give You Up (Slowed + Reverb)",
            artists: ["Rick Astley"],
            album: "",
            duration: 240
        )
        let service = makeService()
        let lyrics = await service.lyrics(for: track)
        XCTAssertEqual(lyrics?.source, "LRCLIB")
        XCTAssertEqual(lyrics?.synced, true)
        XCTAssertEqual(lyrics?.lines.map(\.timeMS), [12000, 24000] as [Int?])
    }

    // MARK: - Service: lrc.red

    func testLRCredTTMLHitAfterLRCLIB404() async throws {
        let log = self.log!
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body dur="213s"><div><p begin="1s" end="3s"><span begin="1s" end="1.5s">Never </span><span begin="1.5s" end="3s">gonna</span></p></div></body></tt>
        """
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            switch (url.host ?? "", url.path) {
            case ("lrclib.net", "/api/get"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrc.red", "/search.json"):
                XCTAssertEqual(lyricsQueryItems(of: url)["q"], "Never Gonna Give You Up Rick Astley")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
                XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Ryotunes/1.0.0 (iOS)")
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: lyricsJSON([
                        "hits": ([
                            [
                                "isrc": "GBARL9300135",
                                "title": "Never Gonna Give You Up",
                                "artist": "Rick Astley",
                                "album": "Whenever You Need Somebody",
                                "duration": 213,
                            ]
                        ] as [[String: Any]])
                    ])
                )
            case ("lrc.red", "/s/GBARL9300135.ttml"):
                XCTAssertTrue((request.value(forHTTPHeaderField: "Accept") ?? "").contains("ttml"))
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    headers: ["Content-Type": "application/ttml+xml"],
                    body: Data(ttml.utf8)
                )
            default:
                XCTFail("unexpected request \(url)")
                return LyricsStubURLProtocol.Stub(status: 500)
            }
        }
        let track = makeTrack(album: "", duration: 213)
        let service = makeService()
        let lyrics = await service.lyrics(for: track)

        XCTAssertEqual(lyrics?.source, "lrc.red")
        XCTAssertEqual(lyrics?.synced, true)
        XCTAssertEqual(lyrics?.lines.count, 1)
        XCTAssertEqual(lyrics?.lines.first?.text, "Never gonna")
        XCTAssertEqual(lyrics?.lines.first?.words.map(\.text), ["Never ", "gonna"])
        XCTAssertEqual(lyrics?.lines.first?.words.map(\.startMS), [1000, 1500] as [Int?])
        XCTAssertEqual(lyrics?.lines.first?.words.map(\.endMS), [1500, 3000] as [Int?])

        let row = try XCTUnwrap(cachedRow(trackID: track.id))
        XCTAssertNotNil(row.json)
        XCTAssertFalse(log.urls().contains { $0.path == "/s/GBARL9300135.lrc" })
    }

    func testLRCredRanksHitsAndFallsBackToLRC() async throws {
        let log = self.log!
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            switch (url.host ?? "", url.path) {
            case ("lrclib.net", "/api/get"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrc.red", "/search.json"):
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON([
                        "hits": ([
                            ["isrc": "bad", "title": "Never Gonna Give You Up", "artist": "Rick Astley", "duration": 213],
                            ["isrc": "GBARL9300135", "title": "Never Gonna Give You Up", "artist": "Somebody Else", "duration": 213],
                            ["isrc": "GBARL9300135", "title": "Never Gonna Give You Up (Live)", "artist": "Rick Astley", "duration": 213],
                            ["isrc": "GBARL9300135", "title": "Never Gonna Give You Up", "artist": "Rick Astley", "duration": 240],
                            ["isrc": "USRC17607839", "title": "Never Gonna Give U Up", "artist": "Rick Astley", "duration": 214, "byModel": true],
                            ["isrc": "GBARL9300135", "title": "Never Gonna Give You Up", "artist": "Rick Astley", "album": "Whenever You Need Somebody", "duration": 213],
                            ["isrc": "GBARL9300136", "title": "Never Gonna Give You Up", "artist": "Rick Astley", "album": "Some Other Album", "duration": 214],
                        ] as [[String: Any]])
                    ])
                )
            case ("lrc.red", "/s/GBARL9300135.ttml"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrc.red", "/s/GBARL9300135.lrc"):
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    headers: ["Content-Type": "text/plain"],
                    body: Data("[00:01.00]Fallback LRC line".utf8)
                )
            default:
                XCTFail("unexpected request \(url)")
                return LyricsStubURLProtocol.Stub(status: 500)
            }
        }
        let track = makeTrack(album: "Whenever You Need Somebody", duration: 213)
        let service = makeService()
        let lyrics = await service.lyrics(for: track)

        XCTAssertEqual(lyrics?.source, "lrc.red")
        XCTAssertEqual(lyrics?.synced, true)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["Fallback LRC line"])
        XCTAssertEqual(lyrics?.lines.map(\.timeMS), [1000] as [Int?])
        // The exact-title, non-byModel, album-matching hit is tried first.
        let lrcRequests = log.urls().filter { $0.host == "lrc.red" && $0.path.hasPrefix("/s/") }
        XCTAssertEqual(lrcRequests.first?.path, "/s/GBARL9300135.ttml")
        XCTAssertEqual(lrcRequests.map(\.path), ["/s/GBARL9300135.ttml", "/s/GBARL9300135.lrc"])
    }

    func testLRCredHitWithNoFilesFallsThroughToNegativeCache() async throws {
        LyricsStubURLProtocol.handler = { request in
            let url = request.url!
            switch (url.host ?? "", url.path) {
            case ("lrclib.net", "/api/get"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrc.red", "/search.json"):
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON([
                        "hits": ([
                            ["isrc": "GBARL9300135", "title": "Never Gonna Give You Up", "artist": "Rick Astley", "duration": 213]
                        ] as [[String: Any]])
                    ])
                )
            case ("lrc.red", "/s/GBARL9300135.ttml"), ("lrc.red", "/s/GBARL9300135.lrc"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrclib.net", "/api/search"):
                return LyricsStubURLProtocol.Stub(status: 200, body: Data("[]".utf8))
            default:
                XCTFail("unexpected request \(url)")
                return LyricsStubURLProtocol.Stub(status: 500)
            }
        }
        let track = makeTrack(id: "sc:track:lrc-red-miss", album: "", duration: 213)
        let service = makeService()
        let lyrics = await service.lyrics(for: track)
        XCTAssertNil(lyrics)
        let row = try XCTUnwrap(cachedRow(trackID: track.id))
        XCTAssertNil(row.json)
    }

    // MARK: - Service: tier 1 race

    func testTier1RaceLRCLIBSyncedBeatsSlowLRCredPlain() async throws {
        let log = self.log!
        let stopped = LyricsRequestLog()
        LyricsStubURLProtocol.onStop = { request in
            stopped.record(request)
        }
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            switch (url.host ?? "", url.path) {
            case ("lrclib.net", "/api/get"):
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON([
                        "instrumental": false,
                        "syncedLyrics": "[00:01.00]Synced from LRCLIB",
                        "duration": 213,
                    ]),
                    delay: 0.4
                )
            case ("lrc.red", "/search.json"):
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON([
                        "hits": ([
                            ["isrc": "GBARL9300135", "title": "Never Gonna Give You Up", "artist": "Rick Astley", "duration": 213]
                        ] as [[String: Any]])
                    ])
                )
            case ("lrc.red", "/s/GBARL9300135.ttml"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrc.red", "/s/GBARL9300135.lrc"):
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: Data("[00:01.00]Plain from slow lrc.red".utf8),
                    delay: 3.0
                )
            default:
                XCTFail("unexpected request \(url)")
                return LyricsStubURLProtocol.Stub(status: 500)
            }
        }
        let track = makeTrack(id: "sc:track:race")
        let service = makeService()
        let started = Date()
        let lyrics = await service.lyrics(for: track)
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(lyrics?.source, "LRCLIB")
        XCTAssertEqual(lyrics?.synced, true)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["Synced from LRCLIB"])
        XCTAssertLessThan(elapsed, 2.0, "winning peer should cancel the slow lrc.red request")
        XCTAssertTrue(
            stopped.urls().contains { $0.host == "lrc.red" },
            "the in-flight lrc.red request should have been cancelled"
        )
    }

    // MARK: - Service: tier 2 fuzzy search

    func testFuzzySearchFallbackWhenExactMisses() async throws {
        let log = self.log!
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            switch (url.host ?? "", url.path) {
            case ("lrclib.net", "/api/get"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrc.red", "/search.json"):
                return LyricsStubURLProtocol.Stub(status: 200, body: lyricsJSON(["hits": [[String: Any]]()]))
            case ("lrclib.net", "/api/search"):
                let query = lyricsQueryItems(of: url)
                XCTAssertEqual(query["track_name"], "Never Gonna Give You Up")
                XCTAssertEqual(query["artist_name"], "Rick Astley")
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON([
                        [
                            "trackName": "Never Gonna Give You Up",
                            "artistName": "Rick Astley",
                            "duration": 213,
                            "syncedLyrics": NSNull(),
                            "plainLyrics": "Plain result",
                        ],
                        [
                            "trackName": "Never Gonna Give You Up",
                            "artistName": "Rick Astley",
                            "duration": 214,
                            "syncedLyrics": "[00:02.00]Fuzzy synced",
                            "plainLyrics": "Ignored",
                            "instrumental": false,
                        ],
                    ])
                )
            default:
                XCTFail("unexpected request \(url)")
                return LyricsStubURLProtocol.Stub(status: 500)
            }
        }
        let track = makeTrack(id: "sc:track:fuzzy")
        let service = makeService()
        let lyrics = await service.lyrics(for: track)
        XCTAssertEqual(lyrics?.source, "LRCLIB")
        XCTAssertEqual(lyrics?.synced, true)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["Fuzzy synced"])
        XCTAssertEqual(lyrics?.lines.map(\.timeMS), [2000] as [Int?])
    }

    // MARK: - Service: local files

    func testLocalTrackReadsLRCSidecar() async throws {
        let audio = musicRoot.appendingPathComponent("01 Song.m4a")
        try Data("audio".utf8).write(to: audio)
        let lrc = musicRoot.appendingPathComponent("01 Song.lrc")
        try Data("[00:01.00]Local line\n[00:02.50]Second local line".utf8).write(to: lrc)

        let track = makeTrack(
            id: "LOCAL:01 Song.m4a",
            title: "Song",
            artists: ["Artist"],
            album: "Album",
            duration: 120,
            source: .local,
            localPath: "01 Song.m4a"
        )
        let service = makeService()
        let lyrics = await service.lyrics(for: track)
        XCTAssertEqual(lyrics?.source, "Local file")
        XCTAssertEqual(lyrics?.synced, true)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["Local line", "Second local line"])
        XCTAssertEqual(lyrics?.lines.map(\.timeMS), [1000, 2500] as [Int?])
        XCTAssertEqual(log.count(), 0)
    }

    func testLocalTrackReadsPlainTextSidecarFromLocalID() async throws {
        let directory = musicRoot.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let audio = directory.appendingPathComponent("02 Song.mp3")
        try Data("audio".utf8).write(to: audio)
        let txt = directory.appendingPathComponent("02 Song.txt")
        try Data("Plain first line\r\nPlain second line  \r\n".utf8).write(to: txt)

        let track = makeTrack(
            id: "LOCAL:Sub/02 Song.mp3",
            title: "Song",
            artists: ["Artist"],
            album: "",
            duration: 100,
            source: .local,
            localPath: nil
        )
        let service = makeService()
        let lyrics = await service.lyrics(for: track)
        XCTAssertEqual(lyrics?.source, "Local file")
        XCTAssertEqual(lyrics?.synced, false)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["Plain first line", "Plain second line"])
    }

    func testLocalLRCSidecarWithoutTimestampsParsesAsPlain() async throws {
        let audio = musicRoot.appendingPathComponent("03 Song.flac")
        try Data("audio".utf8).write(to: audio)
        let lrc = musicRoot.appendingPathComponent("03 Song.lrc")
        try Data("No timestamps here\nJust plain words".utf8).write(to: lrc)

        let track = makeTrack(
            id: "LOCAL:03 Song.flac",
            title: "Song",
            artists: ["Artist"],
            album: "",
            duration: 90,
            source: .local,
            localPath: "03 Song.flac"
        )
        let service = makeService()
        let lyrics = await service.lyrics(for: track)
        XCTAssertEqual(lyrics?.source, "Local file")
        XCTAssertEqual(lyrics?.synced, false)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["No timestamps here", "Just plain words"])
    }

    // MARK: - Service: cache

    func testCacheHitAvoidsNetworkAndPositiveRowsNeverExpire() async throws {
        let log = self.log!
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            if url.host == "lrclib.net" && url.path == "/api/get" {
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON(["syncedLyrics": "[00:01.00]Cached line"])
                )
            }
            return LyricsStubURLProtocol.Stub(status: 500)
        }
        let track = makeTrack(id: "sc:track:cache")
        let service = makeService()
        let first = await service.lyrics(for: track)
        XCTAssertEqual(first?.lines.map(\.text), ["Cached line"])
        XCTAssertGreaterThan(log.count(), 0)

        log.reset()
        let second = await service.lyrics(for: track)
        XCTAssertEqual(second, first)
        XCTAssertEqual(log.count(), 0)

        // Positive rows never expire.
        clock.advance(72 * 3600)
        log.reset()
        let third = await service.lyrics(for: track)
        XCTAssertEqual(third, first)
        XCTAssertEqual(log.count(), 0)
    }

    func testNegativeCacheTTLAndRefetchAfter24Hours() async throws {
        let log = self.log!
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            switch (url.host ?? "", url.path) {
            case ("lrclib.net", "/api/get"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrc.red", "/search.json"):
                return LyricsStubURLProtocol.Stub(status: 200, body: lyricsJSON(["hits": [[String: Any]]()]))
            case ("lrclib.net", "/api/search"):
                return LyricsStubURLProtocol.Stub(status: 200, body: Data("[]".utf8))
            default:
                XCTFail("unexpected request \(url)")
                return LyricsStubURLProtocol.Stub(status: 500)
            }
        }
        let track = makeTrack(id: "sc:track:negative")
        let service = makeService()

        let first = await service.lyrics(for: track)
        XCTAssertNil(first)
        let row = try XCTUnwrap(cachedRow(trackID: track.id))
        XCTAssertNil(row.json)
        XCTAssertEqual(row.fetchedAt, Int64(clock.now().timeIntervalSince1970))
        let requestsAfterFirst = log.count()
        XCTAssertGreaterThan(requestsAfterFirst, 0)

        // Fresh negative row: nil without touching the network.
        log.reset()
        clock.advance(3600)
        let second = await service.lyrics(for: track)
        XCTAssertNil(second)
        XCTAssertEqual(log.count(), 0)

        // Past 24 h: the miss expired and the sources are asked again.
        log.reset()
        clock.advance(24 * 3600)
        let third = await service.lyrics(for: track)
        XCTAssertNil(third)
        XCTAssertGreaterThan(log.count(), 0)
        let refreshed = try XCTUnwrap(cachedRow(trackID: track.id))
        XCTAssertEqual(refreshed.fetchedAt, Int64(clock.now().timeIntervalSince1970))
    }

    func testNetworkErrorReturnsNilWithoutNegativeCache() async throws {
        let log = self.log!
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            throw URLError(.notConnectedToInternet)
        }
        let track = makeTrack(id: "sc:track:offline")
        let service = makeService()
        let lyrics = await service.lyrics(for: track)
        XCTAssertNil(lyrics)
        XCTAssertNil(try cachedRow(trackID: track.id))
        XCTAssertGreaterThan(log.count(), 0)
    }

    func testRateLimitRetryAfterBacksOffSubsequentCalls() async throws {
        let log = self.log!
        let attempts = LyricsCounter()
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            switch (url.host ?? "", url.path) {
            case ("lrclib.net", "/api/get"):
                if attempts.increment() == 1 {
                    return LyricsStubURLProtocol.Stub(
                        status: 429,
                        headers: ["Retry-After": "30"]
                    )
                }
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON(["syncedLyrics": "[00:01.00]After retry"])
                )
            case ("lrc.red", "/search.json"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrclib.net", "/api/search"):
                return LyricsStubURLProtocol.Stub(status: 200, body: Data("[]".utf8))
            default:
                XCTFail("unexpected request \(url)")
                return LyricsStubURLProtocol.Stub(status: 500)
            }
        }
        let track = makeTrack(id: "sc:track:ratelimit")
        let service = makeService()

        // First call: LRCLIB 429s, lrc.red has nothing. A transient error is
        // not a definitive miss, so nothing is cached.
        let first = await service.lyrics(for: track)
        XCTAssertNil(first)
        XCTAssertNil(try cachedRow(trackID: track.id))

        // While cooling down, LRCLIB is not contacted again.
        log.reset()
        let second = await service.lyrics(for: track)
        XCTAssertNil(second)
        XCTAssertEqual(log.urls().filter { $0.host == "lrclib.net" }.count, 0)

        // After the Retry-After delay the next call succeeds.
        clock.advance(31)
        log.reset()
        let third = await service.lyrics(for: track)
        XCTAssertEqual(third?.source, "LRCLIB")
        XCTAssertEqual(third?.lines.map(\.text), ["After retry"])
    }

    // MARK: - Migration v2

    func testMigrationV2CreatesLyricsCacheAndIsIdempotent() throws {
        let tables = try db.dbQueue.read { database in
            try String.fetchAll(database, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        XCTAssertTrue(tables.contains("lyrics_cache"))
        for table in ["settings", "local_tracks", "plays", "local_playlists", "local_playlist_tracks"] {
            XCTAssertTrue(tables.contains(table), "missing table \(table)")
        }

        let columns = try db.dbQueue.read { database in
            try Row.fetchAll(database, sql: "PRAGMA table_info(lyrics_cache)").map { (row: Row) -> String in
                row["name"]
            }
        }
        XCTAssertEqual(columns, ["track_id", "lyrics_json", "fetched_at"])

        // Re-running migrations is a no-op.
        XCTAssertNoThrow(try db.migrate())
        XCTAssertNoThrow(try db.migrate())

        // The cache table accepts a positive row and a negative row.
        try db.dbQueue.write { database in
            try database.execute(
                sql: "INSERT OR REPLACE INTO lyrics_cache (track_id, lyrics_json, fetched_at) VALUES (?, ?, ?)",
                arguments: ["m2:a", "{}", 1]
            )
            let negative: String? = nil
            try database.execute(
                sql: "INSERT OR REPLACE INTO lyrics_cache (track_id, lyrics_json, fetched_at) VALUES (?, ?, ?)",
                arguments: ["m2:b", negative, 2]
            )
        }
        let count = try db.dbQueue.read { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM lyrics_cache")
        }
        XCTAssertEqual(count, 2)
    }

    func testUpgradeFromV1AppliesV2Migration() throws {
        let path = tempDir.appendingPathComponent("upgrade.sqlite").path
        do {
            let queue = try DatabaseQueue(path: path)
            var legacy = DatabaseMigrator()
            legacy.registerMigration("v1") { database in
                try database.execute(sql: "CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
                try database.execute(sql: "INSERT INTO settings (key, value) VALUES ('volume', '55')")
            }
            try legacy.migrate(queue)
        }

        let upgraded = try AppDatabase.open(path: path)
        let tables = try upgraded.dbQueue.read { database in
            try String.fetchAll(database, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        XCTAssertTrue(tables.contains("lyrics_cache"))
        XCTAssertTrue(tables.contains("settings"))

        let volume = try upgraded.dbQueue.read { database in
            try String.fetchOne(database, sql: "SELECT value FROM settings WHERE key = 'volume'")
        }
        XCTAssertEqual(volume, "55")
        XCTAssertNoThrow(try upgraded.migrate())

        try upgraded.dbQueue.write { database in
            try database.execute(
                sql: "INSERT INTO lyrics_cache (track_id, lyrics_json, fetched_at) VALUES (?, ?, ?)",
                arguments: ["m2:upgrade", "null", 1]
            )
        }
        let count = try upgraded.dbQueue.read { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM lyrics_cache")
        }
        XCTAssertEqual(count, 1)
    }

    // MARK: - Pass 8: romanization output and raw cache

    func testRomanizationAppliedOnOutputButCacheStoresRawLyrics() async throws {
        let log = self.log!
        let settings = SettingsStore(db: db)
        try settings.setBool(true, for: "lyrics_romanize")
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            if url.host == "lrclib.net" && url.path == "/api/get" {
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON([
                        "syncedLyrics": "[00:01.00]안녕하세요\n[00:02.00]Hello",
                        "duration": 213,
                    ])
                )
            }
            return LyricsStubURLProtocol.Stub(status: 500)
        }
        let track = makeTrack(id: "sc:track:romanize")
        let lyrics = await makeService(settings: settings).lyrics(for: track)

        XCTAssertEqual(lyrics?.lines.map(\.text), ["안녕하세요", "Hello"])
        XCTAssertEqual(lyrics?.lines[0].romanized, "annyeonghaseyo")
        XCTAssertNil(lyrics?.lines[1].romanized)

        let row = try XCTUnwrap(cachedRow(trackID: track.id))
        let json = try XCTUnwrap(row.json)
        XCTAssertFalse(json.contains("romanized"), "cache must store raw lyrics only")
        let cached = try JSONDecoder().decode(Lyrics.self, from: Data(json.utf8))
        XCTAssertNil(cached.lines[0].romanized)
        XCTAssertEqual(cached.lines.map(\.text), ["안녕하세요", "Hello"])

        // Turning romanization off reads the same cached raw document.
        try settings.setBool(false, for: "lyrics_romanize")
        log.reset()
        let raw = await makeService(settings: settings).lyrics(for: track)
        XCTAssertEqual(raw, cached)
        XCTAssertNil(raw?.lines[0].romanized)
        XCTAssertEqual(log.count(), 0)
    }

    func testCachedJSONWithoutRomanizedKeyDecodesNil() throws {
        let json = #"{"source":"LRCLIB","synced":true,"instrumental":false,"lines":[{"timeMS":1000,"text":"Hello","words":[]}]}"#
        let decoded = try JSONDecoder().decode(Lyrics.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.lines.map(\.text), ["Hello"])
        XCTAssertNil(decoded.lines[0].romanized)
    }

    // MARK: - Pass 8: YouTube Music lyrics tier

    func testYouTubeSyncedTierWinsBeforeFuzzySearchAndCaches() async throws {
        let log = self.log!
        let calls = LyricsCounter()
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            switch (url.host ?? "", url.path) {
            case ("lrclib.net", "/api/get"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrc.red", "/search.json"):
                return LyricsStubURLProtocol.Stub(status: 200, body: lyricsJSON(["hits": [[String: Any]]()]))
            case ("lrclib.net", "/api/search"):
                XCTFail("fuzzy search should not run when YouTube has synced lyrics")
                return LyricsStubURLProtocol.Stub(status: 500)
            default:
                XCTFail("unexpected request \(url)")
                return LyricsStubURLProtocol.Stub(status: 500)
            }
        }
        let ytLyrics = Lyrics(
            source: "YouTube Music",
            synced: true,
            lines: [LyricsLine(timeMS: 1_000, text: "YT synced")]
        )
        let track = makeTrack(id: "yt:synced", source: .youtube)
        let service = makeService(youtubeLyrics: { _ in
            _ = calls.increment()
            return ytLyrics
        })
        let lyrics = await service.lyrics(for: track)

        XCTAssertEqual(calls.current(), 1)
        XCTAssertEqual(lyrics?.source, "YouTube Music")
        XCTAssertEqual(lyrics?.synced, true)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["YT synced"])
        let cached = try XCTUnwrap(cachedRow(trackID: track.id))
        XCTAssertNotNil(cached.json)
        XCTAssertFalse(log.urls().contains { $0.path == "/api/search" })
    }

    func testYouTubePlainKeptAsFallbackAfterFuzzySearch() async throws {
        let log = self.log!
        let calls = LyricsCounter()
        LyricsStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url!
            switch (url.host ?? "", url.path) {
            case ("lrclib.net", "/api/get"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrc.red", "/search.json"):
                return LyricsStubURLProtocol.Stub(status: 200, body: lyricsJSON(["hits": [[String: Any]]()]))
            case ("lrclib.net", "/api/search"):
                return LyricsStubURLProtocol.Stub(status: 200, body: Data("[]".utf8))
            default:
                XCTFail("unexpected request \(url)")
                return LyricsStubURLProtocol.Stub(status: 500)
            }
        }
        let ytLyrics = Lyrics(
            source: "YouTube Music",
            synced: false,
            lines: [LyricsLine(text: "YT plain")]
        )
        let track = makeTrack(id: "yt:plain", source: .youtube)
        let service = makeService(youtubeLyrics: { _ in
            _ = calls.increment()
            return ytLyrics
        })
        let lyrics = await service.lyrics(for: track)

        XCTAssertEqual(calls.current(), 1)
        XCTAssertEqual(lyrics?.source, "YouTube Music")
        XCTAssertEqual(lyrics?.synced, false)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["YT plain"])
        XCTAssertTrue(log.urls().contains { $0.path == "/api/search" })
    }

    func testTier1PlainPreferredOverYouTubePlain() async throws {
        let calls = LyricsCounter()
        LyricsStubURLProtocol.handler = { request in
            let url = request.url!
            switch (url.host ?? "", url.path) {
            case ("lrclib.net", "/api/get"):
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON(["plainLyrics": "LRCLIB plain"])
                )
            case ("lrc.red", "/search.json"):
                return LyricsStubURLProtocol.Stub(status: 200, body: lyricsJSON(["hits": [[String: Any]]()]))
            case ("lrclib.net", "/api/search"):
                return LyricsStubURLProtocol.Stub(status: 200, body: Data("[]".utf8))
            default:
                XCTFail("unexpected request \(url)")
                return LyricsStubURLProtocol.Stub(status: 500)
            }
        }
        let ytLyrics = Lyrics(
            source: "YouTube Music",
            synced: false,
            lines: [LyricsLine(text: "YT plain")]
        )
        let track = makeTrack(id: "yt:tier1plain", source: .youtube)
        let service = makeService(youtubeLyrics: { _ in
            _ = calls.increment()
            return ytLyrics
        })
        let lyrics = await service.lyrics(for: track)

        XCTAssertEqual(calls.current(), 1)
        XCTAssertEqual(lyrics?.source, "LRCLIB")
        XCTAssertEqual(lyrics?.lines.map(\.text), ["LRCLIB plain"])
    }

    func testYouTubeTierOnlyRunsForYouTubeWhenTier1HasNoTimedResult() async throws {
        let calls = LyricsCounter()
        LyricsStubURLProtocol.handler = { request in
            let url = request.url!
            switch (url.host ?? "", url.path) {
            case ("lrclib.net", "/api/get"):
                return LyricsStubURLProtocol.Stub(status: 404)
            case ("lrc.red", "/search.json"):
                return LyricsStubURLProtocol.Stub(status: 200, body: lyricsJSON(["hits": [[String: Any]]()]))
            case ("lrclib.net", "/api/search"):
                return LyricsStubURLProtocol.Stub(status: 200, body: Data("[]".utf8))
            default:
                return LyricsStubURLProtocol.Stub(status: 500)
            }
        }
        let ytLyrics = Lyrics(
            source: "YouTube Music",
            synced: true,
            lines: [LyricsLine(timeMS: 1_000, text: "YT synced")]
        )
        let youtubeLyrics: @Sendable (Track) async -> Lyrics? = { _ in
            _ = calls.increment()
            return ytLyrics
        }

        // A non-YouTube track never asks the YouTube closure.
        let soundcloud = makeTrack(id: "sc:track:no-youtube")
        let scService = makeService(youtubeLyrics: youtubeLyrics)
        let scResult = await scService.lyrics(for: soundcloud)
        XCTAssertNil(scResult)
        XCTAssertEqual(calls.current(), 0)

        // A tier-1 timed hit wins before the YouTube tier.
        LyricsStubURLProtocol.handler = { request in
            let url = request.url!
            if url.host == "lrclib.net" && url.path == "/api/get" {
                return LyricsStubURLProtocol.Stub(
                    status: 200,
                    body: lyricsJSON(["syncedLyrics": "[00:01.00]Tier one"])
                )
            }
            return LyricsStubURLProtocol.Stub(status: 500)
        }
        let youtube = makeTrack(id: "yt:tier1timed", source: .youtube)
        let ytService = makeService(youtubeLyrics: youtubeLyrics)
        let lyrics = await ytService.lyrics(for: youtube)
        XCTAssertEqual(lyrics?.source, "LRCLIB")
        XCTAssertEqual(lyrics?.lines.map(\.text), ["Tier one"])
        XCTAssertEqual(calls.current(), 0)
    }
}
