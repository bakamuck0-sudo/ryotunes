import Foundation
import GRDB
import XCTest
@testable import Ryotunes

// MARK: - Stub URLProtocol

/// URLProtocol stub used to exercise `DownloadManager` without touching the
/// network. Named differently from the other test stubs so all test files can
/// coexist in the module.
final class DownloadStubURLProtocol: URLProtocol {

    struct Stub {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private static let lock = NSLock()
    private static var _handler: ((URLRequest) throws -> Stub)?
    private static var _requests: [URLRequest] = []

    /// Set by each test; reset in `tearDown()`. Tests run serially.
    static var handler: ((URLRequest) throws -> Stub)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _handler
        }
        set {
            lock.lock()
            _handler = newValue
            lock.unlock()
        }
    }

    static func reset() {
        lock.lock()
        _handler = nil
        _requests = []
        lock.unlock()
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    static var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _requests.count
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        DownloadStubURLProtocol.lock.lock()
        DownloadStubURLProtocol._requests.append(request)
        let handler = DownloadStubURLProtocol._handler
        DownloadStubURLProtocol.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let stub = try handler(request)
            let url = request.url ?? URL(string: "https://stub.invalid/")!
            var headers = stub.headers
            if headers["Content-Length"] == nil {
                headers["Content-Length"] = String(stub.body.count)
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !stub.body.isEmpty {
                client?.urlProtocol(self, didLoad: stub.body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - Resolve counter

/// Thread-safe counter proving whether/how often the injected resolver ran.
private final class DownloadResolveCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    @discardableResult
    func increment() -> Int {
        lock.lock()
        value += 1
        let current = value
        lock.unlock()
        return current
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

// MARK: - Tests

final class DownloadTests: XCTestCase {

    private var tempDirs: [URL] = []

    override func tearDown() {
        DownloadStubURLProtocol.reset()
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs = []
        super.tearDown()
    }

    // MARK: - Fixtures and helpers

    private func makeTempDirectory(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ryotunes-download-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirs.append(url)
        return url
    }

    private func makeStore(
        _ label: String = "store"
    ) throws -> (db: AppDatabase, downloadsRoot: URL, store: DownloadStore) {
        let root = try makeTempDirectory(label)
        let db = try AppDatabase.open(path: root.appendingPathComponent("ryotunes.sqlite").path)
        let downloadsRoot = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)
        let store = DownloadStore(db: db, downloadsRoot: downloadsRoot)
        return (db, downloadsRoot, store)
    }

    private func makeStubbedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadStubURLProtocol.self]
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }

    private func makeTrack(
        _ id: String,
        title: String? = nil,
        source: ProviderID = .youtube,
        localPath: String? = nil
    ) -> Track {
        Track(
            id: id,
            title: title ?? id,
            artists: ["Artist"],
            artistID: "artist:1",
            album: "Album",
            albumID: "album:1",
            duration: 180,
            thumbnailURL: "https://example.com/cover.jpg",
            rating: .none,
            trackNumber: 1,
            discNumber: 1,
            source: source,
            localPath: localPath
        )
    }

    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: seconds)
    }

    /// Deterministic audio-like bytes (URLSession only moves bytes; no decoder
    /// ever sees them).
    private func audioBytes(_ count: Int = 1024) -> Data {
        var data = Data(capacity: count)
        for index in 0..<count {
            data.append(UInt8((index * 31 + 7) % 251))
        }
        return data
    }

    private func isFailed(_ state: DownloadState) -> Bool {
        if case .failed = state { return true }
        return false
    }

    /// Polls a main-actor condition until it holds or the timeout elapses.
    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 10.0,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - Migration v3

    func testMigrationV3CreatesDownloadsTableAndIndex() throws {
        let db = try AppDatabase.inMemory()
        let tables = try db.dbQueue.read { database in
            try String.fetchAll(database, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        XCTAssertTrue(tables.contains("downloads"))
        for table in ["settings", "local_tracks", "plays", "local_playlists", "local_playlist_tracks", "lyrics_cache"] {
            XCTAssertTrue(tables.contains(table), "missing table \(table)")
        }

        let columns = try db.dbQueue.read { database in
            try Row.fetchAll(database, sql: "PRAGMA table_info(downloads)").map { (row: Row) -> String in
                row["name"]
            }
        }
        XCTAssertEqual(columns, ["track_id", "track_json", "file_path", "file_size", "codec", "created_at"])

        let indexes = try db.dbQueue.read { database in
            try String.fetchAll(database, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
        }
        XCTAssertTrue(indexes.contains("downloads_created_at"))

        // Re-running migrations is a no-op.
        XCTAssertNoThrow(try db.migrate())
        XCTAssertNoThrow(try db.migrate())

        let noCodec: String? = nil
        try db.dbQueue.write { database in
            try database.execute(
                sql: "INSERT INTO downloads (track_id, track_json, file_path, file_size, codec, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: ["t:1", "{}", "file.m4a", 10, noCodec, 1]
            )
        }
        let count = try db.dbQueue.read { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM downloads")
        }
        XCTAssertEqual(count, 1)
    }

    func testUpgradeFromV2AppliesV3Migration() throws {
        let root = try makeTempDirectory("upgrade-v2")
        let path = root.appendingPathComponent("upgrade.sqlite").path
        do {
            let queue = try DatabaseQueue(path: path)
            var legacy = DatabaseMigrator()
            legacy.registerMigration("v1") { database in
                try database.execute(sql: "CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
                try database.execute(sql: """
                    CREATE TABLE lyrics_cache (
                        track_id TEXT PRIMARY KEY,
                        lyrics_json TEXT,
                        fetched_at INTEGER NOT NULL
                    )
                    """)
                try database.execute(
                    sql: "INSERT INTO lyrics_cache (track_id, lyrics_json, fetched_at) VALUES ('m2:keep', '{}', 1)"
                )
            }
            legacy.registerMigration("v2") { database in
                try database.execute(sql: "CREATE TABLE marker (id INTEGER PRIMARY KEY)")
            }
            try legacy.migrate(queue)
        }

        let upgraded = try AppDatabase.open(path: path)
        let tables = try upgraded.dbQueue.read { database in
            try String.fetchAll(database, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        XCTAssertTrue(tables.contains("downloads"))
        XCTAssertTrue(tables.contains("lyrics_cache"))
        XCTAssertTrue(tables.contains("marker"))

        let kept = try upgraded.dbQueue.read { database in
            try String.fetchOne(database, sql: "SELECT track_id FROM lyrics_cache")
        }
        XCTAssertEqual(kept, "m2:keep")
        XCTAssertNoThrow(try upgraded.migrate())

        let noCodec: String? = nil
        try upgraded.dbQueue.write { database in
            try database.execute(
                sql: "INSERT INTO downloads (track_id, track_json, file_path, file_size, codec, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: ["t:upgrade", "{}", "u.m4a", 5, noCodec, 1]
            )
        }
        let count = try upgraded.dbQueue.read { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM downloads")
        }
        XCTAssertEqual(count, 1)
    }

    // MARK: - DownloadStore

    func testStoreSaveRecordAllOrderingAndTotalSize() throws {
        let env = try makeStore("store-order")
        let store = env.store
        let older = makeTrack("yt:1", title: "Older")
        let newer = makeTrack("yt:2", title: "Newer")
        let middle = makeTrack("yt:3", title: "Middle")

        try store.save(track: older, relativePath: "a.m4a", fileSize: 100, codec: "aac", createdAt: date(100))
        try store.save(track: newer, relativePath: "b.m4a", fileSize: 250, codec: "aac", createdAt: date(300))
        try store.save(track: middle, relativePath: "c.flac", fileSize: 50, codec: "flac", createdAt: date(200))

        let all = store.all()
        XCTAssertEqual(all.map(\.track.id), ["yt:2", "yt:3", "yt:1"])
        XCTAssertEqual(all.map(\.filePath), ["b.m4a", "c.flac", "a.m4a"])
        XCTAssertEqual(all.map(\.fileSize), [250, 50, 100])
        XCTAssertEqual(all.map(\.codec), ["aac", "flac", "aac"])
        XCTAssertEqual(all.map(\.createdAt), [date(300), date(200), date(100)])
        XCTAssertEqual(store.totalSize(), 400)

        let record = try XCTUnwrap(store.record(for: "yt:3"))
        XCTAssertEqual(record.id, "yt:3")
        XCTAssertEqual(record.track, middle)
        XCTAssertEqual(record.filePath, "c.flac")
        XCTAssertEqual(record.fileSize, 50)
        XCTAssertEqual(record.codec, "flac")
        XCTAssertEqual(record.createdAt, date(200))
        XCTAssertNil(store.record(for: "missing"))

        // Saving the same track again upserts the row.
        try store.save(track: middle, relativePath: "d.flac", fileSize: 75, codec: "flac", createdAt: date(400))
        XCTAssertEqual(store.record(for: "yt:3")?.filePath, "d.flac")
        XCTAssertEqual(store.record(for: "yt:3")?.fileSize, 75)
        XCTAssertEqual(store.totalSize(), 425)
        XCTAssertEqual(store.all().first?.track.id, "yt:3")

        try store.delete(trackID: "yt:3")
        XCTAssertNil(store.record(for: "yt:3"))
        XCTAssertEqual(store.all().map(\.track.id), ["yt:2", "yt:1"])
        XCTAssertEqual(store.totalSize(), 350)

        // Deleting a missing row is a harmless no-op.
        try store.delete(trackID: "missing")

        try store.deleteAll()
        XCTAssertTrue(store.all().isEmpty)
        XCTAssertEqual(store.totalSize(), 0)
    }

    func testStoreTrackJSONRoundTrip() throws {
        let env = try makeStore("store-roundtrip")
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

        try env.store.save(track: remote, relativePath: "x.flac", fileSize: 10, codec: "flac", createdAt: date(10))

        let record = try XCTUnwrap(env.store.record(for: remote.id))
        XCTAssertEqual(record.track, remote)
        XCTAssertNil(record.track.localPath)
        XCTAssertEqual(record.track.artists, ["A", "B"])
        XCTAssertEqual(record.track.artistID, "tidal:artist:1")
        XCTAssertEqual(record.track.albumID, "tidal:album:9")
        XCTAssertEqual(record.track.duration, 245.5)
        XCTAssertEqual(record.track.rating, .liked)
        XCTAssertEqual(record.track.trackNumber, 3)
        XCTAssertEqual(record.track.discNumber, 2)
        XCTAssertEqual(env.store.all().first?.track, remote)
    }

    func testStoreLocalFileURLResolvesExistingFileAndRejectsEscapes() throws {
        let env = try makeStore("store-url")
        let track = makeTrack("yt:local-url")
        let fileURL = env.downloadsRoot.appendingPathComponent("track.m4a")
        try audioBytes(64).write(to: fileURL)
        try env.store.save(track: track, relativePath: "track.m4a", fileSize: 64, codec: "aac", createdAt: date(10))
        XCTAssertEqual(env.store.localFileURL(for: track), fileURL)
        XCTAssertNil(env.store.localFileURL(for: makeTrack("yt:other")))

        // Missing file → nil even though the row exists.
        let missing = makeTrack("yt:missing")
        try env.store.save(track: missing, relativePath: "gone.m4a", fileSize: 10, codec: "aac", createdAt: date(10))
        XCTAssertNil(env.store.localFileURL(for: missing))

        // Relative traversal escapes are rejected.
        let escape = makeTrack("yt:escape")
        try env.store.save(track: escape, relativePath: "../evil.m4a", fileSize: 10, codec: "aac", createdAt: date(10))
        XCTAssertNil(env.store.localFileURL(for: escape))

        // Absolute paths are rejected.
        let absolute = makeTrack("yt:absolute")
        let outside = env.downloadsRoot.deletingLastPathComponent().appendingPathComponent("outside.m4a")
        try audioBytes(32).write(to: outside)
        try env.store.save(track: absolute, relativePath: outside.path, fileSize: 32, codec: "aac", createdAt: date(10))
        XCTAssertNil(env.store.localFileURL(for: absolute))

        // A sibling directory sharing the root's prefix is not inside.
        let siblingRoot = env.downloadsRoot.deletingLastPathComponent()
            .appendingPathComponent("DownloadsOther", isDirectory: true)
        try FileManager.default.createDirectory(at: siblingRoot, withIntermediateDirectories: true)
        try audioBytes(32).write(to: siblingRoot.appendingPathComponent("x.m4a"))
        let sibling = makeTrack("yt:sibling")
        try env.store.save(track: sibling, relativePath: "../DownloadsOther/x.m4a", fileSize: 32, codec: "aac", createdAt: date(10))
        XCTAssertNil(env.store.localFileURL(for: sibling))
    }

    func testStoreSkipsCorruptRows() throws {
        let env = try makeStore("store-corrupt")
        let good = makeTrack("yt:good")
        try env.store.save(track: good, relativePath: "good.m4a", fileSize: 10, codec: "aac", createdAt: date(10))
        try env.db.dbQueue.write { database in
            try database.execute(
                sql: "INSERT INTO downloads (track_id, track_json, file_path, file_size, codec, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: ["yt:bad", "{not valid json", "bad.m4a", 10, "aac", 20]
            )
        }

        XCTAssertEqual(env.store.all().map(\.track.id), ["yt:good"])
        XCTAssertNil(env.store.record(for: "yt:bad"))
        XCTAssertNil(env.store.localFileURL(for: makeTrack("yt:bad")))
    }

    // MARK: - DownloadManager: success

    @MainActor
    func testDownloadSuccessWritesFileRowAndState() async throws {
        let env = try makeStore("manager-success")
        let body = audioBytes(4096)
        DownloadStubURLProtocol.handler = { _ in
            DownloadStubURLProtocol.Stub(status: 200, headers: ["Content-Type": "audio/mp4"], body: body)
        }
        let track = makeTrack("yt:track:success", title: "Success")
        let streamURL = URL(string: "https://stream.example.org/audio?itag=140")!
        let manager = DownloadManager(
            store: env.store,
            resolve: { _ in
                StreamInfo(url: streamURL, headers: ["X-Test": "1"], codec: "aac")
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )
        XCTAssertEqual(manager.state(for: track.id), .none)
        XCTAssertTrue(manager.items.isEmpty)

        manager.enqueue(track)
        await waitUntil { manager.state(for: track.id) == .downloaded }

        XCTAssertEqual(manager.state(for: track.id), .downloaded)
        XCTAssertEqual(manager.items.map(\.id), [track.id])
        let item = try XCTUnwrap(manager.items.first)
        XCTAssertEqual(item.track, track)
        XCTAssertEqual(item.codec, "aac")
        XCTAssertEqual(item.fileSize, Int64(body.count))
        XCTAssertGreaterThan(item.fileSize, 0)
        XCTAssertTrue(item.filePath.hasSuffix(".m4a"), "unexpected path \(item.filePath)")

        let fileURL = env.downloadsRoot.appendingPathComponent(item.filePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(try Data(contentsOf: fileURL), body)
        XCTAssertEqual(try XCTUnwrap(env.store.record(for: track.id)).filePath, item.filePath)
        XCTAssertEqual(env.store.localFileURL(for: track), fileURL)

        // Headers from StreamInfo were applied to the request.
        let request = try XCTUnwrap(DownloadStubURLProtocol.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Test"), "1")
        XCTAssertEqual(request.url, streamURL)

        // Staging is empty after completion.
        let staging = env.downloadsRoot.appendingPathComponent(".staging", isDirectory: true)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)

        // A fresh manager over the same store seeds items and downloaded state.
        let reloaded = DownloadManager(
            store: env.store,
            resolve: { _ in throw ProviderError.unavailable },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )
        XCTAssertEqual(reloaded.items.map(\.id), [track.id])
        XCTAssertEqual(reloaded.state(for: track.id), .downloaded)

        // Duplicate enqueue while downloaded is ignored (no extra request).
        manager.enqueue(track)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(DownloadStubURLProtocol.requestCount, 1)
        XCTAssertEqual(manager.state(for: track.id), .downloaded)
    }

    @MainActor
    func testInitCleansStagingButKeepsFinalizedFiles() async throws {
        let env = try makeStore("manager-init-clean")
        let track = makeTrack("yt:kept")
        let keptURL = env.downloadsRoot.appendingPathComponent("kept.m4a")
        try audioBytes(32).write(to: keptURL)
        try env.store.save(track: track, relativePath: "kept.m4a", fileSize: 32, codec: "aac", createdAt: date(10))
        let staging = env.downloadsRoot.appendingPathComponent(".staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let partial = staging.appendingPathComponent("leftover.part")
        try audioBytes(16).write(to: partial)

        let manager = DownloadManager(
            store: env.store,
            resolve: { _ in throw ProviderError.unavailable },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: keptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertEqual(manager.items.map(\.id), [track.id])
        XCTAssertEqual(manager.state(for: track.id), .downloaded)
    }

    @MainActor
    func testDuplicateEnqueueWhileQueuedIsIgnored() async throws {
        let env = try makeStore("manager-duplicate")
        let body = audioBytes(128)
        DownloadStubURLProtocol.handler = { _ in
            DownloadStubURLProtocol.Stub(status: 200, headers: [:], body: body)
        }
        let track = makeTrack("yt:duplicate")
        let counter = DownloadResolveCounter()
        let streamURL = URL(string: "https://stream.example.org/duplicate.m4a")!
        let manager = DownloadManager(
            store: env.store,
            resolve: { _ in
                counter.increment()
                try await Task.sleep(nanoseconds: 150_000_000)
                return StreamInfo(url: streamURL, headers: [:], codec: "mp3")
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        manager.enqueue(track)
        manager.enqueue(track)
        XCTAssertEqual(manager.state(for: track.id), .queued)
        await waitUntil { manager.state(for: track.id) == .downloaded }

        XCTAssertEqual(manager.state(for: track.id), .downloaded)
        XCTAssertEqual(counter.count, 1)
        XCTAssertEqual(DownloadStubURLProtocol.requestCount, 1)
    }

    @MainActor
    func testEnqueueAlreadyDownloadedTrackIsIgnored() async throws {
        let env = try makeStore("manager-already")
        let track = makeTrack("yt:already")
        try env.store.save(track: track, relativePath: "already.m4a", fileSize: 12, codec: "aac", createdAt: date(10))
        let counter = DownloadResolveCounter()
        let manager = DownloadManager(
            store: env.store,
            resolve: { _ in
                counter.increment()
                return StreamInfo(url: URL(string: "https://stream.example.org/already.m4a")!, headers: [:], codec: "aac")
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        XCTAssertEqual(manager.state(for: track.id), .downloaded)
        manager.enqueue(track)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(counter.count, 0)
        XCTAssertEqual(DownloadStubURLProtocol.requestCount, 0)
        XCTAssertEqual(manager.state(for: track.id), .downloaded)
    }

    @MainActor
    func testEnqueueIgnoresLocalAndRadioTracks() async throws {
        let env = try makeStore("manager-ignored")
        let body = audioBytes(16)
        DownloadStubURLProtocol.handler = { _ in
            DownloadStubURLProtocol.Stub(status: 200, headers: [:], body: body)
        }
        let counter = DownloadResolveCounter()
        let manager = DownloadManager(
            store: env.store,
            resolve: { _ in
                counter.increment()
                return StreamInfo(url: URL(string: "https://stream.example.org/x.m4a")!, headers: [:], codec: "aac")
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        let local = Track(
            id: Track.localID(relativePath: "a.wav"),
            title: "Local",
            artists: ["Artist"],
            album: "Album",
            duration: 1,
            source: .local,
            localPath: "a.wav"
        )
        let radio = makeTrack("RYOTUNES_RADIO:uuid-1", source: .radio)
        let radioPrefixed = makeTrack("RYOTUNES_RADIO:uuid-2", source: .youtube)
        let radioSource = makeTrack("station:1", source: .radio)

        for track in [local, radio, radioPrefixed, radioSource] {
            manager.enqueue(track)
            XCTAssertEqual(manager.state(for: track.id), .none)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(counter.count, 0)
        XCTAssertEqual(DownloadStubURLProtocol.requestCount, 0)
        XCTAssertTrue(manager.items.isEmpty)
        XCTAssertTrue(env.store.all().isEmpty)
    }

    @MainActor
    func testDownloadExtensionFollowsCodecThenURL() async throws {
        let env = try makeStore("manager-ext")
        let body = audioBytes(64)
        DownloadStubURLProtocol.handler = { _ in
            DownloadStubURLProtocol.Stub(status: 200, headers: [:], body: body)
        }
        let flacTrack = makeTrack("yt:flac")
        let opusTrack = makeTrack("yt:opus")
        let defaultTrack = makeTrack("yt:default")
        let manager = DownloadManager(
            store: env.store,
            resolve: { track in
                switch track.id {
                case flacTrack.id:
                    return StreamInfo(url: URL(string: "https://stream.example.org/blob")!, headers: [:], codec: "flac")
                case opusTrack.id:
                    return StreamInfo(url: URL(string: "https://stream.example.org/blob.opus")!, headers: [:], codec: nil)
                default:
                    return StreamInfo(url: URL(string: "https://stream.example.org/blob")!, headers: [:], codec: nil)
                }
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        manager.enqueue(flacTrack)
        manager.enqueue(opusTrack)
        manager.enqueue(defaultTrack)
        await waitUntil(timeout: 15.0) { manager.items.count == 3 }

        let paths = Dictionary(uniqueKeysWithValues: manager.items.map { ($0.id, $0.filePath) })
        XCTAssertTrue(paths[flacTrack.id]?.hasSuffix(".flac") ?? false, "unexpected flac path: \(paths[flacTrack.id] ?? "nil")")
        XCTAssertTrue(paths[opusTrack.id]?.hasSuffix(".opus") ?? false, "unexpected opus path: \(paths[opusTrack.id] ?? "nil")")
        XCTAssertTrue(paths[defaultTrack.id]?.hasSuffix(".m4a") ?? false, "unexpected default path: \(paths[defaultTrack.id] ?? "nil")")
    }

    // MARK: - DownloadManager: failures

    @MainActor
    func testHLSStreamFailsWithExactMessage() async throws {
        let env = try makeStore("manager-hls")
        let track = makeTrack("sc:track:1", source: .soundcloud)
        let manager = DownloadManager(
            store: env.store,
            resolve: { _ in
                StreamInfo(
                    url: URL(string: "https://cdn.example.org/stream/abc/playlist.m3u8?client_id=x")!,
                    headers: [:],
                    codec: "aac"
                )
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        manager.enqueue(track)
        await waitUntil { self.isFailed(manager.state(for: track.id)) }

        XCTAssertEqual(
            manager.state(for: track.id),
            .failed("This track streams as HLS and can't be downloaded.")
        )
        XCTAssertEqual(DownloadStubURLProtocol.requestCount, 0)
        XCTAssertNil(env.store.record(for: track.id))
        XCTAssertTrue(manager.items.isEmpty)
    }

    @MainActor
    func testHLSQueryFormatHintAlsoFails() async throws {
        let env = try makeStore("manager-hls-query")
        let track = makeTrack("sc:track:2", source: .soundcloud)
        let manager = DownloadManager(
            store: env.store,
            resolve: { _ in
                StreamInfo(
                    url: URL(string: "https://cdn.example.org/stream?format=hls")!,
                    headers: [:],
                    codec: nil
                )
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        manager.enqueue(track)
        await waitUntil { self.isFailed(manager.state(for: track.id)) }
        XCTAssertEqual(
            manager.state(for: track.id),
            .failed("This track streams as HLS and can't be downloaded.")
        )
        XCTAssertEqual(DownloadStubURLProtocol.requestCount, 0)
        XCTAssertNil(env.store.record(for: track.id))
    }

    @MainActor
    func testResolveFailureSetsFailedAndAllowsRetry() async throws {
        let env = try makeStore("manager-resolve-fail")
        let body = audioBytes(128)
        DownloadStubURLProtocol.handler = { _ in
            DownloadStubURLProtocol.Stub(status: 200, headers: [:], body: body)
        }
        let track = makeTrack("yt:retry")
        let streamURL = URL(string: "https://stream.example.org/retry.m4a")!
        let counter = DownloadResolveCounter()
        let manager = DownloadManager(
            store: env.store,
            resolve: { _ in
                let attempt = counter.increment()
                if attempt == 1 { throw ProviderError.offline }
                return StreamInfo(url: streamURL, headers: [:], codec: "aac")
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        manager.enqueue(track)
        await waitUntil { self.isFailed(manager.state(for: track.id)) }
        XCTAssertEqual(manager.state(for: track.id), .failed(ProviderError.offline.userMessage))
        XCTAssertNil(env.store.record(for: track.id))
        XCTAssertEqual(DownloadStubURLProtocol.requestCount, 0)
        XCTAssertTrue(manager.items.isEmpty)

        // A failed track can be re-enqueued and retried.
        manager.enqueue(track)
        await waitUntil { manager.state(for: track.id) == .downloaded }
        XCTAssertEqual(manager.state(for: track.id), .downloaded)
        XCTAssertEqual(counter.count, 2)
        XCTAssertEqual(manager.items.map(\.id), [track.id])
        XCTAssertEqual(DownloadStubURLProtocol.requestCount, 1)
    }

    @MainActor
    func testHTTPErrorFailsDownload() async throws {
        let env = try makeStore("manager-http-error")
        DownloadStubURLProtocol.handler = { _ in
            DownloadStubURLProtocol.Stub(status: 503, headers: [:], body: Data("down".utf8))
        }
        let track = makeTrack("yt:http-error")
        let manager = DownloadManager(
            store: env.store,
            resolve: { _ in
                StreamInfo(url: URL(string: "https://stream.example.org/err.m4a")!, headers: [:], codec: "aac")
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        manager.enqueue(track)
        await waitUntil { self.isFailed(manager.state(for: track.id)) }

        guard case .failed(let message) = manager.state(for: track.id) else {
            XCTFail("expected failed state")
            return
        }
        XCTAssertTrue(message.contains("503"), "unexpected message: \(message)")
        XCTAssertNil(env.store.record(for: track.id))
        XCTAssertTrue(manager.items.isEmpty)
        let staging = env.downloadsRoot.appendingPathComponent(".staging", isDirectory: true)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        let rootContents = try FileManager.default.contentsOfDirectory(atPath: env.downloadsRoot.path)
            .filter { $0 != ".staging" }
        XCTAssertTrue(rootContents.isEmpty)
    }

    // MARK: - DownloadManager: cancel / remove

    @MainActor
    func testCancelDuringResolveClearsStateStagingAndRows() async throws {
        let env = try makeStore("manager-cancel")
        let body = audioBytes(64)
        DownloadStubURLProtocol.handler = { _ in
            DownloadStubURLProtocol.Stub(status: 200, headers: [:], body: body)
        }
        let track = makeTrack("yt:cancel")
        let started = DownloadResolveCounter()
        let manager = DownloadManager(
            store: env.store,
            resolve: { _ in
                started.increment()
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return StreamInfo(url: URL(string: "https://stream.example.org/cancel.m4a")!, headers: [:], codec: "aac")
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        manager.enqueue(track)
        await waitUntil { started.count >= 1 }
        XCTAssertEqual(manager.state(for: track.id), .queued)

        manager.cancel(track.id)
        XCTAssertEqual(manager.state(for: track.id), .none)

        // Let any stale async work settle; it must be ignored.
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(manager.state(for: track.id), .none)
        XCTAssertEqual(DownloadStubURLProtocol.requestCount, 0)
        XCTAssertNil(env.store.record(for: track.id))
        XCTAssertTrue(manager.items.isEmpty)
        let staging = env.downloadsRoot.appendingPathComponent(".staging", isDirectory: true)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)

        // Cancelling an idle/unknown track is a no-op.
        manager.cancel(track.id)
        manager.cancel("unknown")
        XCTAssertEqual(manager.state(for: track.id), .none)
    }

    @MainActor
    func testRemoveDeletesFileRowAndState() async throws {
        let env = try makeStore("manager-remove")
        let body = audioBytes(256)
        DownloadStubURLProtocol.handler = { _ in
            DownloadStubURLProtocol.Stub(status: 200, headers: [:], body: body)
        }
        let track = makeTrack("yt:remove")
        let manager = DownloadManager(
            store: env.store,
            resolve: { _ in
                StreamInfo(url: URL(string: "https://stream.example.org/remove.m4a")!, headers: [:], codec: "mp3")
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        manager.enqueue(track)
        await waitUntil { manager.state(for: track.id) == .downloaded }
        let item = try XCTUnwrap(manager.items.first)
        XCTAssertTrue(item.filePath.hasSuffix(".mp3"), "unexpected path \(item.filePath)")
        let fileURL = env.downloadsRoot.appendingPathComponent(item.filePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        try manager.remove(track.id)

        XCTAssertEqual(manager.state(for: track.id), .none)
        XCTAssertNil(env.store.record(for: track.id))
        XCTAssertTrue(manager.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        // Removing a missing id is a harmless no-op.
        try manager.remove("missing")
        XCTAssertEqual(manager.state(for: "missing"), .none)
    }

    @MainActor
    func testRemoveAllDeletesFilesRowsAndItems() async throws {
        let env = try makeStore("manager-remove-all")
        let body = audioBytes(128)
        DownloadStubURLProtocol.handler = { _ in
            DownloadStubURLProtocol.Stub(status: 200, headers: [:], body: body)
        }
        let first = makeTrack("yt:one")
        let second = makeTrack("yt:two")
        let manager = DownloadManager(
            store: env.store,
            resolve: { track in
                StreamInfo(url: URL(string: "https://stream.example.org/\(track.id).flac")!, headers: [:], codec: "flac")
            },
            session: makeStubbedSession(),
            downloadsRoot: env.downloadsRoot
        )

        manager.enqueue(first)
        manager.enqueue(second)
        await waitUntil(timeout: 15.0) { manager.items.count == 2 }
        XCTAssertEqual(manager.items.count, 2)
        let filesBefore = try FileManager.default.contentsOfDirectory(atPath: env.downloadsRoot.path)
            .filter { $0 != ".staging" }
        XCTAssertEqual(filesBefore.count, 2)
        for file in filesBefore {
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: env.downloadsRoot.appendingPathComponent(file).path)
            )
        }

        try manager.removeAll()

        XCTAssertTrue(manager.items.isEmpty)
        XCTAssertTrue(env.store.all().isEmpty)
        XCTAssertEqual(manager.state(for: first.id), .none)
        XCTAssertEqual(manager.state(for: second.id), .none)
        let filesAfter = try FileManager.default.contentsOfDirectory(atPath: env.downloadsRoot.path)
            .filter { $0 != ".staging" }
        XCTAssertTrue(filesAfter.isEmpty)
        let staging = env.downloadsRoot.appendingPathComponent(".staging", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: env.downloadsRoot.path))
    }

    // MARK: - isDownloadable

    func testIsDownloadableMatrix() {
        let youtube = makeTrack("dQw4w9WgXcQ", source: .youtube)
        let soundcloud = makeTrack("sc:track:1", source: .soundcloud)
        let tidal = makeTrack("tidal:track:1", source: .tidal)
        let local = Track(
            id: Track.localID(relativePath: "a.wav"),
            title: "Local",
            artists: ["Artist"],
            album: "Album",
            duration: 1,
            source: .local,
            localPath: "a.wav"
        )
        let radio = makeTrack("RYOTUNES_RADIO:uuid", source: .radio)
        let radioPrefixed = makeTrack("RYOTUNES_RADIO:uuid", source: .youtube)
        let radioSource = makeTrack("station:1", source: .radio)

        XCTAssertTrue(DownloadManager.isDownloadable(youtube))
        XCTAssertTrue(DownloadManager.isDownloadable(soundcloud))
        XCTAssertTrue(DownloadManager.isDownloadable(tidal))
        XCTAssertFalse(DownloadManager.isDownloadable(local))
        XCTAssertFalse(DownloadManager.isDownloadable(radio))
        XCTAssertFalse(DownloadManager.isDownloadable(radioPrefixed))
        XCTAssertFalse(DownloadManager.isDownloadable(radioSource))
    }

    // MARK: - AppEnvironment wiring

    @MainActor
    func testAppEnvironmentWiresDownloadsEqualizerAndResolver() async throws {
        let root = try makeTempDirectory("env")
        let db = try AppDatabase.open(path: root.appendingPathComponent("ryotunes.sqlite").path)
        let musicRoot = root.appendingPathComponent("Music", isDirectory: true)
        let downloadsRoot = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: musicRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)

        let env = try AppEnvironment(db: db, musicRoot: musicRoot, downloadsRoot: downloadsRoot)
        let equalizer: EqualizerController? = env.equalizer
        XCTAssertNotNil(equalizer)
        XCTAssertTrue(env.downloads.items.isEmpty)

        // A track saved as downloaded resolves to its file under downloadsRoot.
        let remote = makeTrack("yt:env-download", source: .youtube)
        let fileURL = downloadsRoot.appendingPathComponent("env-download.m4a")
        try audioBytes(128).write(to: fileURL)
        try env.downloadStore.save(
            track: remote,
            relativePath: "env-download.m4a",
            fileSize: 128,
            codec: "aac",
            createdAt: date(10)
        )

        let resolved = try await env.streamResolver.resolve(remote)
        XCTAssertEqual(resolved.url, fileURL)
        XCTAssertTrue(LocalPaths.isContained(resolved.url, in: downloadsRoot))
        XCTAssertTrue(env.streamResolver.canPlay(remote))

        // A non-downloaded remote track with no registered provider cannot play.
        let unregistered = makeTrack("spotify:track:1", source: .spotify)
        XCTAssertFalse(env.streamResolver.canPlay(unregistered))

        // Local track behavior is unchanged.
        let localRelative = "local.wav"
        let localURL = musicRoot.appendingPathComponent(localRelative)
        try audioBytes(64).write(to: localURL)
        let local = Track(
            id: Track.localID(relativePath: localRelative),
            title: "Local",
            artists: ["Artist"],
            album: "Album",
            duration: 1,
            source: .local,
            localPath: localRelative
        )
        XCTAssertTrue(env.streamResolver.canPlay(local))
        let localStream = try await env.streamResolver.resolve(local)
        XCTAssertEqual(localStream.url, localURL)

        let missingLocal = Track(
            id: Track.localID(relativePath: "missing.wav"),
            title: "Missing",
            artists: ["Artist"],
            album: "Album",
            duration: 1,
            source: .local,
            localPath: "missing.wav"
        )
        XCTAssertFalse(env.streamResolver.canPlay(missingLocal))
    }
}
