import Foundation
import XCTest
@testable import Ryotunes

// MARK: - Stub URLProtocol

/// URLProtocol stub used to exercise `SoundCloudClient` / `SoundCloudClientID`
/// status handling without touching the network.
final class StubURLProtocol: URLProtocol {

    struct Stub {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    /// Set by each test; reset in `tearDown()`. Tests in this class run serially.
    static var handler: ((URLRequest) throws -> Stub)?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = StubURLProtocol.handler else {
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

// MARK: - Test helpers

private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    private var requests: [URLRequest] = []

    func record(_ request: URLRequest) {
        lock.lock()
        defer { lock.unlock() }
        if let url = request.url {
            urls.append(url)
        }
        requests.append(request)
    }

    func snapshot() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }

    func requestSnapshot() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    func count() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Records calls made to the injected `webAction` transport.
private final class WebActionRecorder: @unchecked Sendable {
    struct Call {
        let method: String
        let url: URL
        let token: String
    }

    private let lock = NSLock()
    private var calls: [Call] = []

    func record(method: String, url: URL, token: String) {
        lock.lock()
        defer { lock.unlock() }
        calls.append(Call(method: method, url: url, token: token))
    }

    func snapshot() -> [Call] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }
}

/// Minimal provider used to check registry routing and ordering.
private struct DummyProvider: MusicProvider {
    let id: ProviderID

    func home() async throws -> [Shelf] { [] }
    func search(_ query: String, kind: SearchKind, offset: Int, limit: Int) async throws -> SearchPage {
        SearchPage(tracks: [])
    }
    func searchMore(_ token: String) async throws -> SearchPage { SearchPage(tracks: []) }
    func track(id: String) async throws -> Track { throw ProviderError.notFound }
    func playlist(id: String) async throws -> PlaylistPage { throw ProviderError.notFound }
    func artist(id: String) async throws -> ArtistPage { throw ProviderError.notFound }
    func related(trackID: String) async throws -> [Track] { [] }
    func resolveStream(_ track: Track) async throws -> StreamInfo { throw ProviderError.unavailable }
    func library() async throws -> LibrarySnapshot { .empty }
    func rate(trackID: String, rating: Rating) async throws { throw ProviderError.signInRequired }
}

// MARK: - Fixtures

private enum Fixture {
    static let track = """
    {
      "id": 123,
      "kind": "track",
      "title": "Midnight Drive",
      "duration": 185000,
      "artwork_url": "https://i1.sndcdn.com/artworks-abc-large.jpg",
      "genre": "Synthwave",
      "playback_count": 1200,
      "permalink_url": "https://soundcloud.com/neon-artist/midnight-drive",
      "track_authorization": "auth-123",
      "user": {
        "id": 7,
        "username": "Neon Artist",
        "permalink": "neon-artist",
        "avatar_url": "https://i1.sndcdn.com/avatars-def-large.jpg"
      },
      "media": {
        "transcodings": [
          {
            "url": "https://api-v2.soundcloud.com/media/soundcloud:tracks:123/abc/stream/hls",
            "preset": "aac_160k",
            "quality": "sq",
            "format": {"protocol": "hls", "mime_type": "audio/mp4"}
          },
          {
            "url": "https://api-v2.soundcloud.com/media/soundcloud:tracks:123/def/stream/hls",
            "preset": "mp3_0_1",
            "quality": "sq",
            "format": {"protocol": "hls", "mime_type": "audio/mpeg"}
          }
        ]
      }
    }
    """

    static let playlist = """
    {
      "id": 55,
      "kind": "playlist",
      "title": "Late Night Mix",
      "user": {"id": 7, "username": "Neon Artist"},
      "artwork_url": "https://i1.sndcdn.com/artworks-pl-large.jpg",
      "is_album": false,
      "track_count": 2,
      "tracks": [
        {
          "id": 1,
          "kind": "track",
          "title": "First",
          "duration": 60000,
          "user": {"id": 7, "username": "Neon Artist"}
        },
        {
          "id": 2,
          "kind": "track",
          "title": "Second Stub"
        }
      ]
    }
    """

    static let album = """
    {
      "id": 56,
      "kind": "playlist",
      "title": "Neon Nights",
      "user": {"id": 7, "username": "Neon Artist"},
      "artwork_url": "https://i1.sndcdn.com/artworks-album-large.jpg",
      "is_album": true,
      "release_date": "2019-05-01T00:00:00Z",
      "track_count": 1,
      "tracks": [
        {"id": 3, "kind": "track", "title": "Track", "user": {"id": 7, "username": "Neon Artist"}}
      ]
    }
    """

    static let systemPlaylist = """
    {
      "urn": "soundcloud:system-playlists:top-50",
      "kind": "system-playlist",
      "permalink": "top-50",
      "title": "Top 50",
      "short_title": "Top 50: Global",
      "calculated_artwork_url": "https://i1.sndcdn.com/artworks-sys-large.jpg",
      "track_count": 3,
      "tracks": [
        {"id": 10, "kind": "track", "title": "Stub"}
      ]
    }
    """

    static let user = """
    {
      "id": 7,
      "username": "Neon Artist",
      "full_name": "Neon",
      "permalink": "neon-artist",
      "avatar_url": "https://i1.sndcdn.com/avatars-def-large.jpg",
      "followers_count": 1234,
      "track_count": 12,
      "verified": true
    }
    """

    static let mixedSelections = """
    {
      "collection": [
        {
          "urn": "soundcloud:selections:charts",
          "title": "Charts",
          "items": {
            "collection": [
              {
                "kind": "playlist",
                "id": 55,
                "title": "Late Night Mix",
                "user": {"id": 7, "username": "Neon Artist"},
                "artwork_url": "https://i1.sndcdn.com/artworks-pl-large.jpg",
                "is_album": false,
                "track_count": 2
              },
              {
                "kind": "system-playlist",
                "urn": "soundcloud:system-playlists:top-50",
                "permalink": "top-50",
                "title": "Top 50",
                "short_title": "Top 50: Global",
                "track_count": 3,
                "tracks": []
              },
              {"kind": "track", "id": 999, "title": "Ignored track"}
            ]
          }
        }
      ],
      "next_href": null
    }
    """

    static let likes = """
    {
      "collection": [
        {"track": {"id": 1, "kind": "track", "title": "Wrapped", "user": {"id": 7, "username": "Neon Artist"}}},
        {"id": 2, "kind": "track", "title": "Bare", "user": {"id": 7, "username": "Neon Artist"}}
      ]
    }
    """
}

// MARK: - Tests

final class SoundCloudTests: XCTestCase {

    override func tearDown() {
        StubURLProtocol.handler = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeSettings() throws -> SettingsStore {
        let db = try AppDatabase.inMemory()
        return SettingsStore(db: db)
    }

    private func makeStubbedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }

    private func stub(
        status: Int = 200,
        body: String,
        headers: [String: String] = [:],
        contentType: String = "application/json"
    ) -> StubURLProtocol.Stub {
        var merged = headers
        if merged["Content-Type"] == nil {
            merged["Content-Type"] = contentType
        }
        return StubURLProtocol.Stub(status: status, headers: merged, body: Data(body.utf8))
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func queryItems(of url: URL?) -> [String: String] {
        guard let url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return [:]
        }
        var result: [String: String] = [:]
        for item in components.queryItems ?? [] {
            result[item.name] = item.value ?? ""
        }
        return result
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

    private func seedClientID(_ settings: SettingsStore) throws {
        try settings.set("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", for: "soundcloud_client_id")
    }

    private func makeAuth(
        token: String = "token-123",
        clientID: String = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        expiresIn: TimeInterval = 3600,
        username: String = "Neon Artist",
        userID: String = "7",
        subject: String? = "7"
    ) -> SoundCloudAuth {
        SoundCloudAuth(
            accessToken: token,
            clientID: clientID,
            expiresAt: Date().addingTimeInterval(expiresIn),
            username: username,
            userID: userID,
            subject: subject
        )
    }

    /// Builds an unsigned JWT (`header.payload.signature`) with a base64url
    /// payload for the auth helper tests.
    private func makeJWT(payload: [String: Any], padding: Bool = false) throws -> String {
        let header = #"{"alg":"HS256","typ":"JWT"}"#
        func encode(_ data: Data) -> String {
            let raw = data.base64EncodedString()
            let urlSafe = raw
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
            return padding ? urlSafe : urlSafe.replacingOccurrences(of: "=", with: "")
        }
        let payloadData = try JSONSerialization.data(withJSONObject: payload, options: [])
        return encode(Data(header.utf8)) + "." + encode(payloadData) + ".signature"
    }

    // MARK: - Decoding and mapping

    func testDecodeTrackAndMapToTrack() throws {
        let track = try decode(SCTrack.self, Fixture.track)
        XCTAssertEqual(track.id, 123)
        XCTAssertEqual(track.kind, "track")
        XCTAssertEqual(track.title, "Midnight Drive")
        XCTAssertEqual(track.duration, 185000)
        XCTAssertEqual(track.trackAuthorization, "auth-123")
        XCTAssertEqual(track.user?.id, 7)
        XCTAssertEqual(track.user?.username, "Neon Artist")
        XCTAssertEqual(track.transcodings.count, 2)
        XCTAssertEqual(track.transcodings.first?.format.protocolName, "hls")
        XCTAssertEqual(track.transcodings.first?.format.mimeType, "audio/mp4")

        let mapped = track.toTrack()
        XCTAssertEqual(mapped.id, "sc:track:123")
        XCTAssertEqual(mapped.title, "Midnight Drive")
        XCTAssertEqual(mapped.artists, ["Neon Artist"])
        XCTAssertEqual(mapped.artistID, "sc:user:7")
        XCTAssertEqual(mapped.album, "")
        XCTAssertEqual(mapped.duration, 185.0, accuracy: 0.0001)
        XCTAssertEqual(mapped.thumbnailURL, "https://i1.sndcdn.com/artworks-abc-t500x500.jpg")
        XCTAssertEqual(mapped.source, .soundcloud)
        XCTAssertNil(mapped.albumID)
        XCTAssertEqual(mapped.rating, .none)

        let card = track.toBrowseItem()
        XCTAssertEqual(card.id, "sc:track:123")
        XCTAssertEqual(card.kind, .song)
        XCTAssertEqual(card.subtitle, "Neon Artist")
        XCTAssertEqual(card.provider, .soundcloud)
    }

    func testTrackMappingThumbnailFallbackUpgradeAndMissingFields() throws {
        let fallbackJSON = """
        {
          "id": 5,
          "kind": "track",
          "title": "No Artwork",
          "user": {"id": 8, "username": "Fallback", "avatar_url": "https://i1.sndcdn.com/avatars-fb-large.jpg"}
        }
        """
        let fallback = try decode(SCTrack.self, fallbackJSON).toTrack()
        XCTAssertEqual(fallback.thumbnailURL, "https://i1.sndcdn.com/avatars-fb-t500x500.jpg")
        XCTAssertEqual(fallback.duration, 0)
        XCTAssertEqual(fallback.artists, ["Fallback"])
        XCTAssertEqual(fallback.artistID, "sc:user:8")

        let unchangedJSON = """
        {
          "id": 6,
          "kind": "track",
          "title": "Original Art",
          "artwork_url": "https://i1.sndcdn.com/artworks-orig.jpg",
          "user": {"id": 8, "username": "Fallback", "avatar_url": "https://i1.sndcdn.com/avatars-fb-large.jpg"}
        }
        """
        let unchanged = try decode(SCTrack.self, unchangedJSON).toTrack()
        XCTAssertEqual(unchanged.thumbnailURL, "https://i1.sndcdn.com/artworks-orig.jpg")

        let stubJSON = """
        {"id": 7, "kind": "track", "title": "Stub", "duration": 1000}
        """
        let stubTrack = try decode(SCTrack.self, stubJSON).toTrack()
        XCTAssertNil(stubTrack.thumbnailURL)
        XCTAssertTrue(stubTrack.artists.isEmpty)
        XCTAssertNil(stubTrack.artistID)
        XCTAssertEqual(stubTrack.duration, 1.0, accuracy: 0.0001)
        XCTAssertEqual(stubTrack.id, "sc:track:7")

        // Tolerant decoding: missing kind/title/user/media do not throw.
        let sparse = try decode(SCTrack.self, #"{"id": 9}"#)
        XCTAssertEqual(sparse.id, 9)
        XCTAssertEqual(sparse.title, "")
        XCTAssertEqual(sparse.kind, "")
        XCTAssertNil(sparse.user)
        XCTAssertTrue(sparse.transcodings.isEmpty)

        // Artwork helper: first `-large.` only, blank -> nil, unchanged otherwise.
        XCTAssertEqual(SoundCloudID.artwork("https://x/a-large.jpg"), "https://x/a-t500x500.jpg")
        XCTAssertEqual(SoundCloudID.artwork("https://x/a-large.jpg-large.jpg"), "https://x/a-t500x500.jpg-large.jpg")
        XCTAssertEqual(SoundCloudID.artwork("https://x/a-original.jpg"), "https://x/a-original.jpg")
        XCTAssertNil(SoundCloudID.artwork("   "))
        XCTAssertNil(SoundCloudID.artwork(nil))
        XCTAssertNil(SoundCloudID.artworkURL(""))
    }

    func testDecodePlaylistMappingAndAlbumCard() throws {
        let playlist = try decode(SCPlaylist.self, Fixture.playlist)
        XCTAssertEqual(playlist.id, 55)
        XCTAssertFalse(playlist.isAlbum)
        XCTAssertEqual(playlist.trackCount, 2)
        XCTAssertEqual(playlist.tracks.count, 2)
        XCTAssertNil(playlist.tracks[1].user)

        let card = playlist.toBrowseItem()
        XCTAssertEqual(card.id, "sc:playlist:55")
        XCTAssertEqual(card.kind, .playlist)
        XCTAssertEqual(card.title, "Late Night Mix")
        XCTAssertEqual(card.subtitle, "Neon Artist · 2 tracks")
        XCTAssertEqual(card.thumbnailURL?.absoluteString, "https://i1.sndcdn.com/artworks-pl-t500x500.jpg")
        XCTAssertEqual(card.provider, .soundcloud)

        let page = playlist.toPlaylistPage(tracks: playlist.tracks)
        XCTAssertEqual(page.id, "sc:playlist:55")
        XCTAssertEqual(page.title, "Late Night Mix")
        XCTAssertEqual(page.subtitle, "Neon Artist · 2 tracks")
        XCTAssertEqual(page.thumbnailURL?.absoluteString, "https://i1.sndcdn.com/artworks-pl-t500x500.jpg")
        XCTAssertEqual(page.tracks.map(\.id), ["sc:track:1", "sc:track:2"])
        XCTAssertEqual(page.tracks[0].artists, ["Neon Artist"])
        XCTAssertTrue(page.tracks[1].artists.isEmpty)

        let album = try decode(SCPlaylist.self, Fixture.album)
        XCTAssertTrue(album.isAlbum)
        let albumCard = album.toBrowseItem()
        XCTAssertEqual(albumCard.id, "sc:playlist:56")
        XCTAssertEqual(albumCard.kind, .album)
        XCTAssertEqual(albumCard.subtitle, "Album · 2019")

        let solo = try decode(SCPlaylist.self, #"{"id": 1, "kind": "playlist", "title": "Solo", "track_count": 1, "tracks": []}"#)
        XCTAssertEqual(solo.toBrowseItem().subtitle, "1 track")
    }

    func testDecodePrivatePlaylistCarriesSecretToken() throws {
        let privateMix = try decode(
            SCPlaylist.self,
            #"{"id": 55, "kind": "playlist", "title": "Secret Mix", "user": {"id": 7, "username": "Neon Artist"}, "secret_token": "s-abc", "track_count": 1, "tracks": []}"#
        )
        XCTAssertEqual(privateMix.secretToken, "s-abc")
        XCTAssertEqual(privateMix.toBrowseItem().id, "sc:playlist:55~s-abc")
        XCTAssertEqual(privateMix.toPlaylistPage(tracks: []).id, "sc:playlist:55~s-abc")

        let publicMix = try decode(
            SCPlaylist.self,
            #"{"id": 55, "kind": "playlist", "title": "Public", "secret_token": "", "track_count": 1, "tracks": []}"#
        )
        XCTAssertNil(publicMix.secretToken)
        XCTAssertEqual(publicMix.toBrowseItem().id, "sc:playlist:55")

        let absent = try decode(
            SCPlaylist.self,
            #"{"id": 55, "kind": "playlist", "title": "Absent", "tracks": []}"#
        )
        XCTAssertNil(absent.secretToken)
        XCTAssertEqual(absent.toBrowseItem().id, "sc:playlist:55")
    }

    func testDecodeSystemPlaylistMapping() throws {
        let system = try decode(SCSystemPlaylist.self, Fixture.systemPlaylist)
        XCTAssertEqual(system.tracks.count, 1)

        let card = system.toBrowseItem()
        XCTAssertEqual(card.id, "sc:system:top-50")
        XCTAssertEqual(card.kind, .playlist)
        XCTAssertEqual(card.title, "Top 50: Global")
        XCTAssertEqual(card.subtitle, "Trending · 3 tracks")
        XCTAssertEqual(card.thumbnailURL?.absoluteString, "https://i1.sndcdn.com/artworks-sys-t500x500.jpg")
        XCTAssertEqual(card.provider, .soundcloud)

        let page = system.toPlaylistPage(tracks: system.tracks)
        XCTAssertEqual(page.id, "sc:system:top-50")
        XCTAssertEqual(page.title, "Top 50")
        XCTAssertEqual(page.subtitle, "SoundCloud")
        XCTAssertEqual(page.tracks.map(\.id), ["sc:track:10"])
    }

    func testDecodeUserAndMapToBrowseItem() throws {
        let user = try decode(SCUser.self, Fixture.user)
        XCTAssertEqual(user.id, 7)
        XCTAssertEqual(user.username, "Neon Artist")
        XCTAssertEqual(user.fullName, "Neon")
        XCTAssertEqual(user.followersCount, 1234)
        XCTAssertEqual(user.trackCount, 12)
        XCTAssertTrue(user.verified)

        let card = user.toBrowseItem()
        XCTAssertEqual(card.id, "sc:user:7")
        XCTAssertEqual(card.kind, .artist)
        XCTAssertEqual(card.title, "Neon Artist")
        XCTAssertNil(card.subtitle)
        XCTAssertEqual(card.thumbnailURL?.absoluteString, "https://i1.sndcdn.com/avatars-def-t500x500.jpg")
        XCTAssertEqual(card.provider, .soundcloud)
    }

    func testDecodeMixedSelections() throws {
        let page = try decode(SCCollection<SCHomeSelection>.self, Fixture.mixedSelections)
        XCTAssertEqual(page.collection.count, 1)
        XCTAssertNil(page.nextHref)

        let selection = try XCTUnwrap(page.collection.first)
        XCTAssertEqual(selection.urn, "soundcloud:selections:charts")
        XCTAssertEqual(selection.title, "Charts")
        XCTAssertEqual(selection.items.count, 3)

        XCTAssertEqual(selection.items[0].kind, "playlist")
        XCTAssertEqual(selection.items[0].playlist?.id, 55)
        XCTAssertNil(selection.items[0].systemPlaylist)

        XCTAssertEqual(selection.items[1].kind, "system-playlist")
        XCTAssertEqual(selection.items[1].systemPlaylist?.shortTitle, "Top 50: Global")
        XCTAssertNil(selection.items[1].playlist)

        XCTAssertEqual(selection.items[2].kind, "track")
        XCTAssertNil(selection.items[2].playlist)
        XCTAssertNil(selection.items[2].systemPlaylist)
    }

    func testDecodeLikesEnvelope() throws {
        let likes = try decode(SCLibraryLikes.self, Fixture.likes)
        XCTAssertEqual(likes.tracks.map(\.id), [1, 2])
        XCTAssertEqual(likes.tracks.map(\.title), ["Wrapped", "Bare"])
    }

    // MARK: - IDs

    func testIDMappingAndParsing() {
        XCTAssertEqual(SoundCloudID.track(123), "sc:track:123")
        XCTAssertEqual(SoundCloudID.user(7), "sc:user:7")
        XCTAssertEqual(SoundCloudID.playlist(55), "sc:playlist:55")
        XCTAssertEqual(SoundCloudID.system("top-50"), "sc:system:top-50")

        XCTAssertEqual(try? SoundCloudID.parseNumeric("sc:track:123", prefix: SoundCloudID.trackPrefix), 123)
        XCTAssertEqual(try? SoundCloudID.parseNumeric("sc:user:7", prefix: SoundCloudID.userPrefix), 7)
        XCTAssertEqual(try? SoundCloudID.parseNumeric("sc:playlist:55", prefix: SoundCloudID.playlistPrefix), 55)

        let badIDs = [
            "sc:track:",
            "sc:track:abc",
            "sc:track:0",
            "sc:track:-5",
            "sc:track:+5",
            "sc:track:12.5",
            "track:123",
            "sc:track: 123",
            "sc:track:99999999999999999999"
        ]
        for bad in badIDs {
            XCTAssertThrowsError(try SoundCloudID.parseNumeric(bad, prefix: SoundCloudID.trackPrefix), "id \(bad)") { error in
                XCTAssertEqual(error as? ProviderError, .notFound)
            }
        }
        XCTAssertThrowsError(try SoundCloudID.parseNumeric("sc:user:7", prefix: SoundCloudID.trackPrefix)) { error in
            XCTAssertEqual(error as? ProviderError, .notFound)
        }
    }

    func testPlaylistIDsCarrySecretToken() throws {
        XCTAssertEqual(SoundCloudID.playlist(55), "sc:playlist:55")
        XCTAssertEqual(SoundCloudID.playlist(55, secret: nil), "sc:playlist:55")
        XCTAssertEqual(SoundCloudID.playlist(55, secret: ""), "sc:playlist:55")
        XCTAssertEqual(SoundCloudID.playlist(55, secret: "s-abc"), "sc:playlist:55~s-abc")

        let plain = try SoundCloudID.parsePlaylistID("sc:playlist:55")
        XCTAssertEqual(plain.number, 55)
        XCTAssertNil(plain.secret)
        let privateMix = try SoundCloudID.parsePlaylistID("sc:playlist:55~s-abc")
        XCTAssertEqual(privateMix.number, 55)
        XCTAssertEqual(privateMix.secret, "s-abc")
        XCTAssertEqual(SoundCloudID.playlist(privateMix.number, secret: privateMix.secret), "sc:playlist:55~s-abc")

        let badIDs = [
            "55",
            "sc:track:55",
            "sc:user:55",
            "sc:playlist:",
            "sc:playlist:abc",
            "sc:playlist:0",
            "sc:playlist:-5",
            "sc:playlist:55~",
            "sc:playlist:55~s abc",
            "sc:playlist:55~s\nabc",
            "sc:playlist:55~s\tabc",
            "sc:playlist:~s-abc",
            "sc:playlist:abc~s-abc"
        ]
        for bad in badIDs {
            XCTAssertThrowsError(try SoundCloudID.parsePlaylistID(bad), "id \(bad)") { error in
                XCTAssertEqual(error as? ProviderError, .notFound, "id \(bad)")
            }
        }
    }

    // MARK: - Transcoding choice

    private func transcoding(
        _ url: String,
        protocolName: String,
        mime: String,
        quality: String?
    ) -> SCTranscoding {
        SCTranscoding(
            url: url,
            preset: nil,
            quality: quality,
            format: SCFormat(protocolName: protocolName, mimeType: mime)
        )
    }

    func testChooseTranscodingPrefersHLSMP4AndQuality() {
        let hlsSqMp4 = transcoding("u-sq-mp4", protocolName: "hls", mime: "audio/mp4", quality: "sq")
        let hlsHqMp4 = transcoding("u-hq-mp4", protocolName: "hls", mime: "audio/mp4", quality: "hq")
        let hlsSqMpeg = transcoding("u-sq-mpeg", protocolName: "hls", mime: "audio/mpeg", quality: "sq")
        let hlsHqMpeg = transcoding("u-hq-mpeg", protocolName: "hls", mime: "audio/mpeg", quality: "hq")
        let progressive = transcoding("u-prog", protocolName: "progressive", mime: "audio/mpeg", quality: "sq")
        let cbc = transcoding("u-cbc", protocolName: "cbc-encrypted-hls", mime: "audio/mp4", quality: "hq")
        let ctr = transcoding("u-ctr", protocolName: "ctr-encrypted-hls", mime: "audio/mp4", quality: "hq")

        // hq over sq within mp4.
        XCTAssertEqual(SoundCloudClient.chooseTranscoding([hlsSqMp4, hlsHqMp4])?.url, "u-hq-mp4")
        XCTAssertEqual(SoundCloudClient.chooseTranscoding([hlsHqMp4, hlsSqMp4])?.url, "u-hq-mp4")
        // mp4 preferred over mpeg regardless of quality.
        XCTAssertEqual(SoundCloudClient.chooseTranscoding([hlsHqMpeg, hlsSqMp4])?.url, "u-sq-mp4")
        XCTAssertEqual(SoundCloudClient.chooseTranscoding([hlsSqMp4, hlsHqMpeg])?.url, "u-sq-mp4")
        // mpeg fallback when no mp4.
        XCTAssertEqual(SoundCloudClient.chooseTranscoding([progressive, hlsHqMpeg])?.url, "u-hq-mpeg")
        XCTAssertEqual(SoundCloudClient.chooseTranscoding([hlsSqMpeg])?.url, "u-sq-mpeg")
        // DRM and progressive are rejected.
        XCTAssertNil(SoundCloudClient.chooseTranscoding([progressive, cbc, ctr]))
        XCTAssertNil(SoundCloudClient.chooseTranscoding([]))
        XCTAssertNil(SoundCloudClient.chooseTranscoding([progressive]))

        // Uppercase protocol accepted; missing quality falls back to first match.
        let upper = transcoding("u-upper", protocolName: "HLS", mime: "audio/mp4", quality: nil)
        XCTAssertEqual(SoundCloudClient.chooseTranscoding([upper])?.url, "u-upper")

        // Unknown mime (neither mp4 nor mpeg) is not chosen.
        let ogg = transcoding("u-ogg", protocolName: "hls", mime: "audio/ogg", quality: "hq")
        XCTAssertNil(SoundCloudClient.chooseTranscoding([ogg]))

        // Empty URL entries are ignored.
        let emptyURL = transcoding("", protocolName: "hls", mime: "audio/mp4", quality: "hq")
        XCTAssertNil(SoundCloudClient.chooseTranscoding([emptyURL]))

        XCTAssertEqual(SoundCloudClient.codec(for: hlsHqMp4), "aac")
        XCTAssertEqual(SoundCloudClient.codec(for: hlsHqMpeg), "mp3")
    }

    // MARK: - Client id discovery (pure helpers)

    func testClientIDExtractionFromHTMLAndJS() {
        let html = """
        <html><head>
        <script crossorigin src="https://a-v2.sndcdn.com/assets/0-abc123.js"></script>
        <script crossorigin src="https://a-v2.sndcdn.com/assets/49-def456.js"></script>
        <script src="https://example.com/not-sndcdn.js"></script>
        </head></html>
        """
        XCTAssertEqual(SoundCloudClientID.extractScriptURLs(fromHTML: html), [
            "https://a-v2.sndcdn.com/assets/0-abc123.js",
            "https://a-v2.sndcdn.com/assets/49-def456.js"
        ])
        XCTAssertTrue(SoundCloudClientID.extractScriptURLs(fromHTML: "<html></html>").isEmpty)

        XCTAssertEqual(
            SoundCloudClientID.extractClientID(fromJS: #"var c={client_id:"0123456789abcdef0123456789abcdef"};"#),
            "0123456789abcdef0123456789abcdef"
        )
        XCTAssertEqual(
            SoundCloudClientID.extractClientID(fromJS: #"window.x = { client_id : "ABCDEFGHIJKLMNOPQRSTUVWXYZ012345" }"#),
            "ABCDEFGHIJKLMNOPQRSTUVWXYZ012345"
        )
        XCTAssertNil(SoundCloudClientID.extractClientID(fromJS: #"client_id:"short""#))
        XCTAssertNil(SoundCloudClientID.extractClientID(fromJS: #"client_id:"0123456789abcdef0123456789abcdef0""#))
        XCTAssertNil(SoundCloudClientID.extractClientID(fromJS: #"client_id:"0123456789abcdef0123456789abcde-""#))
        XCTAssertNil(SoundCloudClientID.extractClientID(fromJS: "no id here"))

        XCTAssertTrue(SoundCloudClientID.isValidClientID("3uJIGBRwdofKn6QKzONvDxUM1Vs4bTv9"))
        XCTAssertFalse(SoundCloudClientID.isValidClientID("3uJIGBRwdofKn6QKzONvDxUM1Vs4bTv"))
        XCTAssertFalse(SoundCloudClientID.isValidClientID("3uJIGBRwdofKn6QKzONvDxUM1Vs4bTv99"))
        XCTAssertFalse(SoundCloudClientID.isValidClientID("3uJIGBRwdofKn6QKzONvDxUM1Vs4bTv-"))
        XCTAssertFalse(SoundCloudClientID.isValidClientID(""))
    }

    // MARK: - Client id discovery (stubbed network)

    func testClientIDDiscoveryFetchesNewestScriptAndPersists() async throws {
        let settings = try makeSettings()
        let log = RequestLog()
        let html = """
        <script src="https://a-v2.sndcdn.com/assets/old.js"></script>
        <script src="https://a-v2.sndcdn.com/assets/new.js"></script>
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.host == "soundcloud.com" {
                return self.stub(body: html, contentType: "text/html")
            }
            if url.host == "a-v2.sndcdn.com" {
                if url.path == "/assets/new.js" {
                    return self.stub(
                        body: #"var a={client_id:"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"};"#,
                        contentType: "application/javascript"
                    )
                }
                if url.path == "/assets/old.js" {
                    return self.stub(
                        body: #"var a={client_id:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"};"#,
                        contentType: "application/javascript"
                    )
                }
            }
            return self.stub(status: 404, body: "{}")
        }

        let session = makeStubbedSession()
        let clientID = SoundCloudClientID(settings: settings, session: session)

        let first = await clientID.clientID()
        XCTAssertEqual(first, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        XCTAssertEqual(settings.string("soundcloud_client_id"), "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        // Newest script (last in document order) is fetched first and stops discovery.
        XCTAssertEqual(log.snapshot().map(\.path), ["/", "/assets/new.js"])

        // Second call is served from the in-memory cache: no new requests.
        let second = await clientID.clientID()
        XCTAssertEqual(second, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        XCTAssertEqual(log.snapshot().count, 2)
    }

    func testClientIDUsesPersistedSettingWithoutNetwork() async throws {
        let settings = try makeSettings()
        try settings.set("dddddddddddddddddddddddddddddddd", for: "soundcloud_client_id")
        StubURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let clientID = SoundCloudClientID(settings: settings, session: makeStubbedSession())
        let id = await clientID.clientID()
        XCTAssertEqual(id, "dddddddddddddddddddddddddddddddd")
    }

    func testClientIDIgnoresInvalidPersistedSetting() async throws {
        let settings = try makeSettings()
        try settings.set("not-a-valid-id", for: "soundcloud_client_id")
        StubURLProtocol.handler = { request in
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.host == "soundcloud.com" {
                return self.stub(
                    body: #"<script src="https://a-v2.sndcdn.com/assets/app.js"></script>"#,
                    contentType: "text/html"
                )
            }
            return self.stub(
                body: #"client_id = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee";"#,
                contentType: "application/javascript"
            )
        }
        let clientID = SoundCloudClientID(settings: settings, session: makeStubbedSession())
        let id = await clientID.clientID()
        XCTAssertEqual(id, "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee")
        XCTAssertEqual(settings.string("soundcloud_client_id"), "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee")
    }

    func testClientIDFallsBackWhenScrapingFailsAndRefreshesOnInvalidate() async throws {
        let settings = try makeSettings()
        StubURLProtocol.handler = { _ in self.stub(status: 500, body: "down") }
        let session = makeStubbedSession()
        let clientID = SoundCloudClientID(settings: settings, session: session)

        let fallback = await clientID.clientID()
        XCTAssertEqual(fallback, SoundCloudClientID.fallbackClientID)
        XCTAssertEqual(fallback, "3uJIGBRwdofKn6QKzONvDxUM1Vs4bTv9")
        // The fallback is not persisted, so a later invalidate() rediscovers.
        XCTAssertNil(settings.string("soundcloud_client_id"))

        await clientID.invalidate()
        StubURLProtocol.handler = { request in
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.host == "soundcloud.com" {
                return self.stub(
                    body: #"<script src="https://a-v2.sndcdn.com/assets/app.js"></script>"#,
                    contentType: "text/html"
                )
            }
            return self.stub(
                body: #"client_id:"cccccccccccccccccccccccccccccccc""#,
                contentType: "application/javascript"
            )
        }
        let refreshed = await clientID.clientID()
        XCTAssertEqual(refreshed, "cccccccccccccccccccccccccccccccc")
        XCTAssertEqual(settings.string("soundcloud_client_id"), "cccccccccccccccccccccccccccccccc")
    }

    func testClientIDRetriesDiscoveryAfterFallbackWithoutInvalidate() async throws {
        let settings = try makeSettings()
        let counter = Counter()
        StubURLProtocol.handler = { request in
            if counter.next() == 1 {
                return self.stub(status: 500, body: "down")
            }
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.host == "soundcloud.com" {
                return self.stub(
                    body: #"<script src="https://a-v2.sndcdn.com/assets/app.js"></script>"#,
                    contentType: "text/html"
                )
            }
            return self.stub(
                body: #"client_id:"cccccccccccccccccccccccccccccccc""#,
                contentType: "application/javascript"
            )
        }
        let clientID = SoundCloudClientID(settings: settings, session: makeStubbedSession())

        let fallback = await clientID.clientID()
        XCTAssertEqual(fallback, SoundCloudClientID.fallbackClientID)
        XCTAssertNil(settings.string("soundcloud_client_id"))

        // The fallback is not memoised: the next call retries discovery
        // without waiting for a 401/403 invalidate.
        let discovered = await clientID.clientID()
        XCTAssertEqual(discovered, "cccccccccccccccccccccccccccccccc")
        XCTAssertEqual(settings.string("soundcloud_client_id"), "cccccccccccccccccccccccccccccccc")
    }

    // MARK: - Client status mapping

    func testClientRetriesOnceAfter401WithRediscoveredClientID() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let searchBody = """
        {"collection":[{"id":1,"kind":"track","title":"Recovered","user":{"id":7,"username":"Neon Artist"}}],"next_href":null}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.host == "soundcloud.com" {
                return self.stub(
                    body: #"<script src="https://a-v2.sndcdn.com/assets/app.js"></script>"#,
                    contentType: "text/html"
                )
            }
            if url.host == "a-v2.sndcdn.com" {
                return self.stub(
                    body: #"var x={client_id:"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"};"#,
                    contentType: "application/javascript"
                )
            }
            let clientID = self.queryItems(of: url)["client_id"]
            if clientID == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" {
                return self.stub(status: 401, body: #"{"error":"unauthorized"}"#)
            }
            if clientID == "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" {
                return self.stub(body: searchBody)
            }
            return self.stub(status: 403, body: "{}")
        }

        let session = makeStubbedSession()
        let clientID = SoundCloudClientID(settings: settings, session: session)
        let client = SoundCloudClient(clientID: clientID, session: session, retryDelays: [])
        let page: SCCollection<SCTrack> = try await client.get("/search/tracks", query: ["q": "neon"])

        XCTAssertEqual(page.collection.map(\.title), ["Recovered"])
        let apiRequests = log.snapshot().filter { $0.host == "api-v2.soundcloud.com" }
        XCTAssertEqual(apiRequests.count, 2)
        XCTAssertEqual(queryItems(of: apiRequests[0])["client_id"], "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        XCTAssertEqual(queryItems(of: apiRequests[1])["client_id"], "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        XCTAssertEqual(settings.string("soundcloud_client_id"), "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    }

    func testClientThrowsHTTP401WhenRetryIsAlsoUnauthorized() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        StubURLProtocol.handler = { request in
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.host == "soundcloud.com" {
                // No script tags: discovery falls back to the public client id.
                return self.stub(body: "<html></html>", contentType: "text/html")
            }
            return self.stub(status: 401, body: "{}")
        }
        let session = makeStubbedSession()
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: []
        )
        await expectProviderError(.http(401)) {
            let _: SCCollection<SCTrack> = try await client.get("/search/tracks", query: ["q": "x"])
        }
    }

    func testClientMaps404ToNotFound() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        StubURLProtocol.handler = { _ in self.stub(status: 404, body: "{}") }
        let session = makeStubbedSession()
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: []
        )
        await expectProviderError(.notFound) {
            let _: SCTrack = try await client.get("/tracks/999")
        }
    }

    func testClientRetries429BoundedThenThrowsHTTP429() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 429, body: "{}", headers: ["Retry-After": "0"])
        }
        let session = makeStubbedSession()
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [0, 0]
        )
        await expectProviderError(.http(429)) {
            let _: SCCollection<SCTrack> = try await client.get("/search/tracks", query: ["q": "x"])
        }
        // 1 initial attempt + 2 retries.
        XCTAssertEqual(log.snapshot().count, 3)
    }

    func testClientRecoversAfter429() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let counter = Counter()
        StubURLProtocol.handler = { _ in
            if counter.next() == 1 {
                return self.stub(status: 429, body: "{}")
            }
            return self.stub(body: #"{"collection":[],"next_href":null}"#)
        }
        let session = makeStubbedSession()
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [0]
        )
        let page: SCCollection<SCTrack> = try await client.get("/search/tracks", query: ["q": "x"])
        XCTAssertTrue(page.collection.isEmpty)
        XCTAssertEqual(counter.next(), 3)
    }

    func testClientMapsServerAndTransportErrorsToOffline() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let session = makeStubbedSession()
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: []
        )

        StubURLProtocol.handler = { _ in self.stub(status: 503, body: "down") }
        await expectProviderError(.offline) {
            let _: SCTrack = try await client.get("/tracks/1")
        }

        StubURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        await expectProviderError(.offline) {
            let _: SCTrack = try await client.get("/tracks/1")
        }
    }

    func testClientMapsCancelledTransportToCancellationError() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let session = makeStubbedSession()
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: []
        )
        StubURLProtocol.handler = { _ in throw URLError(.cancelled) }
        do {
            let _: SCTrack = try await client.get("/tracks/1")
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            // Expected: cancellation is not reported as being offline.
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }
    }

    func testClientMapsDecodeFailureToDecoding() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        StubURLProtocol.handler = { _ in self.stub(body: "not json") }
        let session = makeStubbedSession()
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: []
        )
        do {
            let _: SCTrack = try await client.get("/tracks/1")
            XCTFail("expected decoding error")
        } catch let error as ProviderError {
            guard case .decoding = error else {
                XCTFail("expected .decoding, got \(error)")
                return
            }
        }
    }

    // MARK: - Stream resolution

    func testResolveStreamPicksHLSMP4AndSendsAuthQuery() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let trackBody = """
        {
          "id": 42,
          "kind": "track",
          "title": "Playable",
          "duration": 1000,
          "track_authorization": "auth-token-123",
          "user": {"id": 7, "username": "Neon Artist"},
          "media": {
            "transcodings": [
              {"url": "https://api-v2.soundcloud.com/media/42/prog", "quality": "sq", "format": {"protocol": "progressive", "mime_type": "audio/mpeg"}},
              {"url": "https://api-v2.soundcloud.com/media/42/drm", "quality": "hq", "format": {"protocol": "cbc-encrypted-hls", "mime_type": "audio/mp4"}},
              {"url": "https://api-v2.soundcloud.com/media/42/sq-mpeg", "quality": "sq", "format": {"protocol": "hls", "mime_type": "audio/mpeg"}},
              {"url": "https://cf-media.sndcdn.com/42-sq-mp4.playlist?secret_token=keepme", "quality": "sq", "format": {"protocol": "hls", "mime_type": "audio/mp4"}},
              {"url": "https://cf-media.sndcdn.com/42-hq-mp4.playlist?secret_token=keepme", "quality": "hq", "format": {"protocol": "hls", "mime_type": "audio/mp4"}}
            ]
          }
        }
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.host == "api-v2.soundcloud.com", url.path == "/tracks/42" {
                return self.stub(body: trackBody)
            }
            if url.host == "cf-media.sndcdn.com", url.path == "/42-hq-mp4.playlist" {
                return self.stub(body: #"{"url":"https://cf-hls-media.sndcdn.com/playlist/abc.m3u8?token=xyz"}"#)
            }
            return self.stub(status: 404, body: "{}")
        }

        let session = makeStubbedSession()
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: []
        )
        let stream = try await client.resolveStream(trackID: 42)

        XCTAssertEqual(stream.url.absoluteString, "https://cf-hls-media.sndcdn.com/playlist/abc.m3u8?token=xyz")
        XCTAssertEqual(stream.codec, "aac")
        XCTAssertEqual(stream.headers, ["User-Agent": SoundCloudClient.userAgent])
        XCTAssertEqual(stream.headers["User-Agent"], SoundCloudClientID.userAgent)
        XCTAssertNil(stream.expiresAt)

        let transcodingRequest = try XCTUnwrap(log.snapshot().first { $0.host == "cf-media.sndcdn.com" })
        let query = queryItems(of: transcodingRequest)
        XCTAssertEqual(query["client_id"], "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        XCTAssertEqual(query["track_authorization"], "auth-token-123")
        XCTAssertEqual(query["secret_token"], "keepme")
    }

    func testResolveStreamThrowsUnavailableWhenNoPlayableTranscoding() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let trackBody = """
        {"id": 43, "kind": "track", "title": "Locked", "user": {"id": 7, "username": "Neon Artist"},
         "media": {"transcodings": [
            {"url": "https://api-v2.soundcloud.com/media/43/prog", "quality": "sq", "format": {"protocol": "progressive", "mime_type": "audio/mpeg"}},
            {"url": "https://api-v2.soundcloud.com/media/43/drm", "quality": "hq", "format": {"protocol": "ctr-encrypted-hls", "mime_type": "audio/mp4"}}
         ]}}
        """
        StubURLProtocol.handler = { _ in self.stub(body: trackBody) }
        let session = makeStubbedSession()
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: []
        )
        await expectProviderError(.unavailable) {
            _ = try await client.resolveStream(trackID: 43)
        }
    }

    func testBuildURLPreservesExistingQueryAndEncodesValues() throws {
        let base = try XCTUnwrap(URL(string: "https://cf-media.sndcdn.com/a.playlist?secret_token=keepme"))
        let url = SoundCloudClient.buildURL(
            base: base,
            query: ["track_authorization": "a+b/c=d", "q": "björk"],
            clientID: "cid"
        )
        let absolute = url.absoluteString
        XCTAssertTrue(absolute.hasPrefix("https://cf-media.sndcdn.com/a.playlist?"))
        XCTAssertTrue(absolute.contains("secret_token=keepme"))
        XCTAssertTrue(absolute.contains("client_id=cid"))
        XCTAssertTrue(absolute.contains("track_authorization=a%2Bb%2Fc%3Dd"))
        XCTAssertTrue(absolute.contains("q=bj%C3%B6rk"))

        let query = queryItems(of: url)
        XCTAssertEqual(query["track_authorization"], "a+b/c=d")
        XCTAssertEqual(query["q"], "björk")
        XCTAssertEqual(query["secret_token"], "keepme")
        XCTAssertEqual(query["client_id"], "cid")
    }

    // MARK: - Provider

    func testProviderHomeBuildsShelvesFromMixedSelections() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: Fixture.mixedSelections)
        }
        let provider = SoundCloudProvider(settings: settings, session: makeStubbedSession())
        let shelves = try await provider.home()

        XCTAssertEqual(shelves.count, 1)
        let shelf = try XCTUnwrap(shelves.first)
        XCTAssertEqual(shelf.id, "soundcloud:selections:charts")
        XCTAssertEqual(shelf.title, "Charts")
        XCTAssertEqual(shelf.items.map(\.id), [
            "sc:playlist:55",
            "sc:system:top-50"
        ])
        XCTAssertEqual(shelf.items.map(\.kind), [.playlist, .playlist])
        XCTAssertEqual(shelf.items.last?.subtitle, "Trending · 3 tracks")

        XCTAssertEqual(log.snapshot().first?.path, "/mixed-selections")
        XCTAssertEqual(queryItems(of: log.snapshot().first)["limit"], "20")
    }

    func testSearchTokenRoundTripAndSearchMoreContinuation() async throws {
        let token = SoundCloudSearchToken(kind: "tracks", query: "neon nights", offset: 2)
        let encoded = try XCTUnwrap(SoundCloudProvider.encodeSearchToken(token))
        XCTAssertFalse(encoded.contains("="))
        XCTAssertFalse(encoded.contains("+"))
        XCTAssertFalse(encoded.contains("/"))
        XCTAssertEqual(SoundCloudProvider.decodeSearchToken(encoded), token)
        XCTAssertNil(SoundCloudProvider.decodeSearchToken(""))
        XCTAssertNil(SoundCloudProvider.decodeSearchToken("!!!not-base64!!!"))
        let wrongKindToken = SoundCloudSearchToken(kind: "albums", query: "x", offset: 0)
        let wrongKind = try XCTUnwrap(SoundCloudProvider.encodeSearchToken(wrongKindToken))
        // The codec is generic; `searchMore` rejects unsupported kinds below.
        XCTAssertEqual(SoundCloudProvider.decodeSearchToken(wrongKind), wrongKindToken)

        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let page1 = """
        {"collection":[
          {"id": 1, "kind": "track", "title": "One", "user": {"id": 7, "username": "Neon Artist"}},
          {"id": 2, "kind": "track", "title": "Two", "user": {"id": 7, "username": "Neon Artist"}}
        ],"next_href":"https://api-v2.soundcloud.com/search/tracks?q=neon%20nights&offset=2"}
        """
        let page2 = """
        {"collection":[
          {"id": 3, "kind": "track", "title": "Three", "user": {"id": 7, "username": "Neon Artist"}}
        ],"next_href":null}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            let query = self.queryItems(of: url)
            if query["offset"] == "2" {
                return self.stub(body: page2)
            }
            return self.stub(body: page1)
        }
        let provider = SoundCloudProvider(settings: settings, session: makeStubbedSession())

        let first = try await provider.search("neon nights", kind: .tracks)
        XCTAssertEqual(first.tracks.map(\.title), ["One", "Two"])
        let nextToken = try XCTUnwrap(first.next)

        let second = try await provider.searchMore(nextToken)
        XCTAssertEqual(second.tracks.map(\.title), ["Three"])
        XCTAssertNil(second.next)

        let requests = log.snapshot()
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].path, "/search/tracks")
        XCTAssertEqual(queryItems(of: requests[0])["q"], "neon nights")
        XCTAssertEqual(queryItems(of: requests[0])["limit"], "20")
        XCTAssertEqual(queryItems(of: requests[0])["offset"], "0")
        XCTAssertEqual(queryItems(of: requests[1])["q"], "neon nights")
        XCTAssertEqual(queryItems(of: requests[1])["limit"], "20")
        XCTAssertEqual(queryItems(of: requests[1])["offset"], "2")

        await expectProviderError(.decoding("Invalid SoundCloud search continuation")) {
            _ = try await provider.searchMore("not-a-token")
        }
        await expectProviderError(.decoding("Invalid SoundCloud search continuation")) {
            _ = try await provider.searchMore(wrongKind)
        }
    }

    func testSearchPageDefaultsAndDefaultSupportedKinds() async throws {
        let empty = SearchPage()
        XCTAssertTrue(empty.tracks.isEmpty)
        XCTAssertTrue(empty.items.isEmpty)
        XCTAssertNil(empty.next)

        let dummy: any MusicProvider = DummyProvider(id: .soundcloud)
        XCTAssertEqual(dummy.supportedSearchKinds, [.tracks])

        let settings = try makeSettings()
        try seedClientID(settings)
        let provider = SoundCloudProvider(settings: settings, session: makeStubbedSession())
        XCTAssertEqual(provider.supportedSearchKinds, [.tracks, .playlists, .artists])
    }

    func testProviderSearchPlaylistsMapsCardsAndPagesByKind() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let page1 = """
        {"collection":[
          {"id": 55, "kind": "playlist", "title": "Mix", "user": {"id": 7, "username": "Neon Artist"}, "artwork_url": "https://i1.sndcdn.com/artworks-pl-large.jpg", "is_album": false, "track_count": 2},
          {"id": 56, "kind": "playlist", "title": "Neon Nights", "user": {"id": 7, "username": "Neon Artist"}, "artwork_url": "https://i1.sndcdn.com/artworks-album-large.jpg", "is_album": true, "release_date": "2019-05-01T00:00:00Z", "track_count": 1},
          {"id": 57, "kind": "playlist", "title": "Secret Mix", "secret_token": "s-abc", "track_count": 1},
          {"id": 0, "kind": "playlist", "title": "Bad"},
          {"id": 58, "kind": "playlist", "title": ""},
          null
        ],"next_href":"https://api-v2.soundcloud.com/search/playlists?q=neon&offset=3"}
        """
        let page2 = """
        {"collection":[
          {"id": 59, "kind": "playlist", "title": "Last", "track_count": 1}
        ],"next_href":null}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if self.queryItems(of: url)["offset"] == "3" {
                return self.stub(body: page2)
            }
            return self.stub(body: page1)
        }
        let provider = SoundCloudProvider(settings: settings, session: makeStubbedSession())

        let first = try await provider.search("neon", kind: .playlists, offset: 0, limit: 20)
        XCTAssertTrue(first.tracks.isEmpty)
        XCTAssertEqual(first.items.map(\.title), ["Mix", "Neon Nights", "Secret Mix"])
        XCTAssertEqual(first.items.map(\.kind), [.playlist, .album, .playlist])
        XCTAssertEqual(first.items.map(\.id), ["sc:playlist:55", "sc:playlist:56", "sc:playlist:57~s-abc"])
        XCTAssertEqual(first.items.map(\.subtitle), ["Neon Artist · 2 tracks", "Album · 2019", "1 track"])
        XCTAssertEqual(
            first.items.first?.thumbnailURL?.absoluteString,
            "https://i1.sndcdn.com/artworks-pl-t500x500.jpg"
        )
        XCTAssertTrue(first.items.allSatisfy { $0.provider == .soundcloud })

        let token = try XCTUnwrap(first.next)
        let decoded = try XCTUnwrap(SoundCloudProvider.decodeSearchToken(token))
        XCTAssertEqual(decoded, SoundCloudSearchToken(kind: "playlists", query: "neon", offset: 3))

        let second = try await provider.searchMore(token)
        XCTAssertTrue(second.tracks.isEmpty)
        XCTAssertEqual(second.items.map(\.id), ["sc:playlist:59"])
        XCTAssertEqual(second.items.map(\.title), ["Last"])
        XCTAssertNil(second.next)

        let urls = log.snapshot()
        XCTAssertEqual(urls.map(\.path), ["/search/playlists", "/search/playlists"])
        XCTAssertEqual(queryItems(of: urls[0])["q"], "neon")
        XCTAssertEqual(queryItems(of: urls[0])["limit"], "20")
        XCTAssertEqual(queryItems(of: urls[0])["offset"], "0")
        XCTAssertEqual(queryItems(of: urls[1])["q"], "neon")
        XCTAssertEqual(queryItems(of: urls[1])["limit"], "20")
        XCTAssertEqual(queryItems(of: urls[1])["offset"], "3")
    }

    func testProviderSearchArtistsMapsCardsAndPagesByKind() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let page1 = """
        {"collection":[
          {"id": 7, "username": "Neon Artist", "full_name": "Neon", "avatar_url": "https://i1.sndcdn.com/avatars-def-large.jpg"},
          {"id": 8, "username": "Second", "avatar_url": "https://i1.sndcdn.com/avatars-2-large.jpg"},
          {"id": 0, "username": "Bad"},
          {"id": 9, "username": "   "},
          null
        ],"next_href":"https://api-v2.soundcloud.com/search/users?q=neon&offset=2"}
        """
        let page2 = """
        {"collection":[
          {"id": 10, "username": "Third"}
        ],"next_href":null}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if self.queryItems(of: url)["offset"] == "2" {
                return self.stub(body: page2)
            }
            return self.stub(body: page1)
        }
        let provider = SoundCloudProvider(settings: settings, session: makeStubbedSession())

        let first = try await provider.search("neon", kind: .artists, offset: 0, limit: 20)
        XCTAssertTrue(first.tracks.isEmpty)
        XCTAssertEqual(first.items.map(\.id), ["sc:user:7", "sc:user:8"])
        XCTAssertEqual(first.items.map(\.kind), [.artist, .artist])
        XCTAssertEqual(first.items.map(\.title), ["Neon Artist", "Second"])
        XCTAssertEqual(first.items.map(\.subtitle), ["Artist", "Artist"])
        XCTAssertEqual(
            first.items.first?.thumbnailURL?.absoluteString,
            "https://i1.sndcdn.com/avatars-def-t500x500.jpg"
        )
        XCTAssertTrue(first.items.allSatisfy { $0.provider == .soundcloud })

        let token = try XCTUnwrap(first.next)
        let decoded = try XCTUnwrap(SoundCloudProvider.decodeSearchToken(token))
        XCTAssertEqual(decoded, SoundCloudSearchToken(kind: "artists", query: "neon", offset: 2))

        let second = try await provider.searchMore(token)
        XCTAssertEqual(second.items.map(\.id), ["sc:user:10"])
        XCTAssertEqual(second.items.map(\.title), ["Third"])
        XCTAssertNil(second.next)

        let urls = log.snapshot()
        XCTAssertEqual(urls.map(\.path), ["/search/users", "/search/users"])
        XCTAssertEqual(queryItems(of: urls[0])["q"], "neon")
        XCTAssertEqual(queryItems(of: urls[0])["limit"], "20")
        XCTAssertEqual(queryItems(of: urls[0])["offset"], "0")
        XCTAssertEqual(queryItems(of: urls[1])["q"], "neon")
        XCTAssertEqual(queryItems(of: urls[1])["limit"], "20")
        XCTAssertEqual(queryItems(of: urls[1])["offset"], "2")
    }

    func testProviderSearchEmptyPagesEmitNoTokenAndAlbumsMakeNoRequest() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.path == "/search/playlists" {
                return self.stub(body: #"{"collection":[],"next_href":"https://api-v2.soundcloud.com/search/playlists?offset=1"}"#)
            }
            if url.path == "/search/users" {
                return self.stub(body: #"{"collection":[],"next_href":"https://api-v2.soundcloud.com/search/users?offset=1"}"#)
            }
            return self.stub(status: 404, body: "{}")
        }
        let provider = SoundCloudProvider(settings: settings, session: makeStubbedSession())

        let albums = try await provider.search("neon", kind: .albums, offset: 0, limit: 20)
        XCTAssertTrue(albums.tracks.isEmpty)
        XCTAssertTrue(albums.items.isEmpty)
        XCTAssertNil(albums.next)
        XCTAssertTrue(log.snapshot().isEmpty)

        let playlists = try await provider.search("neon", kind: .playlists, offset: 0, limit: 20)
        XCTAssertTrue(playlists.items.isEmpty)
        XCTAssertNil(playlists.next)
        let artists = try await provider.search("neon", kind: .artists, offset: 0, limit: 20)
        XCTAssertTrue(artists.items.isEmpty)
        XCTAssertNil(artists.next)

        let bogus = try XCTUnwrap(SoundCloudProvider.encodeSearchToken(
            SoundCloudSearchToken(kind: "bogus", query: "neon", offset: 0)
        ))
        let albumsToken = try XCTUnwrap(SoundCloudProvider.encodeSearchToken(
            SoundCloudSearchToken(kind: "albums", query: "neon", offset: 0)
        ))
        let countBefore = log.snapshot().count
        await expectProviderError(.decoding("Invalid SoundCloud search continuation")) {
            _ = try await provider.searchMore(bogus)
        }
        await expectProviderError(.decoding("Invalid SoundCloud search continuation")) {
            _ = try await provider.searchMore(albumsToken)
        }
        XCTAssertEqual(log.snapshot().count, countBefore)
    }

    func testProviderPlaylistHydratesStubsInChunksOf50() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let stubCount = 52
        let embedded = #"{"id": 500, "kind": "track", "title": "Embedded", "duration": 1000, "user": {"id": 7, "username": "Neon Artist"}}"#
        let stubs = (1...stubCount)
            .map { #"{"id": \#($0), "kind": "track", "title": "Stub \#($0)"}"# }
            .joined(separator: ",")
        let playlistBody = """
        {"id": 77, "kind": "playlist", "title": "Big Mix", "user": {"id": 7, "username": "Neon Artist"}, "track_count": \(stubCount + 1), "tracks": [\(embedded),\(stubs)]}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.path == "/playlists/77" {
                return self.stub(body: playlistBody)
            }
            if url.path == "/tracks" {
                let ids = (self.queryItems(of: url)["ids"] ?? "").split(separator: ",").map { String($0) }
                let rows = ids.map { id in
                    "{\"id\": \(id), \"kind\": \"track\", \"title\": \"Full \(id)\", \"duration\": 2000, \"user\": {\"id\": 7, \"username\": \"Neon Artist\"}}"
                }.joined(separator: ",")
                return self.stub(body: "[\(rows)]")
            }
            return self.stub(status: 404, body: "{}")
        }
        let provider = SoundCloudProvider(settings: settings, session: makeStubbedSession())
        let page = try await provider.playlist(id: "sc:playlist:77")

        XCTAssertEqual(page.id, "sc:playlist:77")
        XCTAssertEqual(page.title, "Big Mix")
        XCTAssertEqual(page.subtitle, "Neon Artist · 53 tracks")
        XCTAssertEqual(page.tracks.count, stubCount + 1)
        XCTAssertEqual(page.tracks.first?.title, "Embedded")
        XCTAssertEqual(page.tracks[1].title, "Full 1")
        XCTAssertEqual(page.tracks.last?.title, "Full 52")
        XCTAssertEqual(page.tracks[1].artists, ["Neon Artist"])
        XCTAssertEqual(page.tracks[1].duration, 2.0, accuracy: 0.0001)

        let trackRequests = log.snapshot().filter { $0.path == "/tracks" }
        XCTAssertEqual(trackRequests.count, 2)
        let firstIDs = (queryItems(of: trackRequests[0])["ids"] ?? "").split(separator: ",")
        let secondIDs = (queryItems(of: trackRequests[1])["ids"] ?? "").split(separator: ",")
        XCTAssertEqual(firstIDs.count, 50)
        XCTAssertEqual(secondIDs.count, 2)
        XCTAssertEqual(secondIDs.map { String($0) }, ["51", "52"])
    }

    func testProviderPlaylistSendsSecretTokenAndKeepsID() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let call = Counter()
        let playlistBody = """
        {"id": 77, "kind": "playlist", "title": "Private Mix", "secret_token": "s-secret", "user": {"id": 7, "username": "Neon Artist"}, "track_count": 1, "tracks": [{"id": 10, "kind": "track", "title": "Embedded", "user": {"id": 7, "username": "Neon Artist"}}]}
        """
        let bodyWithoutSecret = """
        {"id": 77, "kind": "playlist", "title": "Private Mix", "user": {"id": 7, "username": "Neon Artist"}, "track_count": 1, "tracks": [{"id": 10, "kind": "track", "title": "Embedded", "user": {"id": 7, "username": "Neon Artist"}}]}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.path == "/playlists/77" {
                // A private playlist answers 404 unless secret_token matches.
                guard self.queryItems(of: url)["secret_token"] == "s-secret" else {
                    return self.stub(status: 404, body: "{}")
                }
                // The first response carries secret_token; the second omits it
                // to prove the requested secret is preserved on the page id.
                if call.next() == 1 {
                    return self.stub(body: playlistBody)
                }
                return self.stub(body: bodyWithoutSecret)
            }
            return self.stub(status: 404, body: "{}")
        }
        let provider = SoundCloudProvider(settings: settings, session: makeStubbedSession())
        let page = try await provider.playlist(id: "sc:playlist:77~s-secret")

        XCTAssertEqual(page.id, "sc:playlist:77~s-secret")
        XCTAssertEqual(page.title, "Private Mix")
        XCTAssertEqual(page.tracks.map(\.title), ["Embedded"])
        let request = try XCTUnwrap(log.snapshot().first)
        XCTAssertEqual(request.path, "/playlists/77")
        XCTAssertEqual(queryItems(of: request)["secret_token"], "s-secret")
        XCTAssertEqual(queryItems(of: request)["client_id"], "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")

        let fallback = try await provider.playlist(id: "sc:playlist:77~s-secret")
        XCTAssertEqual(fallback.id, "sc:playlist:77~s-secret")
        XCTAssertEqual(fallback.title, "Private Mix")
        XCTAssertEqual(fallback.tracks.map(\.title), ["Embedded"])
    }

    func testProviderSystemPlaylistUsesEncodedPathAndHydrates() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let body = """
        {"urn": "soundcloud:system-playlists:top-50", "kind": "system-playlist", "permalink": "top-50", "title": "Top 50", "short_title": "Top 50: Global", "calculated_artwork_url": "https://i1.sndcdn.com/artworks-sys-large.jpg", "track_count": 1, "tracks": [{"id": 10, "kind": "track", "title": "Stub"}]}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.absoluteString.contains("/system-playlists/soundcloud%3Asystem-playlists%3Atop-50") {
                return self.stub(body: body)
            }
            if url.path == "/tracks" {
                return self.stub(
                    body: #"[{"id": 10, "kind": "track", "title": "Hydrated", "duration": 3000, "user": {"id": 7, "username": "Neon Artist"}}]"#
                )
            }
            return self.stub(status: 404, body: "{}")
        }
        let provider = SoundCloudProvider(settings: settings, session: makeStubbedSession())
        let page = try await provider.playlist(id: "sc:system:top-50")

        XCTAssertEqual(page.id, "sc:system:top-50")
        XCTAssertEqual(page.title, "Top 50")
        XCTAssertEqual(page.subtitle, "SoundCloud")
        XCTAssertEqual(page.thumbnailURL?.absoluteString, "https://i1.sndcdn.com/artworks-sys-t500x500.jpg")
        XCTAssertEqual(page.tracks.map(\.title), ["Hydrated"])
        XCTAssertEqual(log.snapshot().first?.absoluteString.contains("soundcloud%3Asystem-playlists%3Atop-50"), true)

        // An already-qualified system id is accepted too and hits the same path.
        let prefixed = try await provider.playlist(id: "sc:system:soundcloud:system-playlists:top-50")
        XCTAssertEqual(prefixed.id, "sc:system:top-50")
        XCTAssertEqual(prefixed.tracks.map(\.title), ["Hydrated"])
        XCTAssertEqual(log.snapshot().count, 4)
    }

    func testProviderArtistDegradesWhenSecondaryCallsFail() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        StubURLProtocol.handler = { request in
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            switch url.path {
            case "/users/7":
                return self.stub(body: Fixture.user)
            case "/users/7/tracks":
                return self.stub(
                    body: #"{"collection":[{"id": 1, "kind": "track", "title": "Top", "user": {"id": 7, "username": "Neon Artist"}}]}"#
                )
            case "/users/7/albums":
                return self.stub(status: 500, body: "{}")
            case "/users/7/playlists_without_albums":
                return self.stub(
                    body: #"{"collection":[{"id": 55, "kind": "playlist", "title": "Mix", "user": {"id": 7, "username": "Neon Artist"}, "track_count": 2}]}"#
                )
            default:
                return self.stub(status: 404, body: "{}")
            }
        }
        let provider = SoundCloudProvider(settings: settings, session: makeStubbedSession())
        let artist = try await provider.artist(id: "sc:user:7")

        XCTAssertEqual(artist.id, "sc:user:7")
        XCTAssertEqual(artist.name, "Neon Artist")
        XCTAssertEqual(artist.thumbnailURL?.absoluteString, "https://i1.sndcdn.com/avatars-def-t500x500.jpg")
        XCTAssertEqual(artist.topTracks.map(\.title), ["Top"])
        XCTAssertTrue(artist.albums.isEmpty)
        XCTAssertEqual(artist.playlists.map(\.id), ["sc:playlist:55"])
    }

    func testProviderTrackRelatedLibraryRateAndMalformedIDs() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        StubURLProtocol.handler = { request in
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            switch url.path {
            case "/tracks/123":
                return self.stub(body: Fixture.track)
            case "/tracks/123/related":
                return self.stub(
                    body: #"{"collection":[{"id": 124, "kind": "track", "title": "Next", "user": {"id": 7, "username": "Neon Artist"}}]}"#
                )
            default:
                return self.stub(status: 404, body: "{}")
            }
        }
        let provider = SoundCloudProvider(settings: settings, session: makeStubbedSession())

        let track = try await provider.track(id: "sc:track:123")
        XCTAssertEqual(track.id, "sc:track:123")
        XCTAssertEqual(track.title, "Midnight Drive")
        XCTAssertEqual(track.artists, ["Neon Artist"])

        let related = try await provider.related(trackID: "sc:track:123")
        XCTAssertEqual(related.map(\.id), ["sc:track:124"])

        // Guests have no library and cannot rate.
        await expectProviderError(.signInRequired) {
            _ = try await provider.library()
        }

        await expectProviderError(.signInRequired) {
            try await provider.rate(trackID: "sc:track:123", rating: .liked)
        }

        for badID in ["123", "sc:track:", "sc:track:abc", "sc:track:0", "sc:playlist:55", "sc:user:7"] {
            await expectProviderError(.notFound) {
                _ = try await provider.track(id: badID)
            }
        }
        await expectProviderError(.notFound) {
            _ = try await provider.playlist(id: "sc:playlist:abc")
        }
        await expectProviderError(.notFound) {
            _ = try await provider.playlist(id: "sc:system:")
        }
        await expectProviderError(.notFound) {
            _ = try await provider.artist(id: "sc:track:123")
        }
        await expectProviderError(.notFound) {
            _ = try await provider.related(trackID: "sc:user:7")
        }
    }

    // MARK: - Pass 3: SoundCloud auth

    func testAuthFromOAuthTokenDecodesJWTClaims() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let exp = Int(now.timeIntervalSince1970) + 3600
        let token = try makeJWT(payload: [
            "exp": exp,
            "client_id": "abcdef0123456789abcdef0123456789",
            "sub": "42"
        ])

        let auth = try XCTUnwrap(SoundCloudAuthController.auth(fromOAuthToken: token, clientID: "fallback", now: now))
        XCTAssertEqual(auth.accessToken, token)
        XCTAssertEqual(auth.clientID, "abcdef0123456789abcdef0123456789")
        XCTAssertEqual(auth.expiresAt, Date(timeIntervalSince1970: TimeInterval(exp)))
        XCTAssertEqual(auth.subject, "42")
        XCTAssertEqual(auth.userID, "42")
        XCTAssertEqual(auth.username, "")

        // Padded base64url payloads decode too.
        let paddedToken = try makeJWT(payload: ["exp": exp, "sub": "42"], padding: true)
        XCTAssertEqual(
            SoundCloudAuthController.auth(fromOAuthToken: paddedToken, clientID: "fallback", now: now)?.subject,
            "42"
        )

        // `azp` is used when `client_id` is missing or empty.
        let azpToken = try makeJWT(payload: ["exp": exp, "client_id": "", "azp": "azp-client", "sub": "42"])
        let azpAuth = try XCTUnwrap(SoundCloudAuthController.auth(fromOAuthToken: azpToken, clientID: "fallback", now: now))
        XCTAssertEqual(azpAuth.clientID, "azp-client")

        // Falls back to the supplied client id when the token carries none.
        let bareToken = try makeJWT(payload: ["exp": exp])
        let bare = try XCTUnwrap(SoundCloudAuthController.auth(fromOAuthToken: bareToken, clientID: "fallback", now: now))
        XCTAssertEqual(bare.clientID, "fallback")
        XCTAssertNil(bare.subject)
        XCTAssertEqual(bare.userID, "")

        // Expired tokens (exp <= now) are rejected.
        XCTAssertNil(SoundCloudAuthController.auth(
            fromOAuthToken: token,
            clientID: "fallback",
            now: Date(timeIntervalSince1970: TimeInterval(exp))
        ))
        XCTAssertNil(SoundCloudAuthController.auth(
            fromOAuthToken: token,
            clientID: "fallback",
            now: Date(timeIntervalSince1970: TimeInterval(exp) + 1)
        ))

        // Tokens inside the 30 s expiry margin are rejected too, so a
        // nearly-expired cookie is ignored and polling keeps waiting for a
        // fresh token.
        let margin = SoundCloudAuthDefaults.expiryMargin
        XCTAssertEqual(margin, 30)
        XCTAssertNil(SoundCloudAuthController.auth(
            fromOAuthToken: token,
            clientID: "fallback",
            now: Date(timeIntervalSince1970: TimeInterval(exp) - margin)
        ))
        XCTAssertNil(SoundCloudAuthController.auth(
            fromOAuthToken: token,
            clientID: "fallback",
            now: Date(timeIntervalSince1970: TimeInterval(exp) - margin + 1)
        ))
        XCTAssertNotNil(SoundCloudAuthController.auth(
            fromOAuthToken: token,
            clientID: "fallback",
            now: Date(timeIntervalSince1970: TimeInterval(exp) - margin - 1)
        ))

        // Malformed tokens / payloads decode to nil.
        XCTAssertNil(SoundCloudAuthController.auth(fromOAuthToken: "not-a-jwt", clientID: "fallback", now: now))
        XCTAssertNil(SoundCloudAuthController.auth(fromOAuthToken: "header.!!!notbase64!!!.sig", clientID: "fallback", now: now))
        XCTAssertNil(SoundCloudAuthController.auth(fromOAuthToken: "header..sig", clientID: "fallback", now: now))
        let notJSON = "header." + Data("hello".utf8).base64EncodedString() + ".sig"
        XCTAssertNil(SoundCloudAuthController.auth(fromOAuthToken: notJSON, clientID: "fallback", now: now))
        let noExp = try makeJWT(payload: ["sub": "42"])
        XCTAssertNil(SoundCloudAuthController.auth(fromOAuthToken: noExp, clientID: "fallback", now: now))
    }

    func testOAuthTokenCookieSelectionUsesLatestExpiry() throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func makeCookie(
            name: String = "oauth_token",
            value: String,
            domain: String,
            expires: Date?
        ) throws -> HTTPCookie {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .domain: domain,
                .path: "/"
            ]
            if let expires { properties[.expires] = expires }
            return try XCTUnwrap(HTTPCookie(properties: properties))
        }

        let stale = try makeCookie(value: "stale", domain: ".soundcloud.com", expires: base.addingTimeInterval(-3600))
        let mid = try makeCookie(value: "mid", domain: ".soundcloud.com", expires: base.addingTimeInterval(600))
        let fresh = try makeCookie(value: "fresh", domain: "soundcloud.com", expires: base.addingTimeInterval(3600))
        let other = try makeCookie(value: "other", domain: "example.com", expires: base.addingTimeInterval(7200))
        let blank = try makeCookie(value: "   ", domain: ".soundcloud.com", expires: base.addingTimeInterval(9000))
        let wrongName = try makeCookie(name: "session_id", value: "x", domain: ".soundcloud.com", expires: base.addingTimeInterval(9999))

        // getAllCookies order is unspecified: the latest expiresDate wins.
        XCTAssertEqual(
            SoundCloudAuthController.oauthToken(from: [stale, fresh, mid, other, blank, wrongName]),
            "fresh"
        )
        XCTAssertEqual(SoundCloudAuthController.oauthToken(from: [mid, fresh]), "fresh")
        XCTAssertEqual(SoundCloudAuthController.oauthToken(from: [fresh, mid]), "fresh")

        // A session cookie (no expiresDate) never shadows a dated fresh cookie,
        // but is still adopted when it is the only candidate.
        let session = try makeCookie(value: "session", domain: ".soundcloud.com", expires: nil)
        XCTAssertEqual(SoundCloudAuthController.oauthToken(from: [session, fresh]), "fresh")
        XCTAssertEqual(SoundCloudAuthController.oauthToken(from: [session]), "session")

        // Non-SoundCloud domains, other cookie names and blanks are ignored.
        XCTAssertNil(SoundCloudAuthController.oauthToken(from: [other, blank, wrongName]))
        XCTAssertNil(SoundCloudAuthController.oauthToken(from: []))
        XCTAssertTrue(SoundCloudAuthController.isSoundCloudCookieDomain(".soundcloud.com"))
        XCTAssertTrue(SoundCloudAuthController.isSoundCloudCookieDomain("api-v2.soundcloud.com"))
        XCTAssertFalse(SoundCloudAuthController.isSoundCloudCookieDomain("soundcloud.example"))
    }

    func testAuthControllerAdoptValidAuthSignOutAndHandleRejected() async throws {
        let settings = try makeSettings()
        let valid = makeAuth(token: "tok-valid", expiresIn: 3600)
        let nearExpiry = makeAuth(token: "tok-near", expiresIn: 10)
        let comfortable = makeAuth(token: "tok-far", expiresIn: 120)

        await MainActor.run {
            let controller = SoundCloudAuthController(settings: settings)
            XCTAssertNil(controller.auth)
            XCTAssertFalse(controller.isSignedIn)
            XCTAssertNil(controller.username)
            XCTAssertNil(controller.validAuth())

            controller.adopt(valid)
            XCTAssertEqual(controller.auth, valid)
            XCTAssertTrue(controller.isSignedIn)
            XCTAssertEqual(controller.username, "Neon Artist")
            XCTAssertEqual(controller.validAuth(), valid)
            XCTAssertNotNil(settings.string("soundcloud_auth"))

            // A fresh controller restores the persisted auth (default JSON).
            let restored = SoundCloudAuthController(settings: settings)
            XCTAssertEqual(restored.auth, valid)
            XCTAssertEqual(restored.validAuth(), valid)
            XCTAssertEqual(restored.username, "Neon Artist")

            // 30 s expiry margin: within the margin the auth is stored but no
            // longer valid; comfortably before expiry it is valid again.
            restored.adopt(nearExpiry)
            XCTAssertNotNil(restored.auth)
            XCTAssertNil(restored.validAuth())
            restored.adopt(comfortable)
            XCTAssertEqual(restored.validAuth(), comfortable)

            // A rejected token clears state and the settings row.
            restored.handleRejected()
            XCTAssertNil(restored.auth)
            XCTAssertFalse(restored.isSignedIn)
            XCTAssertNil(restored.username)
            XCTAssertNil(settings.string("soundcloud_auth"))
            XCTAssertNil(SoundCloudAuthController(settings: settings).auth)

            // Sign out also clears state and the settings row.
            restored.adopt(valid)
            restored.signOut()
            XCTAssertNil(restored.auth)
            XCTAssertFalse(restored.isSignedIn)
            XCTAssertNil(settings.string("soundcloud_auth"))
            XCTAssertNil(SoundCloudAuthController(settings: settings).auth)
        }
    }

    func testClientPersonalRequestSendsAuthorizationAndPublicAttachesOnlyValidAuth() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: #"{"id": 7, "username": "Neon Artist"}"#)
        }
        let session = makeStubbedSession()
        let clientID = SoundCloudClientID(settings: settings, session: session)
        let valid = makeAuth(token: "valid-token")
        let expired = makeAuth(token: "expired-token", expiresIn: -60)

        let authed = SoundCloudClient(
            clientID: clientID,
            session: session,
            retryDelays: [],
            auth: { valid }
        )
        let me: SCUser = try await authed.get("/me", personal: true)
        XCTAssertEqual(me.id, 7)
        XCTAssertEqual(log.requestSnapshot().last?.value(forHTTPHeaderField: "Authorization"), "OAuth valid-token")

        // Public request with a valid auth also carries the token.
        let _: SCUser = try await authed.get("/users/7")
        XCTAssertEqual(log.requestSnapshot().last?.value(forHTTPHeaderField: "Authorization"), "OAuth valid-token")

        // Expired auth is omitted from public requests...
        let stale = SoundCloudClient(
            clientID: clientID,
            session: session,
            retryDelays: [],
            auth: { expired }
        )
        let _: SCUser = try await stale.get("/users/7")
        XCTAssertNil(log.requestSnapshot().last?.value(forHTTPHeaderField: "Authorization"))

        // ...and personal requests throw .signInRequired without hitting the network.
        let before = log.requestSnapshot().count
        await expectProviderError(.signInRequired) {
            let _: SCUser = try await stale.get("/me", personal: true)
        }
        XCTAssertEqual(log.requestSnapshot().count, before)

        // No auth closure at all: personal requests require sign-in.
        let guest = SoundCloudClient(clientID: clientID, session: session, retryDelays: [])
        await expectProviderError(.signInRequired) {
            let _: SCUser = try await guest.get("/me", personal: true)
        }
        XCTAssertEqual(log.requestSnapshot().count, before)
    }

    func testClientPersonal401CallsOnAuthRejectedAndThrowsSignInRequired() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 401, body: #"{"error":"unauthorized"}"#)
        }
        let session = makeStubbedSession()
        let rejected = Counter()
        let valid = makeAuth(token: "rejected-token")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { valid },
            onAuthRejected: { _ = rejected.next() }
        )

        await expectProviderError(.signInRequired) {
            let _: SCUser = try await client.get("/me", personal: true)
        }
        XCTAssertEqual(rejected.count(), 1)
        // No client_id rediscovery/retry for a refused personal token.
        let requests = log.requestSnapshot()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.url?.host, "api-v2.soundcloud.com")
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Authorization"), "OAuth rejected-token")

        // A public request that attached the valid token is NOT treated as a
        // rejected session (Go only expires auth on personal requests): it
        // retries once with a rediscovered client id and then throws .http(401)
        // without calling onAuthRejected.
        let publicBefore = log.requestSnapshot().count
        await expectProviderError(.http(401)) {
            let _: SCUser = try await client.get("/users/7")
        }
        XCTAssertEqual(rejected.count(), 1)
        let publicRequests = log.requestSnapshot().dropFirst(publicBefore)
        let apiRequests = publicRequests.filter { $0.url?.host == "api-v2.soundcloud.com" }
        XCTAssertEqual(apiRequests.count, 2)
        XCTAssertEqual(apiRequests.first?.value(forHTTPHeaderField: "Authorization"), "OAuth rejected-token")
    }

    func testClientPublic403DoesNotClearAuth() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.host == "soundcloud.com" {
                return self.stub(
                    body: #"<script src="https://a-v2.sndcdn.com/assets/app.js"></script>"#,
                    contentType: "text/html"
                )
            }
            if url.host == "a-v2.sndcdn.com" {
                return self.stub(
                    body: #"var x={client_id:"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"};"#,
                    contentType: "application/javascript"
                )
            }
            if self.queryItems(of: url)["client_id"] == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" {
                return self.stub(status: 403, body: "{}")
            }
            return self.stub(body: #"{"id": 7, "username": "Neon Artist"}"#)
        }
        let session = makeStubbedSession()
        let rejected = Counter()
        let valid = makeAuth(token: "valid-token")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { valid },
            onAuthRejected: { _ = rejected.next() }
        )
        // First attempt 403 → rediscover client id → retry succeeds; the stored
        // session stays untouched.
        let user: SCUser = try await client.get("/users/7")
        XCTAssertEqual(user.id, 7)
        XCTAssertEqual(rejected.count(), 0)
        let apiRequests = log.requestSnapshot().filter { $0.url?.host == "api-v2.soundcloud.com" }
        XCTAssertEqual(apiRequests.count, 2)
        XCTAssertEqual(apiRequests[0].value(forHTTPHeaderField: "Authorization"), "OAuth valid-token")
        XCTAssertEqual(apiRequests[1].value(forHTTPHeaderField: "Authorization"), "OAuth valid-token")
        XCTAssertEqual(queryItems(of: apiRequests[0].url)["client_id"], "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        XCTAssertEqual(queryItems(of: apiRequests[1].url)["client_id"], "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    }

    func testClientWrite403KeepsSessionWhenMeStillAcceptsToken() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            if request.httpMethod == "PUT" {
                return self.stub(status: 403, body: #"{"error":"forbidden"}"#)
            }
            if request.url?.path.hasSuffix("/me") == true {
                return self.stub(body: #"{"id": 7, "username": "Neon Artist"}"#)
            }
            return self.stub(status: 404, body: "{}")
        }
        let session = makeStubbedSession()
        let rejected = Counter()
        let valid = makeAuth(token: "valid-token")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { valid },
            onAuthRejected: { _ = rejected.next() }
        )

        // A refused like (PUT 403) is confirmed against /me (200): the session
        // stays and the call fails with .http(403).
        await expectProviderError(.http(403)) {
            try await client.rate(trackID: "123", rating: .liked)
        }
        XCTAssertEqual(rejected.count(), 0)
        let requests = log.requestSnapshot()
        XCTAssertTrue(requests.contains { $0.httpMethod == "PUT" })
        XCTAssertTrue(requests.contains { $0.url?.path.hasSuffix("/me") == true })
    }

    func testClientWrite403ClearsSessionWhenMeRefusesToken() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 401, body: #"{"error":"unauthorized"}"#)
        }
        let session = makeStubbedSession()
        let rejected = Counter()
        let valid = makeAuth(token: "dead-token")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { valid },
            onAuthRejected: { _ = rejected.next() }
        )

        // /me refuses the token too, so the session is cleared.
        await expectProviderError(.signInRequired) {
            try await client.rate(trackID: "123", rating: .liked)
        }
        XCTAssertEqual(rejected.count(), 1)
        XCTAssertTrue(log.requestSnapshot().contains { $0.url?.path.hasSuffix("/me") == true })
    }

    func testClientRateWebActionSuccessSkipsURLSession() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 500, body: "should not be called")
        }
        let session = makeStubbedSession()
        let recorder = WebActionRecorder()
        let auth = makeAuth(token: "web-token", userID: "7")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { auth },
            webAction: { method, url, token in
                recorder.record(method: method, url: url, token: token)
                return 204
            }
        )

        try await client.rate(trackID: "123", rating: .liked)
        try await client.rate(trackID: "123", rating: .none)

        XCTAssertTrue(log.snapshot().isEmpty)
        let calls = recorder.snapshot()
        XCTAssertEqual(calls.map(\.method), ["PUT", "DELETE"])
        XCTAssertEqual(calls.map(\.token), ["web-token", "web-token"])
        for call in calls {
            XCTAssertEqual(call.url.host, "api-v2.soundcloud.com")
            XCTAssertEqual(call.url.path, "/users/7/track_likes/123")
            XCTAssertEqual(queryItems(of: call.url)["client_id"], "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        }
    }

    func testClientRateWebAction403KeepsSessionWhenMeStillAcceptsToken() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.path.hasSuffix("/me") == true {
                return self.stub(body: #"{"id": 7, "username": "Neon Artist"}"#)
            }
            return self.stub(status: 404, body: "{}")
        }
        let session = makeStubbedSession()
        let rejected = Counter()
        let auth = makeAuth(token: "web-token", userID: "7")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { auth },
            onAuthRejected: { _ = rejected.next() },
            webAction: { _, _, _ in 403 }
        )

        // The web action's 403 is confirmed against /me (200): the session
        // stays and the call fails with .http(403), never touching URLSession
        // with a PUT.
        await expectProviderError(.http(403)) {
            try await client.rate(trackID: "123", rating: .liked)
        }
        XCTAssertEqual(rejected.count(), 0)
        let requests = log.requestSnapshot()
        XCTAssertTrue(requests.contains { $0.url?.path.hasSuffix("/me") == true })
        XCTAssertFalse(requests.contains { $0.httpMethod == "PUT" })
    }

    func testClientRateWebAction403ClearsSessionWhenMeRefusesToken() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 401, body: #"{"error":"unauthorized"}"#)
        }
        let session = makeStubbedSession()
        let rejected = Counter()
        let auth = makeAuth(token: "dead-token", userID: "7")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { auth },
            onAuthRejected: { _ = rejected.next() },
            webAction: { _, _, _ in 403 }
        )

        // /me refuses the token too, so the session is cleared.
        await expectProviderError(.signInRequired) {
            try await client.rate(trackID: "123", rating: .liked)
        }
        XCTAssertEqual(rejected.count(), 1)
        XCTAssertTrue(log.requestSnapshot().contains { $0.url?.path.hasSuffix("/me") == true })
        XCTAssertFalse(log.requestSnapshot().contains { $0.httpMethod == "PUT" })
    }

    func testClientRateWebActionNilFallsBackToURLSessionWrite() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        let session = makeStubbedSession()
        let webCalls = Counter()
        let auth = makeAuth(token: "web-token", userID: "7")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { auth },
            webAction: { _, _, _ in
                _ = webCalls.next()
                return nil
            }
        )

        try await client.rate(trackID: "123", rating: .liked)
        try await client.rate(trackID: "123", rating: .none)

        XCTAssertEqual(webCalls.count(), 2)
        let requests = log.requestSnapshot()
        XCTAssertEqual(requests.map { $0.httpMethod ?? "" }, ["PUT", "DELETE"])
        for request in requests {
            XCTAssertEqual(request.url?.path, "/users/7/track_likes/123")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "OAuth web-token")
        }
    }

    func testClientRateWebActionMaps404AndOtherStatuses() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        let session = makeStubbedSession()
        let auth = makeAuth(token: "web-token", userID: "7")
        let clientID = SoundCloudClientID(settings: settings, session: session)

        let missing = SoundCloudClient(
            clientID: clientID,
            session: session,
            retryDelays: [],
            auth: { auth },
            webAction: { _, _, _ in 404 }
        )
        await expectProviderError(.notFound) {
            try await missing.rate(trackID: "123", rating: .liked)
        }

        let failing = SoundCloudClient(
            clientID: clientID,
            session: session,
            retryDelays: [],
            auth: { auth },
            webAction: { _, _, _ in 503 }
        )
        await expectProviderError(.http(503)) {
            try await failing.rate(trackID: "123", rating: .liked)
        }
        XCTAssertTrue(log.snapshot().isEmpty)
    }

    func testClientPublic401WithExpiredAuthStillRediscoversClientID() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let searchBody = """
        {"collection":[{"id": 1, "kind": "track", "title": "Recovered", "user": {"id": 7, "username": "Neon Artist"}}],"next_href":null}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.host == "soundcloud.com" {
                return self.stub(
                    body: #"<script src="https://a-v2.sndcdn.com/assets/app.js"></script>"#,
                    contentType: "text/html"
                )
            }
            if url.host == "a-v2.sndcdn.com" {
                return self.stub(
                    body: #"var x={client_id:"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"};"#,
                    contentType: "application/javascript"
                )
            }
            if self.queryItems(of: url)["client_id"] == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" {
                return self.stub(status: 401, body: "{}")
            }
            return self.stub(body: searchBody)
        }
        let session = makeStubbedSession()
        let rejected = Counter()
        let expired = makeAuth(token: "expired-token", expiresIn: -120)
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { expired },
            onAuthRejected: { _ = rejected.next() }
        )
        let page: SCCollection<SCTrack> = try await client.get("/search/tracks", query: ["q": "neon"])
        XCTAssertEqual(page.collection.map(\.title), ["Recovered"])
        XCTAssertEqual(rejected.count(), 0)

        let apiRequests = log.requestSnapshot().filter { $0.url?.host == "api-v2.soundcloud.com" }
        XCTAssertEqual(apiRequests.count, 2)
        XCTAssertNil(apiRequests[0].value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(apiRequests[1].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(queryItems(of: apiRequests[0].url)["client_id"], "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        XCTAssertEqual(queryItems(of: apiRequests[1].url)["client_id"], "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    }

    func testClientResolveStreamSendsAuthorizationWhenSignedIn() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let trackBody = """
        {"id": 42, "kind": "track", "title": "Playable", "user": {"id": 7, "username": "Neon Artist"},
         "track_authorization": "auth-token-123",
         "media": {"transcodings": [
            {"url": "https://cf-media.sndcdn.com/42-hq-mp4.playlist", "quality": "hq", "format": {"protocol": "hls", "mime_type": "audio/mp4"}}
         ]}}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.host == "api-v2.soundcloud.com", url.path == "/tracks/42" {
                return self.stub(body: trackBody)
            }
            if url.host == "cf-media.sndcdn.com" {
                return self.stub(body: #"{"url":"https://cf-hls-media.sndcdn.com/playlist/abc.m3u8"}"#)
            }
            return self.stub(status: 404, body: "{}")
        }
        let session = makeStubbedSession()
        let auth = makeAuth(token: "stream-token")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { auth }
        )
        let stream = try await client.resolveStream(trackID: 42)
        XCTAssertEqual(stream.url.absoluteString, "https://cf-hls-media.sndcdn.com/playlist/abc.m3u8")
        XCTAssertEqual(stream.codec, "aac")
        let requests = log.requestSnapshot()
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "OAuth stream-token")
        }
    }

    func testClientRateLikedPutsNoneDeletesAndDislikedUnsupported() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        let session = makeStubbedSession()
        let auth = makeAuth(token: "rate-token", userID: "7")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { auth }
        )

        try await client.rate(trackID: "123", rating: .liked)
        try await client.rate(trackID: "123", rating: .none)

        let requests = log.requestSnapshot()
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].httpMethod, "PUT")
        XCTAssertEqual(requests[0].url?.path, "/users/7/track_likes/123")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "OAuth rate-token")
        XCTAssertEqual(queryItems(of: requests[0].url)["client_id"], "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        XCTAssertEqual(requests[1].httpMethod, "DELETE")
        XCTAssertEqual(requests[1].url?.path, "/users/7/track_likes/123")
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Authorization"), "OAuth rate-token")

        // Disliked is unsupported and never hits the network.
        await expectProviderError(.unsupported) {
            try await client.rate(trackID: "123", rating: .disliked)
        }
        XCTAssertEqual(log.requestSnapshot().count, 2)

        // Signed-out clients cannot rate.
        let guest = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: []
        )
        await expectProviderError(.signInRequired) {
            try await guest.rate(trackID: "123", rating: .liked)
        }
        XCTAssertEqual(log.requestSnapshot().count, 2)
    }

    func testClientLibraryMapsLikesPlaylistsAndPagination() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let likesPage1 = """
        {"collection":[
          {"track": {"id": 1, "kind": "track", "title": "Wrapped", "duration": 1000, "user": {"id": 7, "username": "Neon Artist"}}},
          {"id": 2, "kind": "track", "title": "Bare", "duration": 2000, "user": {"id": 7, "username": "Neon Artist"}}
        ],"next_href":"https://api-v2.soundcloud.com/users/7/likes?cursor=page2&limit=50"}
        """
        let likesPage2 = """
        {"collection":[{"track": {"id": 3, "kind": "track", "title": "Third", "duration": 3000, "user": {"id": 7, "username": "Neon Artist"}}}],"next_href":null}
        """
        let playlistsBody = """
        {"collection":[
          {"id": 55, "kind": "playlist", "title": "Late Night Mix", "user": {"id": 7, "username": "Neon Artist"}, "is_album": false, "track_count": 2},
          {"id": 56, "kind": "playlist", "title": "Neon Nights", "user": {"id": 7, "username": "Neon Artist"}, "is_album": true, "release_date": "2019-05-01T00:00:00Z", "track_count": 1}
        ],"next_href":null}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.path == "/users/7/likes" {
                if self.queryItems(of: url)["cursor"] == "page2" {
                    return self.stub(body: likesPage2)
                }
                return self.stub(body: likesPage1)
            }
            if url.path == "/users/7/playlists" {
                return self.stub(body: playlistsBody)
            }
            return self.stub(status: 404, body: "{}")
        }
        let session = makeStubbedSession()
        let auth = makeAuth(token: "lib-token", userID: "7")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { auth }
        )

        let snapshot = try await client.library()
        XCTAssertEqual(snapshot.likedTracks.map(\.id), ["sc:track:1", "sc:track:2", "sc:track:3"])
        XCTAssertEqual(snapshot.likedTracks.map(\.title), ["Wrapped", "Bare", "Third"])
        XCTAssertEqual(snapshot.playlists.map(\.id), ["sc:playlist:55"])
        XCTAssertEqual(snapshot.playlists.first?.kind, BrowseItemKind.playlist)
        XCTAssertEqual(snapshot.albums.map(\.id), ["sc:playlist:56"])
        XCTAssertEqual(snapshot.albums.first?.kind, BrowseItemKind.album)
        XCTAssertEqual(snapshot.albums.first?.subtitle, "Album · 2019")
        XCTAssertTrue(snapshot.artists.isEmpty)

        let requests = log.requestSnapshot()
        XCTAssertEqual(requests.count, 3)
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "OAuth lib-token" })
        let likesRequests = requests.filter { $0.url?.path == "/users/7/likes" }
        XCTAssertEqual(likesRequests.count, 2)
        XCTAssertEqual(queryItems(of: likesRequests[0].url)["limit"], "50")
        XCTAssertEqual(queryItems(of: likesRequests[1].url)["cursor"], "page2")
        XCTAssertEqual(queryItems(of: likesRequests[1].url)["client_id"], "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let playlistsRequest = try XCTUnwrap(requests.first { $0.url?.path == "/users/7/playlists" })
        XCTAssertEqual(queryItems(of: playlistsRequest.url)["limit"], "50")
    }

    func testClientLibraryPrivatePlaylistCarriesSecretInBrowseID() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let playlistsBody = """
        {"collection":[
          {"id": 55, "kind": "playlist", "title": "Secret Mix", "user": {"id": 7, "username": "Neon Artist"}, "is_album": false, "secret_token": "s-abc", "track_count": 2},
          {"id": 56, "kind": "playlist", "title": "Public Mix", "user": {"id": 7, "username": "Neon Artist"}, "is_album": false, "track_count": 1}
        ],"next_href":null}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            switch url.path {
            case "/users/7/likes":
                return self.stub(body: #"{"collection":[],"next_href":null}"#)
            case "/users/7/playlists":
                return self.stub(body: playlistsBody)
            default:
                return self.stub(status: 404, body: "{}")
            }
        }
        let session = makeStubbedSession()
        let auth = makeAuth(token: "lib-token", userID: "7")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { auth }
        )

        let snapshot = try await client.library()
        XCTAssertEqual(snapshot.playlists.map(\.id), ["sc:playlist:55~s-abc", "sc:playlist:56"])
    }

    func testClientLikesPaginationStopsAtCap() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let counter = Counter()
        StubURLProtocol.handler = { _ in
            let page = counter.next()
            let body = """
            {"collection":[{"track": {"id": \(page), "kind": "track", "title": "T\(page)", "user": {"id": 7, "username": "Neon Artist"}}}],"next_href":"https://api-v2.soundcloud.com/users/7/likes?offset=\(page)"}
            """
            return self.stub(body: body)
        }
        let session = makeStubbedSession()
        let auth = makeAuth(token: "lib-token", userID: "7")
        let client = SoundCloudClient(
            clientID: SoundCloudClientID(settings: settings, session: session),
            session: session,
            retryDelays: [],
            auth: { auth }
        )

        let tracks = try await client.likes(limit: 50)
        XCTAssertEqual(tracks.count, 10)
        XCTAssertEqual(counter.count(), 10)
        XCTAssertEqual(tracks.map(\.title), (1...10).map { "T\($0)" })
    }

    func testProviderLibraryAndRateWithSignedInAuth() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        let likesBody = """
        {"collection":[{"track": {"id": 1, "kind": "track", "title": "Liked", "user": {"id": 7, "username": "Neon Artist"}}}],"next_href":null}
        """
        let playlistsBody = """
        {"collection":[
          {"id": 55, "kind": "playlist", "title": "Mix", "user": {"id": 7, "username": "Neon Artist"}, "track_count": 2},
          {"id": 56, "kind": "playlist", "title": "Album", "user": {"id": 7, "username": "Neon Artist"}, "is_album": true, "track_count": 1}
        ],"next_href":null}
        """
        StubURLProtocol.handler = { request in
            log.record(request)
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            switch url.path {
            case "/users/7/likes":
                return self.stub(body: likesBody)
            case "/users/7/playlists":
                return self.stub(body: playlistsBody)
            case "/users/7/track_likes/123":
                return self.stub(body: "{}")
            default:
                return self.stub(status: 404, body: "{}")
            }
        }
        let session = makeStubbedSession()
        let auth = makeAuth(token: "provider-token", userID: "7")
        let provider = SoundCloudProvider(settings: settings, session: session, auth: { auth })

        let snapshot = try await provider.library()
        XCTAssertEqual(snapshot.likedTracks.map(\.id), ["sc:track:1"])
        XCTAssertEqual(snapshot.playlists.map(\.id), ["sc:playlist:55"])
        XCTAssertEqual(snapshot.albums.map(\.id), ["sc:playlist:56"])
        XCTAssertTrue(snapshot.artists.isEmpty)

        try await provider.rate(trackID: "sc:track:123", rating: .liked)
        try await provider.rate(trackID: "sc:track:123", rating: .none)
        let rateRequests = log.requestSnapshot().filter { $0.url?.path == "/users/7/track_likes/123" }
        XCTAssertEqual(rateRequests.map { $0.httpMethod ?? "" }, ["PUT", "DELETE"])
        XCTAssertEqual(rateRequests.first?.value(forHTTPHeaderField: "Authorization"), "OAuth provider-token")

        await expectProviderError(.unsupported) {
            try await provider.rate(trackID: "sc:track:123", rating: .disliked)
        }
        await expectProviderError(.notFound) {
            try await provider.rate(trackID: "not-an-id", rating: .liked)
        }
    }

    func testProviderLibraryRequiresSignInWhenAuthExpiredOrMissing() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        let log = RequestLog()
        StubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(status: 500, body: "should not be called")
        }
        let session = makeStubbedSession()
        let expired = makeAuth(expiresIn: -10)

        let expiredProvider = SoundCloudProvider(settings: settings, session: session, auth: { expired })
        await expectProviderError(.signInRequired) {
            _ = try await expiredProvider.library()
        }
        await expectProviderError(.signInRequired) {
            try await expiredProvider.rate(trackID: "sc:track:123", rating: .liked)
        }

        let signedOut = SoundCloudProvider(settings: settings, session: session, auth: { nil as SoundCloudAuth? })
        await expectProviderError(.signInRequired) {
            _ = try await signedOut.library()
        }
        XCTAssertTrue(log.requestSnapshot().isEmpty)
    }

    // MARK: - Registry and errors

    func testProviderRegistryRoutesAndOrdersProviders() async throws {
        let settings = try makeSettings()
        try seedClientID(settings)
        StubURLProtocol.handler = { request in
            guard let url = request.url else { return self.stub(status: 400, body: "{}") }
            if url.path == "/tracks/123" {
                return self.stub(body: Fixture.track)
            }
            if url.path.hasPrefix("/media/") {
                return self.stub(body: #"{"url":"https://cf-hls-media.sndcdn.com/playlist/abc.m3u8"}"#)
            }
            return self.stub(status: 404, body: "{}")
        }
        let soundcloud = SoundCloudProvider(settings: settings, session: makeStubbedSession())
        let youtube = DummyProvider(id: .youtube)
        let tidal = DummyProvider(id: .tidal)
        let registry = ProviderRegistry(providers: [tidal, soundcloud, youtube])

        XCTAssertEqual(registry.available.map { $0.id }, [.soundcloud, .youtube, .tidal])
        XCTAssertNotNil(registry.provider(for: .soundcloud))
        XCTAssertNil(registry.provider(for: .spotify))

        let remote = Track(id: "sc:track:123", title: "Midnight Drive", source: .soundcloud)
        let local = Track(id: "LOCAL:a.mp3", title: "Local", source: .local)
        XCTAssertEqual(registry.provider(forTrack: remote)?.id, ProviderID.soundcloud)
        XCTAssertNil(registry.provider(forTrack: local))

        let stream = try await registry.resolveStream(for: remote)
        XCTAssertEqual(stream.codec, "aac")
        XCTAssertEqual(stream.url.absoluteString, "https://cf-hls-media.sndcdn.com/playlist/abc.m3u8")

        await expectProviderError(.unsupported) {
            _ = try await registry.resolveStream(for: local)
        }
    }

    func testProviderErrorUserMessagesAndSearchKindTitles() {
        let cases: [ProviderError] = [
            .signInRequired,
            .unavailable,
            .notFound,
            .unsupported,
            .offline,
            .http(500),
            .decoding("bad json")
        ]
        for error in cases {
            XCTAssertFalse(error.userMessage.isEmpty)
        }
        XCTAssertNotEqual(ProviderError.offline, ProviderError.http(503))
        XCTAssertEqual(ProviderError.http(401), ProviderError.http(401))

        XCTAssertEqual(SearchKind.allCases.map(\.title), ["Tracks", "Albums", "Playlists", "Artists"])
        XCTAssertEqual(SearchKind.tracks.id, "tracks")
        XCTAssertEqual(SearchKind.artists.id, "artists")
    }
}
