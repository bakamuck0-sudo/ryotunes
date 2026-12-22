import Foundation
import XCTest
@testable import Ryotunes

// MARK: - Stub URLProtocol

/// URLProtocol stub used to exercise `RadioProvider` / `RadioClient` without
/// touching the network. Named differently from the SoundCloud, TIDAL and
/// YouTube stubs so all test files can coexist in the module.
final class RadioStubURLProtocol: URLProtocol {

    struct Stub {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    /// Set by each test; reset in `tearDown()`. Tests run serially.
    static var handler: ((URLRequest) throws -> Stub)?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = RadioStubURLProtocol.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let stub = try handler(request)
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
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - Request log

private final class RadioRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    func record(_ request: URLRequest) {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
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

// MARK: - Tests

final class RadioTests: XCTestCase {

    override func tearDown() {
        RadioStubURLProtocol.handler = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeStubbedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RadioStubURLProtocol.self]
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }

    private func makeProvider(
        baseURLs: [URL] = RadioProvider.defaultBaseURLs
    ) -> RadioProvider {
        RadioProvider(session: makeStubbedSession(), baseURLs: baseURLs)
    }

    private func stub(
        status: Int = 200,
        body: String,
        headers: [String: String] = [:],
        contentType: String = "application/json"
    ) -> RadioStubURLProtocol.Stub {
        var merged = headers
        if merged["Content-Type"] == nil {
            merged["Content-Type"] = contentType
        }
        return RadioStubURLProtocol.Stub(status: status, headers: merged, body: Data(body.utf8))
    }

    private func queryItems(of url: URL) -> [String: String] {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var out: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            out[item.name] = item.value ?? ""
        }
        return out
    }

    private func makeStation(
        uuid: String = "11111111-2222-3333-4444-555555555555",
        name: String = "Example FM",
        url: String = "https://stream.example.org/live",
        favicon: String? = nil,
        codec: String? = nil,
        bitrate: Int = 0,
        country: String? = nil,
        tags: String? = nil,
        votes: Int? = nil
    ) -> RadioStation {
        RadioStation(
            uuid: uuid,
            name: name,
            url: url,
            favicon: favicon,
            codec: codec,
            bitrate: bitrate,
            country: country,
            tags: tags,
            votes: votes
        )
    }

    private func expectProviderError(
        _ expected: ProviderError,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected) but succeeded", file: file, line: line)
        } catch let error as ProviderError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("expected \(expected) but got \(error)", file: file, line: line)
        }
    }

    private func expectDecodingError(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected .decoding but succeeded", file: file, line: line)
        } catch let error as ProviderError {
            guard case .decoding = error else {
                XCTFail("expected .decoding but got \(error)", file: file, line: line)
                return
            }
        } catch {
            XCTFail("expected .decoding but got \(error)", file: file, line: line)
        }
    }

    // MARK: - Fixtures

    private enum Fixture {
        static let stationOne = """
        {
          "stationuuid": "11111111-2222-3333-4444-555555555555",
          "name": "  Example FM  ",
          "url_resolved": "https://stream.example.org/live",
          "url": "https://stream.example.org/original",
          "favicon": "https://example.org/icon.png",
          "country": "Canada",
          "tags": "indie,public",
          "codec": "aac",
          "bitrate": 192,
          "votes": 42
        }
        """

        static let stationTwo = """
        {
          "stationuuid": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
          "name": "Fallback FM",
          "url_resolved": "ftp://stream.example.org/live",
          "url": "http://stream.example.org/fallback",
          "favicon": "not a url",
          "codec": "MP3",
          "bitrate": 128
        }
        """

        static let otherStation = """
        {
          "stationuuid": "99999999-2222-3333-4444-555555555555",
          "name": "Other FM",
          "url_resolved": "https://stream.example.org/other",
          "url": "https://stream.example.org/other-original",
          "bitrate": 64
        }
        """

        static let invalidUUIDStation = """
        {
          "stationuuid": "not-a-uuid",
          "name": "Bad UUID FM",
          "url_resolved": "https://stream.example.org/bad-uuid"
        }
        """

        static let blankNameStation = """
        {
          "stationuuid": "22222222-2222-3333-4444-555555555555",
          "name": "   ",
          "url_resolved": "https://stream.example.org/blank"
        }
        """

        static let badSchemeStation = """
        {
          "stationuuid": "33333333-2222-3333-4444-555555555555",
          "name": "No Stream FM",
          "url_resolved": "ftp://stream.example.org/live",
          "url": "javascript:alert(1)"
        }
        """

        static let minimalStation = """
        {
          "stationuuid": "44444444-2222-3333-4444-555555555555",
          "name": "Minimal FM",
          "url": "https://stream.example.org/minimal",
          "bitrate": "64"
        }
        """

        static let weirdTypeStation = """
        {
          "stationuuid": "66666666-2222-3333-4444-555555555555",
          "name": 42,
          "url_resolved": "https://stream.example.org/typed"
        }
        """
    }

    // MARK: - IDs

    func testRadioIDHelpers() {
        XCTAssertEqual(RadioID.prefix, "RYOTUNES_RADIO:")
        let uuid = "11111111-2222-3333-4444-555555555555"
        let id = RadioID.id(uuid: uuid)
        XCTAssertEqual(id, "RYOTUNES_RADIO:" + uuid)
        XCTAssertEqual(RadioID.uuid(fromID: id), uuid)
        XCTAssertEqual(
            RadioID.uuid(fromID: "RYOTUNES_RADIO:AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"),
            "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        )

        XCTAssertNil(RadioID.uuid(fromID: ""))
        XCTAssertNil(RadioID.uuid(fromID: RadioID.prefix))
        XCTAssertNil(RadioID.uuid(fromID: "RYOTUNES_RADIO:not-a-uuid"))
        XCTAssertNil(RadioID.uuid(fromID: "OTHER:" + uuid))
        XCTAssertNil(RadioID.uuid(fromID: uuid))

        XCTAssertTrue(RadioID.isValidUUID(uuid))
        XCTAssertTrue(RadioID.isValidUUID("ABCDEF01-2345-6789-ABCD-EF0123456789"))
        XCTAssertFalse(RadioID.isValidUUID("11111111-2222-3333-4444-55555555555"))
        XCTAssertFalse(RadioID.isValidUUID("11111111-2222-3333-4444-5555555555555"))
        XCTAssertFalse(RadioID.isValidUUID("11111111222233334444555555555555"))
        XCTAssertFalse(RadioID.isValidUUID("11111111-2222-3333-4444-55555555555g"))
        XCTAssertFalse(RadioID.isValidUUID("11111111-2222-3333-4444_555555555555"))
        XCTAssertFalse(RadioID.isValidUUID(""))
    }

    // MARK: - Decoding and normalization

    func testStationJSONDecodeAndNormalize() throws {
        let body = "[" + [
            Fixture.stationOne,
            Fixture.stationTwo,
            Fixture.invalidUUIDStation,
            Fixture.blankNameStation,
            Fixture.badSchemeStation,
            Fixture.minimalStation,
            Fixture.weirdTypeStation
        ].joined(separator: ",") + "]"

        let rows = try JSONDecoder().decode([RadioStationJSON].self, from: Data(body.utf8))
        XCTAssertEqual(rows.count, 7)

        let stations = rows.compactMap { $0.normalized() }
        XCTAssertEqual(stations.count, 3)

        // url_resolved preferred, trimmed, cleaned and uppercased codec.
        XCTAssertEqual(
            stations[0],
            RadioStation(
                uuid: "11111111-2222-3333-4444-555555555555",
                name: "Example FM",
                url: "https://stream.example.org/live",
                favicon: "https://example.org/icon.png",
                codec: "AAC",
                bitrate: 192,
                country: "Canada",
                tags: "indie,public",
                votes: 42
            )
        )

        // Invalid url_resolved falls back to url; non-http favicon dropped;
        // missing optional fields are nil; the UUID is lowercased.
        XCTAssertEqual(
            stations[1],
            RadioStation(
                uuid: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                name: "Fallback FM",
                url: "http://stream.example.org/fallback",
                favicon: nil,
                codec: "MP3",
                bitrate: 128,
                country: nil,
                tags: nil,
                votes: nil
            )
        )

        // Missing url_resolved falls back to url; numeric string bitrate
        // tolerated; missing votes/codec/country/tags/favicon are nil.
        XCTAssertEqual(
            stations[2],
            RadioStation(
                uuid: "44444444-2222-3333-4444-555555555555",
                name: "Minimal FM",
                url: "https://stream.example.org/minimal",
                favicon: nil,
                codec: nil,
                bitrate: 64,
                country: nil,
                tags: nil,
                votes: nil
            )
        )
    }

    func testStationNormalizationStripsControlCharactersAndTrims() throws {
        let json = """
        [{
          "stationuuid": " 11111111-2222-3333-4444-555555555555 ",
          "name": "  Exa\\u0007mple\\nFM  ",
          "url_resolved": "  https://stream.example.org/live  ",
          "favicon": "  https://example.org/icon.png  ",
          "country": "  Canada  ",
          "tags": "  indie,public  ",
          "codec": "  aac  ",
          "bitrate": -5,
          "votes": 7
        }]
        """
        let rows = try JSONDecoder().decode([RadioStationJSON].self, from: Data(json.utf8))
        let station = try XCTUnwrap(rows.first?.normalized())
        XCTAssertEqual(station.uuid, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(station.name, "ExampleFM")
        XCTAssertEqual(station.url, "https://stream.example.org/live")
        XCTAssertEqual(station.favicon, "https://example.org/icon.png")
        XCTAssertEqual(station.country, "Canada")
        XCTAssertEqual(station.tags, "indie,public")
        XCTAssertEqual(station.codec, "AAC")
        XCTAssertEqual(station.bitrate, 0)
        XCTAssertEqual(station.votes, 7)
    }

    func testNormalizePrefersHTTPSStreamCandidateAndLowercasesUUID() throws {
        let json = """
        [
          {
            "stationuuid": "ABCDEF01-2345-6789-ABCD-EF0123456789",
            "name": "HTTPS Fallback",
            "url_resolved": "http://stream.example.org/plain",
            "url": "https://stream.example.org/secure"
          },
          {
            "stationuuid": "ABCDEF01-2345-6789-ABCD-EF0123456789",
            "name": "HTTPS Resolved",
            "url_resolved": "HTTPS://stream.example.org/secure",
            "url": "http://stream.example.org/plain"
          },
          {
            "stationuuid": "ABCDEF01-2345-6789-ABCD-EF0123456789",
            "name": "HTTP Only",
            "url_resolved": "http://stream.example.org/plain",
            "url": "http://stream.example.org/other"
          }
        ]
        """
        let rows = try JSONDecoder().decode([RadioStationJSON].self, from: Data(json.utf8))
        let stations = rows.compactMap { $0.normalized() }
        XCTAssertEqual(stations.count, 3)

        // An https candidate wins over an http url_resolved, whichever field
        // it came from; the UUID is canonicalized to lowercase.
        XCTAssertEqual(stations[0].url, "https://stream.example.org/secure")
        XCTAssertEqual(stations[0].uuid, "abcdef01-2345-6789-abcd-ef0123456789")
        XCTAssertEqual(stations[1].url, "HTTPS://stream.example.org/secure")
        XCTAssertEqual(stations[1].uuid, "abcdef01-2345-6789-abcd-ef0123456789")

        // No https candidate: the first valid http candidate (url_resolved)
        // is still used.
        XCTAssertEqual(stations[2].url, "http://stream.example.org/plain")
        XCTAssertEqual(stations[2].uuid, "abcdef01-2345-6789-abcd-ef0123456789")
    }

    // MARK: - Mapping

    func testTrackMapping() {
        let station = makeStation(
            favicon: "https://example.org/icon.png",
            codec: "AAC",
            bitrate: 192,
            country: "Canada",
            tags: "indie,public",
            votes: 42
        )
        let track = station.toTrack()
        XCTAssertEqual(track.id, "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(track.title, "Example FM")
        XCTAssertEqual(track.artists, ["Live Radio"])
        XCTAssertEqual(track.album, "Internet Radio")
        XCTAssertEqual(track.duration, 0)
        XCTAssertEqual(track.thumbnailURL, "https://example.org/icon.png")
        XCTAssertEqual(track.source, .radio)
        XCTAssertEqual(track.rating, .none)
        XCTAssertNil(track.artistID)
        XCTAssertNil(track.albumID)
        XCTAssertNil(track.localPath)

        let noArt = makeStation(name: "No Art", favicon: nil)
        let noArtTrack = noArt.toTrack()
        XCTAssertNil(noArtTrack.thumbnailURL)
        XCTAssertEqual(noArtTrack.id, "RYOTUNES_RADIO:" + noArt.uuid)
        XCTAssertEqual(noArtTrack.source, .radio)
    }

    func testBrowseItemMapping() {
        let station = makeStation(
            favicon: "https://example.org/icon.png",
            codec: "AAC",
            bitrate: 192,
            country: "Canada",
            tags: "indie,public",
            votes: 42
        )
        let item = station.toBrowseItem()
        XCTAssertEqual(item.id, "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(item.kind, .station)
        XCTAssertEqual(item.title, "Example FM")
        XCTAssertEqual(item.subtitle, "Canada · indie · AAC 192 kbps")
        XCTAssertEqual(item.thumbnailURL?.absoluteString, "https://example.org/icon.png")
        XCTAssertEqual(item.provider, .radio)

        let bare = makeStation(name: "Bare")
        let bareItem = bare.toBrowseItem()
        XCTAssertEqual(bareItem.kind, .station)
        XCTAssertNil(bareItem.subtitle)
        XCTAssertNil(bareItem.thumbnailURL)
        XCTAssertEqual(bareItem.provider, .radio)

        let bitrateOnly = makeStation(name: "Bitrate", bitrate: 96)
        XCTAssertEqual(bitrateOnly.toBrowseItem().subtitle, "96 kbps")

        let codecOnly = makeStation(name: "Codec", codec: "MP3", country: "Germany")
        XCTAssertEqual(codecOnly.toBrowseItem().subtitle, "Germany · MP3")

        let tagsOnly = makeStation(name: "Tags", tags: " , jazz ,blues")
        XCTAssertEqual(tagsOnly.toBrowseItem().subtitle, "jazz")
    }

    // MARK: - Provider configuration

    func testDefaultBaseURLsAndProviderID() {
        XCTAssertEqual(
            RadioProvider.defaultBaseURLs.map { $0.absoluteString },
            [
                "https://de1.api.radio-browser.info",
                "https://nl1.api.radio-browser.info",
                "https://at1.api.radio-browser.info"
            ]
        )
        let provider = makeProvider()
        XCTAssertEqual(provider.id, .radio)
    }

    // MARK: - Home

    func testHomeBuildsTopStationsShelf() async throws {
        let log = RadioRequestLog()
        let body = "[" + [
            Fixture.stationOne,
            Fixture.stationTwo,
            Fixture.invalidUUIDStation
        ].joined(separator: ",") + "]"
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: body)
        }

        let provider = makeProvider()
        let shelves = try await provider.home()
        XCTAssertEqual(shelves.count, 1)
        let shelf = try XCTUnwrap(shelves.first)
        XCTAssertEqual(shelf.id, "radio:top")
        XCTAssertEqual(shelf.title, "Top stations")
        XCTAssertEqual(shelf.items.map { $0.id }, [
            "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555",
            "RYOTUNES_RADIO:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        ])
        XCTAssertTrue(shelf.items.allSatisfy { $0.kind == .station && $0.provider == .radio })
        XCTAssertEqual(shelf.items.first?.title, "Example FM")
        XCTAssertEqual(shelf.items.first?.subtitle, "Canada · indie · AAC 192 kbps")
        XCTAssertEqual(shelf.items.first?.thumbnailURL?.absoluteString, "https://example.org/icon.png")
        XCTAssertEqual(shelf.items.last?.subtitle, "MP3 128 kbps")

        let requests = log.snapshot()
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "de1.api.radio-browser.info")
        XCTAssertEqual(url.path, "/json/stations/topvote")
        let query = queryItems(of: url)
        XCTAssertEqual(query["hidebroken"], "true")
        XCTAssertEqual(query["limit"], "36")
        XCTAssertEqual(query["offset"], "0")
        XCTAssertNil(query["name"])
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Ryotunes/1.0.0 (iOS)")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
    }

    func testHomeEmptyReturnsNoShelves() async throws {
        RadioStubURLProtocol.handler = { _ in self.stub(body: "[]") }
        let provider = makeProvider()
        let shelves = try await provider.home()
        XCTAssertTrue(shelves.isEmpty)
    }

    // MARK: - Search

    func testSearchSendsQueryParametersAndMapsTracks() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[" + Fixture.stationOne + "]")
        }

        let provider = makeProvider()
        let page = try await provider.search("  jazz & blues+rock  ", kind: .tracks, offset: 10, limit: 25)
        XCTAssertEqual(page.tracks.count, 1)
        let track = try XCTUnwrap(page.tracks.first)
        XCTAssertEqual(track.id, "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(track.title, "Example FM")
        XCTAssertEqual(track.artists, ["Live Radio"])
        XCTAssertEqual(track.album, "Internet Radio")
        XCTAssertEqual(track.source, .radio)
        XCTAssertEqual(track.thumbnailURL, "https://example.org/icon.png")
        XCTAssertNil(page.next)

        let requests = log.snapshot()
        XCTAssertEqual(requests.count, 1)
        let url = try XCTUnwrap(requests.first?.url)
        XCTAssertEqual(url.host, "de1.api.radio-browser.info")
        XCTAssertEqual(url.path, "/json/stations/search")
        let query = queryItems(of: url)
        XCTAssertEqual(query["name"], "jazz & blues+rock")
        XCTAssertEqual(query["order"], "votes")
        XCTAssertEqual(query["reverse"], "true")
        XCTAssertEqual(query["limit"], "25")
        XCTAssertEqual(query["offset"], "10")
        XCTAssertEqual(query["hidebroken"], "true")
        let rawQuery = try XCTUnwrap(url.query)
        XCTAssertTrue(rawQuery.contains("name=jazz%20%26%20blues%2Brock"), rawQuery)
    }

    func testSearchClampsQueryAndPaging() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[]")
        }

        let provider = makeProvider()
        let longQuery = String(repeating: "a", count: 200)
        _ = try await provider.search("  " + longQuery + "  ", kind: .tracks, offset: 99_999, limit: 500)
        _ = try await provider.search("jazz", kind: .tracks, offset: -4, limit: 0)
        _ = try await provider.search("jazz", kind: .tracks, offset: 0, limit: -7)

        let urls = log.urls()
        XCTAssertEqual(urls.count, 3)

        let first = queryItems(of: urls[0])
        XCTAssertEqual(first["name"], String(repeating: "a", count: 128))
        XCTAssertEqual(first["name"]?.count ?? -1, 128)
        XCTAssertEqual(first["offset"], "10000")
        XCTAssertEqual(first["limit"], "50")

        let second = queryItems(of: urls[1])
        XCTAssertEqual(second["offset"], "0")
        XCTAssertEqual(second["limit"], "36")

        let third = queryItems(of: urls[2])
        XCTAssertEqual(third["limit"], "1")
    }

    func testSearchEmptyQueryUsesTopVote() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[" + Fixture.stationOne + "]")
        }

        let provider = makeProvider()
        let page = try await provider.search("   ", kind: .tracks, offset: 5, limit: 10)
        XCTAssertEqual(page.tracks.count, 1)
        XCTAssertNil(page.next)

        let urls = log.urls()
        XCTAssertEqual(urls.count, 1)
        let url = try XCTUnwrap(urls.first)
        XCTAssertEqual(url.path, "/json/stations/topvote")
        let query = queryItems(of: url)
        XCTAssertEqual(query["offset"], "5")
        XCTAssertEqual(query["limit"], "10")
        XCTAssertEqual(query["hidebroken"], "true")
        XCTAssertNil(query["name"])
    }

    func testSearchNonTrackKindsReturnEmptyWithoutNetwork() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[" + Fixture.stationOne + "]")
        }

        let provider = makeProvider()
        for kind in [SearchKind.albums, .playlists, .artists] {
            let page = try await provider.search("jazz", kind: kind, offset: 0, limit: 20)
            XCTAssertTrue(page.tracks.isEmpty)
            XCTAssertNil(page.next)
        }
        XCTAssertEqual(log.count(), 0)
    }

    // MARK: - Track lookup

    func testTrackUsesCacheFromHome() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[" + Fixture.stationOne + "," + Fixture.stationTwo + "]")
        }

        let provider = makeProvider()
        _ = try await provider.home()
        let track = try await provider.track(id: "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(track.id, "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(track.title, "Example FM")
        XCTAssertEqual(track.source, .radio)
        XCTAssertEqual(log.count(), 1)

        // Cache lookup is case-insensitive on the UUID: the lowercase id hits
        // the cached station, whose UUID was normalized to lowercase.
        let lower = try await provider.track(id: "RYOTUNES_RADIO:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
        XCTAssertEqual(lower.title, "Fallback FM")
        XCTAssertEqual(lower.id, "RYOTUNES_RADIO:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
        XCTAssertEqual(log.count(), 1)
    }

    func testTrackUsesCacheFromSearch() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[" + Fixture.stationOne + "]")
        }

        let provider = makeProvider()
        _ = try await provider.search("jazz", kind: .tracks, offset: 0, limit: 20)
        let track = try await provider.track(id: "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(track.title, "Example FM")
        XCTAssertEqual(log.count(), 1)
    }

    func testTrackFetchesByUUIDEndpointAndCaches() async throws {
        let log = RadioRequestLog()
        let uuid = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            let body = "[" + Fixture.otherStation + "," + Fixture.stationTwo + "]"
            return self.stub(body: body)
        }

        let provider = makeProvider()
        let track = try await provider.track(id: "RYOTUNES_RADIO:" + uuid)
        XCTAssertEqual(track.id, "RYOTUNES_RADIO:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
        XCTAssertEqual(track.title, "Fallback FM")
        XCTAssertNil(track.thumbnailURL)

        let requests = log.snapshot()
        XCTAssertEqual(requests.count, 1)
        let url = try XCTUnwrap(requests.first?.url)
        XCTAssertEqual(url.path, "/json/stations/byuuid/" + uuid)
        XCTAssertNil(url.query)

        // The matched station is remembered; a second lookup hits the cache.
        let again = try await provider.track(id: "RYOTUNES_RADIO:" + uuid)
        XCTAssertEqual(again.id, track.id)
        XCTAssertEqual(log.count(), 1)
    }

    func testTrackInvalidIDThrowsNotFound() async {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[]")
        }

        let provider = makeProvider()
        await expectProviderError(.notFound) {
            _ = try await provider.track(id: "RYOTUNES_RADIO:not-a-uuid")
        }
        await expectProviderError(.notFound) {
            _ = try await provider.track(id: "RYOTUNES_RADIO:")
        }
        await expectProviderError(.notFound) {
            _ = try await provider.track(id: "11111111-2222-3333-4444-555555555555")
        }
        await expectProviderError(.notFound) {
            _ = try await provider.track(id: "soundcloud:123")
        }
        XCTAssertEqual(log.count(), 0)
    }

    func testTrackUnknownUUIDNotFound() async {
        RadioStubURLProtocol.handler = { _ in self.stub(body: "[]") }
        let provider = makeProvider()
        await expectProviderError(.notFound) {
            _ = try await provider.track(id: "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555")
        }

        // A row whose UUID does not match the requested one is ignored.
        RadioStubURLProtocol.handler = { _ in self.stub(body: "[" + Fixture.otherStation + "]") }
        await expectProviderError(.notFound) {
            _ = try await provider.track(id: "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555")
        }
    }

    // MARK: - Stream resolution

    func testResolveStreamReturnsStationURLAndCodec() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[" + Fixture.stationOne + "]")
        }

        let provider = makeProvider()
        _ = try await provider.home()
        let track = Track(
            id: "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555",
            title: "Example FM",
            source: .radio
        )
        let stream = try await provider.resolveStream(track)
        XCTAssertEqual(stream.url.absoluteString, "https://stream.example.org/live")
        XCTAssertTrue(stream.headers.isEmpty)
        XCTAssertEqual(stream.codec, "AAC")
        XCTAssertNil(stream.expiresAt)
        XCTAssertEqual(log.count(), 1)
    }

    func testResolveStreamFetchesByUUIDWhenNotCached() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[" + Fixture.stationOne + "]")
        }

        let provider = makeProvider()
        let track = Track(
            id: "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555",
            title: "Example FM",
            source: .radio
        )
        let stream = try await provider.resolveStream(track)
        XCTAssertEqual(stream.url.absoluteString, "https://stream.example.org/live")
        XCTAssertEqual(stream.codec, "AAC")
        let url = try XCTUnwrap(log.urls().first)
        XCTAssertEqual(url.path, "/json/stations/byuuid/11111111-2222-3333-4444-555555555555")
    }

    func testResolveStreamInvalidIDThrowsNotFound() async {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[]")
        }

        let provider = makeProvider()
        let bad = Track(id: "RYOTUNES_RADIO:nope", title: "Bad", source: .radio)
        await expectProviderError(.notFound) {
            _ = try await provider.resolveStream(bad)
        }
        XCTAssertEqual(log.count(), 0)
    }

    func testResolveStreamInvalidStationURLUnavailable() async {
        let session = makeStubbedSession()
        let client = RadioClient(session: session)
        let uuid = "11111111-2222-3333-4444-555555555555"
        let broken = makeStation(uuid: uuid, name: "Broken Stream", url: "not a url", codec: "MP3", bitrate: 128)
        await client.remember([broken])
        let provider = RadioProvider(client: client)
        let track = Track(id: "RYOTUNES_RADIO:" + uuid, title: "Broken Stream", source: .radio)
        await expectProviderError(.unavailable) {
            _ = try await provider.resolveStream(track)
        }
    }

    // MARK: - Cache bound

    func testCacheIsBoundedTo256Stations() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[]")
        }

        let client = RadioClient(session: makeStubbedSession())
        let stations: [RadioStation] = (0..<260).map { index in
            let hex = String(index, radix: 16)
            let padded = String(repeating: "0", count: 8 - hex.count) + hex
            return makeStation(
                uuid: padded + "-2222-3333-4444-555555555555",
                name: "Station \(index)",
                url: "https://stream.example.org/\(index)"
            )
        }
        await client.remember(stations)
        let provider = RadioProvider(client: client)

        // The oldest four entries were evicted, so the first station is
        // fetched again (the stub answers [] → .notFound).
        let firstID = RadioID.id(uuid: stations[0].uuid)
        await expectProviderError(.notFound) {
            _ = try await provider.track(id: firstID)
        }
        XCTAssertEqual(log.count(), 1)

        // The newest entry is still cached: no extra request.
        let lastTrack = try await provider.track(id: RadioID.id(uuid: stations[259].uuid))
        XCTAssertEqual(lastTrack.title, "Station 259")
        XCTAssertEqual(log.count(), 1)
    }

    // MARK: - Mirror fallback and errors

    func testServerFallbackOn5xx() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.host == "de1.api.radio-browser.info" {
                return self.stub(status: 503, body: "unavailable")
            }
            return self.stub(body: "[" + Fixture.stationOne + "]")
        }

        let provider = makeProvider()
        let shelves = try await provider.home()
        XCTAssertEqual(shelves.count, 1)
        XCTAssertEqual(log.urls().compactMap { $0.host }, [
            "de1.api.radio-browser.info",
            "nl1.api.radio-browser.info"
        ])
    }

    func testServerFallbackOn429() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.host == "de1.api.radio-browser.info" {
                return self.stub(status: 429, body: "slow down")
            }
            return self.stub(body: "[" + Fixture.stationOne + "]")
        }

        let provider = makeProvider()
        let page = try await provider.search("jazz", kind: .tracks, offset: 0, limit: 10)
        XCTAssertEqual(page.tracks.count, 1)
        XCTAssertEqual(log.urls().compactMap { $0.host }, [
            "de1.api.radio-browser.info",
            "nl1.api.radio-browser.info"
        ])
    }

    func testServerFallbackOnTransportError() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.host == "de1.api.radio-browser.info" {
                throw URLError(.cannotConnectToHost)
            }
            return self.stub(body: "[" + Fixture.stationOne + "]")
        }

        let provider = makeProvider()
        let page = try await provider.search("jazz", kind: .tracks, offset: 0, limit: 10)
        XCTAssertEqual(page.tracks.count, 1)
        XCTAssertEqual(log.urls().compactMap { $0.host }, [
            "de1.api.radio-browser.info",
            "nl1.api.radio-browser.info"
        ])
    }

    func testAllServersFailOffline() async {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 500, body: "boom")
        }

        let provider = makeProvider()
        await expectProviderError(.offline) {
            _ = try await provider.home()
        }
        XCTAssertEqual(log.urls().compactMap { $0.host }, [
            "de1.api.radio-browser.info",
            "nl1.api.radio-browser.info",
            "at1.api.radio-browser.info"
        ])
    }

    func testAllServersTransportErrorsOffline() async {
        RadioStubURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let provider = makeProvider()
        await expectProviderError(.offline) {
            _ = try await provider.home()
        }
    }

    func test404ThrowsNotFoundWithoutFallback() async {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 404, body: "not found")
        }

        let provider = makeProvider()
        await expectProviderError(.notFound) {
            _ = try await provider.track(id: "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555")
        }
        XCTAssertEqual(log.count(), 1)
        XCTAssertEqual(log.urls().first?.host, "de1.api.radio-browser.info")
    }

    func testDecodeFailureThrowsDecoding() async {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "<html>not json</html>")
        }

        let provider = makeProvider()
        await expectDecodingError {
            _ = try await provider.home()
        }
        XCTAssertEqual(log.count(), 1)
    }

    func testDecodeFailureOnWrongJSONShapeThrowsDecoding() async {
        RadioStubURLProtocol.handler = { _ in self.stub(body: #"{"error":"unexpected"}"#) }
        let provider = makeProvider()
        await expectDecodingError {
            _ = try await provider.search("jazz", kind: .tracks, offset: 0, limit: 10)
        }
    }

    func testCustomBaseURLsAreUsedInOrderAndTrailingSlashTrimmed() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.host == "one.example.test" {
                return self.stub(status: 500, body: "down")
            }
            return self.stub(body: "[]")
        }

        let bases = [
            URL(string: "https://one.example.test")!,
            URL(string: "https://two.example.test/")!
        ]
        let provider = makeProvider(baseURLs: bases)
        _ = try await provider.home()

        let urls = log.urls()
        XCTAssertEqual(urls.count, 2)
        XCTAssertEqual(urls[0].host, "one.example.test")
        XCTAssertEqual(urls[0].path, "/json/stations/topvote")
        XCTAssertEqual(urls[1].host, "two.example.test")
        XCTAssertEqual(urls[1].path, "/json/stations/topvote")
        XCTAssertEqual(queryItems(of: urls[1])["limit"], "36")
    }

    // MARK: - Unsupported surface

    func testUnsupportedMethodsThrowUnsupported() async {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[]")
        }

        let provider = makeProvider()
        let id = "RYOTUNES_RADIO:11111111-2222-3333-4444-555555555555"
        await expectProviderError(.unsupported) {
            _ = try await provider.searchMore("token")
        }
        await expectProviderError(.unsupported) {
            _ = try await provider.playlist(id: id)
        }
        await expectProviderError(.unsupported) {
            _ = try await provider.artist(id: id)
        }
        await expectProviderError(.unsupported) {
            _ = try await provider.related(trackID: id)
        }
        await expectProviderError(.unsupported) {
            try await provider.rate(trackID: id, rating: .liked)
        }
        XCTAssertEqual(log.count(), 0)
    }

    func testLibraryReturnsEmptySnapshot() async throws {
        let log = RadioRequestLog()
        RadioStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "[]")
        }

        let provider = makeProvider()
        let library = try await provider.library()
        XCTAssertEqual(library, .empty)
        XCTAssertTrue(library.likedTracks.isEmpty)
        XCTAssertTrue(library.playlists.isEmpty)
        XCTAssertTrue(library.albums.isEmpty)
        XCTAssertTrue(library.artists.isEmpty)
        XCTAssertEqual(log.count(), 0)
    }
}
