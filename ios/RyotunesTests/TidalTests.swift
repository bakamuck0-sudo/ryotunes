import Foundation
import XCTest
@testable import Ryotunes

// MARK: - Stub URLProtocol (TIDAL-local copy)

/// URLProtocol stub used to exercise `TidalClient` / `TidalAuthController` /
/// `TidalProvider` without touching the network. Named differently from
/// `SoundCloudTests.StubURLProtocol` and `YouTubeTests.YTStubURLProtocol` so
/// all files can coexist in the module.
final class TidalStubURLProtocol: URLProtocol {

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
        guard let handler = TidalStubURLProtocol.handler else {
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

private final class TidalRequestLog: @unchecked Sendable {
    struct Entry {
        let request: URLRequest
        let body: Data
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    /// Records the request and snapshots its POST body immediately:
    /// URLSession hands URLProtocol a one-shot `httpBodyStream`, so the body
    /// must be read once, here, and reused by handlers and assertions.
    func record(_ request: URLRequest) {
        let data = TidalRequestLog.readBody(of: request)
        lock.lock()
        defer { lock.unlock() }
        entries.append(Entry(request: request, body: data))
    }

    func snapshot() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func count() -> Int {
        snapshot().count
    }

    func last() -> Entry? {
        snapshot().last
    }

    func urls() -> [URL] {
        snapshot().compactMap { $0.request.url }
    }

    /// Decodes an `application/x-www-form-urlencoded` body into a dictionary.
    static func formBody(_ entry: Entry) -> [String: String] {
        guard let raw = String(data: entry.body, encoding: .utf8), !raw.isEmpty else { return [:] }
        var out: [String: String] = [:]
        for pair in raw.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let keyRaw = parts.first.map { String($0) } ?? ""
            let valueRaw = parts.count > 1 ? String(parts[1]) : ""
            let key = keyRaw.removingPercentEncoding ?? keyRaw
            let value = valueRaw.removingPercentEncoding ?? valueRaw
            out[key] = value
        }
        return out
    }

    private static func readBody(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while true {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

private final class TidalBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}

private final class TidalCounter: @unchecked Sendable {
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

private final class TidalEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    func append(_ event: String) {
        lock.lock()
        defer { lock.unlock() }
        events.append(event)
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

@MainActor
private func makeTidalAuthController(
    settings: SettingsStore,
    session: URLSession,
    sleep: (@Sendable (TimeInterval) async throws -> Void)? = { _ in }
) -> TidalAuthController {
    TidalAuthController(settings: settings, session: session, sleep: sleep)
}

// MARK: - Tests

final class TidalTests: XCTestCase {

    override func tearDown() {
        TidalStubURLProtocol.handler = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeSettings() throws -> SettingsStore {
        let db = try AppDatabase.inMemory()
        return SettingsStore(db: db)
    }

    private func makeStubbedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TidalStubURLProtocol.self]
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }

    private func stub(
        status: Int = 200,
        body: String,
        headers: [String: String] = [:],
        contentType: String = "application/json"
    ) -> TidalStubURLProtocol.Stub {
        var merged = headers
        if merged["Content-Type"] == nil {
            merged["Content-Type"] = contentType
        }
        return TidalStubURLProtocol.Stub(status: status, headers: merged, body: Data(body.utf8))
    }

    private func jsonString(_ object: Any) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [])
        return String(data: data, encoding: .utf8)!
    }

    private func base64(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
    }

    private func trackDict(
        id: Int,
        title: String? = nil,
        artistID: Int = 7,
        artistName: String = "Neon Artist",
        albumID: Int = 99,
        albumTitle: String = "Neon Nights",
        cover: String? = "abc-def",
        duration: Int = 185
    ) -> [String: Any] {
        var album: [String: Any] = ["id": albumID, "title": albumTitle]
        if let cover {
            album["cover"] = cover
        }
        return [
            "id": id,
            "title": title ?? "Track \(id)",
            "duration": duration,
            "trackNumber": 1,
            "artists": [["id": artistID, "name": artistName]],
            "album": album,
            "audioQuality": "LOSSLESS",
            "streamReady": true,
            "explicit": false
        ]
    }

    private func albumDict(
        id: Int,
        title: String = "Neon Nights",
        cover: String? = "cov-er",
        releaseDate: String? = "2019-05-01T00:00:00.000+0000",
        numberOfTracks: Int? = 1,
        artists: [[String: Any]]? = [["id": 7, "name": "Neon Artist"]]
    ) -> [String: Any] {
        var album: [String: Any] = ["id": id, "title": title]
        if let cover {
            album["cover"] = cover
        }
        if let releaseDate {
            album["releaseDate"] = releaseDate
        }
        if let numberOfTracks {
            album["numberOfTracks"] = numberOfTracks
        }
        if let artists {
            album["artists"] = artists
        }
        return album
    }

    private func pageDict(items: [Any], total: Int? = nil) -> [String: Any] {
        var page: [String: Any] = ["items": items]
        if let total {
            page["totalNumberOfItems"] = total
        }
        return page
    }

    private func favoriteEnvelope(
        _ item: [String: Any],
        created: String = "2024-01-01T00:00:00.000+0000"
    ) -> [String: Any] {
        ["created": created, "item": item]
    }

    private func path(of request: URLRequest?) -> String {
        request?.url?.path ?? ""
    }

    private func queryItems(of request: URLRequest?) -> [String: String] {
        guard let url = request?.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return [:]
        }
        var result: [String: String] = [:]
        for item in components.queryItems ?? [] {
            result[item.name] = item.value ?? ""
        }
        return result
    }

    private func makeAuth(
        accessToken: String = "access-old",
        refreshToken: String? = "refresh-old",
        expiresIn: Int64 = 3600,
        userID: UInt64 = 42,
        countryCode: String = "US",
        entitlement: String = "standard",
        username: String? = "tidal-user",
        profileName: String? = "Tidal Listener"
    ) -> TidalAuth {
        TidalAuth(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: Int64(Date().timeIntervalSince1970) + expiresIn,
            userID: userID,
            countryCode: countryCode,
            entitlement: entitlement,
            username: username,
            profileName: profileName
        )
    }

    private func makeProvider(auth: TidalAuth?) -> TidalProvider {
        let client = TidalClient(
            auth: { auth },
            session: makeStubbedSession(),
            retryDelays: []
        )
        return TidalProvider(client: client, auth: { auth })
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

    private func expectCancellation(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected CancellationError but succeeded", file: file, line: line)
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("expected CancellationError but got \(error)", file: file, line: line)
        }
    }

    // MARK: - Auth model

    func testTidalAuthJSONRoundTripSnakeCase() throws {
        let json = """
        {
          "access_token": "access-old",
          "refresh_token": "refresh-old",
          "expires_at": 4102444800,
          "user_id": 42,
          "country_code": "GB",
          "entitlement": "standard",
          "username": "tidal-user",
          "profile_name": "Tidal Listener"
        }
        """
        let decoded = try JSONDecoder().decode(TidalAuth.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.accessToken, "access-old")
        XCTAssertEqual(decoded.refreshToken, "refresh-old")
        XCTAssertEqual(decoded.expiresAt, 4_102_444_800)
        XCTAssertEqual(decoded.userID, 42)
        XCTAssertEqual(decoded.countryCode, "GB")
        XCTAssertEqual(decoded.entitlement, "standard")
        XCTAssertEqual(decoded.username, "tidal-user")
        XCTAssertEqual(decoded.profileName, "Tidal Listener")
        XCTAssertTrue(decoded.isReusable)
        XCTAssertFalse(decoded.isExpired)

        let encoded = try JSONEncoder().encode(decoded)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(object.keys), [
            "access_token", "refresh_token", "expires_at", "user_id",
            "country_code", "entitlement", "username", "profile_name"
        ])
        XCTAssertEqual(object["access_token"] as? String, "access-old")
        XCTAssertEqual(object["refresh_token"] as? String, "refresh-old")
        XCTAssertEqual((object["expires_at"] as? NSNumber)?.int64Value, 4_102_444_800)
        XCTAssertEqual((object["user_id"] as? NSNumber)?.uint64Value, 42)
        XCTAssertEqual(object["country_code"] as? String, "GB")
        XCTAssertEqual(object["entitlement"] as? String, "standard")
        XCTAssertEqual(object["username"] as? String, "tidal-user")
        XCTAssertEqual(object["profile_name"] as? String, "Tidal Listener")

        let roundTripped = try JSONDecoder().decode(TidalAuth.self, from: encoded)
        XCTAssertEqual(roundTripped, decoded)

        // Optional fields omitted on encode still decode back to nil.
        let minimal = TidalAuth(
            accessToken: "a",
            refreshToken: "r",
            expiresAt: 1,
            userID: 2,
            countryCode: "US",
            entitlement: "standard",
            username: nil,
            profileName: nil
        )
        let minimalData = try JSONEncoder().encode(minimal)
        let minimalObject = try XCTUnwrap(JSONSerialization.jsonObject(with: minimalData) as? [String: Any])
        XCTAssertNil(minimalObject["username"])
        XCTAssertNil(minimalObject["profile_name"])
        XCTAssertEqual(try JSONDecoder().decode(TidalAuth.self, from: minimalData), minimal)
    }

    func testLoadAuthDropsBlobWithoutRefreshToken() throws {
        let settings = try makeSettings()
        let accessOnly = jsonString([
            "access_token": "access",
            "expires_at": Int(Date().timeIntervalSince1970) + 3600,
            "user_id": 42,
            "country_code": "US",
            "entitlement": "standard"
        ])
        try settings.set(accessOnly, for: "tidal_auth")
        XCTAssertNil(TidalAuthController.loadAuth(from: settings))
        XCTAssertNil(settings.string("tidal_auth"))

        // A blank refresh token is not reusable either.
        let blankRefresh = jsonString([
            "access_token": "access",
            "refresh_token": "  ",
            "expires_at": 1,
            "user_id": 42,
            "country_code": "US",
            "entitlement": "standard"
        ])
        try settings.set(blankRefresh, for: "tidal_auth")
        XCTAssertNil(TidalAuthController.loadAuth(from: settings))
        XCTAssertNil(settings.string("tidal_auth"))

        // A refresh token is enough even with an empty/expired access token.
        let reusable = jsonString([
            "access_token": "",
            "refresh_token": "refresh",
            "expires_at": 0,
            "user_id": 42,
            "country_code": "US",
            "entitlement": "standard"
        ])
        try settings.set(reusable, for: "tidal_auth")
        let loaded = TidalAuthController.loadAuth(from: settings)
        XCTAssertEqual(loaded?.refreshToken, "refresh")
        XCTAssertNotNil(settings.string("tidal_auth"))
    }

    func testTidalAuthExpiryMargin() {
        XCTAssertFalse(TidalAuth.expired(expiresAt: 1061, now: 1000))
        XCTAssertTrue(TidalAuth.expired(expiresAt: 1060, now: 1000))
        XCTAssertTrue(TidalAuth.expired(expiresAt: 999, now: 1000))

        let fresh = makeAuth(expiresIn: 3600)
        let nearExpiry = makeAuth(expiresIn: 30)
        let expired = makeAuth(expiresIn: -10)
        XCTAssertFalse(fresh.isExpired)
        XCTAssertTrue(nearExpiry.isExpired)
        XCTAssertTrue(expired.isExpired)
        XCTAssertTrue(fresh.isReusable)
        XCTAssertFalse(makeAuth(refreshToken: nil).isReusable)
        XCTAssertFalse(makeAuth(refreshToken: " ").isReusable)
    }

    // MARK: - Device code and token helpers

    func testDeviceAuthorizationDecodeDefaultsAndLinkPrefix() throws {
        let complete = try TidalAuthController.decodeDeviceAuthorization(Data("""
        {"deviceCode":"device","userCode":"RYO-KU","verificationUri":"link.tidal.com","verificationUriComplete":"https://link.tidal.com/RYO-KU","expiresIn":300,"interval":60}
        """.utf8))
        XCTAssertEqual(complete.deviceCode, "device")
        XCTAssertEqual(complete.userCode, "RYO-KU")
        XCTAssertEqual(complete.verificationURI, "https://link.tidal.com")
        XCTAssertEqual(complete.verificationURIComplete, "https://link.tidal.com/RYO-KU")
        XCTAssertEqual(complete.verificationLink, "https://link.tidal.com/RYO-KU")
        XCTAssertEqual(complete.expiresIn, 300)
        XCTAssertEqual(complete.interval, 60)

        let bare = try TidalAuthController.decodeDeviceAuthorization(Data("""
        {"deviceCode":"device","userCode":"RYO-KU","verificationUri":"link.tidal.com"}
        """.utf8))
        XCTAssertEqual(bare.verificationURI, "https://link.tidal.com")
        XCTAssertNil(bare.verificationURIComplete)
        XCTAssertEqual(bare.verificationLink, "https://link.tidal.com")
        XCTAssertEqual(bare.expiresIn, 300)
        XCTAssertEqual(bare.interval, 2)

        let clamped = try TidalAuthController.decodeDeviceAuthorization(Data("""
        {"deviceCode":"device","userCode":"RYO-KU","verificationUri":"https://link.tidal.com","verificationUriComplete":"link.tidal.com/abc","interval":0}
        """.utf8))
        XCTAssertEqual(clamped.verificationURIComplete, "https://link.tidal.com/abc")
        XCTAssertEqual(clamped.interval, 1)

        XCTAssertThrowsError(try TidalAuthController.decodeDeviceAuthorization(Data("not json".utf8))) { error in
            guard let providerError = error as? ProviderError, case .decoding = providerError else {
                return XCTFail("expected decoding error, got \(error)")
            }
        }
        XCTAssertThrowsError(try TidalAuthController.decodeDeviceAuthorization(Data(#"{"deviceCode":"d","userCode":"","verificationUri":"x"}"#.utf8))) { error in
            guard let providerError = error as? ProviderError, case .decoding = providerError else {
                return XCTFail("expected decoding error, got \(error)")
            }
        }
    }

    func testDecodeTokenPollOutcomes() {
        let pending = TidalAuthController.decodeTokenPoll(status: 400, body: Data(#"{"error":"authorization_pending"}"#.utf8))
        XCTAssertEqual(pending, .pending(slowDown: false))
        let slow = TidalAuthController.decodeTokenPoll(status: 400, body: Data(#"{"error":"slow_down"}"#.utf8))
        XCTAssertEqual(slow, .pending(slowDown: true))
        let expired = TidalAuthController.decodeTokenPoll(status: 400, body: Data(#"{"error":"expired_token"}"#.utf8))
        XCTAssertEqual(expired, .expired)
        let denied = TidalAuthController.decodeTokenPoll(
            status: 400,
            body: Data(#"{"error":"access_denied","error_description":"User denied"}"#.utf8)
        )
        XCTAssertEqual(denied, .failure(status: 400, code: "access_denied", description: "User denied"))
        let text = TidalAuthController.decodeTokenPoll(status: 503, body: Data("temporarily unavailable".utf8))
        XCTAssertEqual(text, .failure(status: 503, code: "", description: "temporarily unavailable"))
        let ok = TidalAuthController.decodeTokenPoll(
            status: 200,
            body: Data(#"{"access_token":"a","refresh_token":"r","expires_in":60}"#.utf8)
        )
        XCTAssertEqual(ok, .success(TidalTokenResponse(accessToken: "a", refreshToken: "r", expiresIn: 60, user: nil)))
        let unreadable = TidalAuthController.decodeTokenPoll(status: 200, body: Data("not json".utf8))
        guard case .failure(let status, _, _) = unreadable else {
            return XCTFail("expected failure, got \(unreadable)")
        }
        XCTAssertEqual(status, 200)
    }

    func testAdoptTokenDefaultsAndPriorCarryOver() throws {
        let token = try JSONDecoder().decode(TidalTokenResponse.self, from: Data("""
        {"access_token":"access-new","refresh_token":"refresh-new","expires_in":3600,"user":{"userId":77,"countryCode":"GB","username":"new-user"}}
        """.utf8))
        let adopted = TidalAuthController.adoptToken(token, entitlement: "standard", now: 1000)
        XCTAssertEqual(adopted.accessToken, "access-new")
        XCTAssertEqual(adopted.refreshToken, "refresh-new")
        XCTAssertEqual(adopted.expiresAt, 4600)
        XCTAssertEqual(adopted.userID, 77)
        XCTAssertEqual(adopted.countryCode, "GB")
        XCTAssertEqual(adopted.entitlement, "standard")
        XCTAssertEqual(adopted.username, "new-user")
        XCTAssertNil(adopted.profileName)

        // Missing expires_in defaults to 3600 s; missing country defaults to US.
        let minimal = try JSONDecoder().decode(TidalTokenResponse.self, from: Data("""
        {"access_token":"access-min","refresh_token":"refresh-min","user":{"userId":5}}
        """.utf8))
        let minimalAuth = TidalAuthController.adoptToken(minimal, entitlement: "standard", now: 2000)
        XCTAssertEqual(minimalAuth.expiresAt, 5600)
        XCTAssertEqual(minimalAuth.countryCode, "US")
        XCTAssertEqual(minimalAuth.userID, 5)
        XCTAssertEqual(minimalAuth.entitlement, "standard")

        // No user block at all: userID 0, country "US".
        let anonymous = try JSONDecoder().decode(TidalTokenResponse.self, from: Data("""
        {"access_token":"access-anon","refresh_token":"refresh-anon"}
        """.utf8))
        let anonymousAuth = TidalAuthController.adoptToken(anonymous, entitlement: "standard", now: 0)
        XCTAssertEqual(anonymousAuth.userID, 0)
        XCTAssertEqual(anonymousAuth.countryCode, "US")
        XCTAssertEqual(anonymousAuth.expiresAt, 3600)

        // Refresh: prior fields carry over; a blank/missing refresh_token keeps
        // the prior one.
        let prior = makeAuth(
            accessToken: "old",
            refreshToken: "refresh-old",
            userID: 42,
            countryCode: "GB",
            entitlement: "standard",
            username: "tidal-user",
            profileName: "Tidal Listener"
        )
        let refresh = try JSONDecoder().decode(TidalTokenResponse.self, from: Data("""
        {"access_token":"access-refreshed","refresh_token":" ","expires_in":1800}
        """.utf8))
        let rotated = TidalAuthController.adoptToken(refresh, entitlement: prior.entitlement, prior: prior, now: 5000)
        XCTAssertEqual(rotated.accessToken, "access-refreshed")
        XCTAssertEqual(rotated.refreshToken, "refresh-old")
        XCTAssertEqual(rotated.expiresAt, 6800)
        XCTAssertEqual(rotated.userID, 42)
        XCTAssertEqual(rotated.countryCode, "GB")
        XCTAssertEqual(rotated.entitlement, "standard")
        XCTAssertEqual(rotated.username, "tidal-user")
        XCTAssertEqual(rotated.profileName, "Tidal Listener")
    }

    // MARK: - Device sign-in flow

    func testDeviceSignInFlowPendingSlowDownSuccess() async throws {
        let settings = try makeSettings()
        let log = TidalRequestLog()
        let sleeps = TidalBox<[TimeInterval]>([])
        let tokenCounter = TidalCounter()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            let path = request.url?.path ?? ""
            if path == "/v1/oauth2/device_authorization" {
                return self.stub(body: """
                {"deviceCode":"device-1","userCode":"RYO-KU","verificationUri":"link.tidal.com","verificationUriComplete":"https://link.tidal.com/RYO-KU","expiresIn":300,"interval":1}
                """)
            }
            if path == "/v1/oauth2/token" {
                switch tokenCounter.next() {
                case 1:
                    return self.stub(status: 400, body: #"{"error":"authorization_pending"}"#)
                case 2:
                    return self.stub(status: 400, body: #"{"error":"slow_down"}"#)
                default:
                    return self.stub(body: #"{"access_token":"access-1","refresh_token":"refresh-1","expires_in":3600,"user":{"userId":42,"countryCode":"GB","username":"tidal-user"}}"#)
                }
            }
            if path == "/v1/users/42" {
                return self.stub(body: #"{"profileName":"Tidal Listener"}"#)
            }
            return self.stub(status: 404, body: "{}")
        }
        let controller = await makeTidalAuthController(
            settings: settings,
            session: makeStubbedSession(),
            sleep: { seconds in
                var current = sleeps.get()
                current.append(seconds)
                sleeps.set(current)
            }
        )

        let initialAuth = await controller.auth
        XCTAssertNil(initialAuth)
        try await controller.startSignIn()

        let pending = await controller.pendingCode
        let signingIn = await controller.isSigningIn
        XCTAssertEqual(pending?.deviceCode, "device-1")
        XCTAssertEqual(pending?.userCode, "RYO-KU")
        XCTAssertEqual(pending?.verificationURI, "https://link.tidal.com")
        XCTAssertEqual(pending?.verificationURIComplete, "https://link.tidal.com/RYO-KU")
        XCTAssertEqual(pending?.interval, 1)
        XCTAssertEqual(pending?.expiresIn, 300)
        XCTAssertTrue(signingIn)

        try await controller.pollForToken()

        let auth = await controller.auth
        XCTAssertEqual(auth?.accessToken, "access-1")
        XCTAssertEqual(auth?.refreshToken, "refresh-1")
        XCTAssertEqual(auth?.userID, 42)
        XCTAssertEqual(auth?.countryCode, "GB")
        XCTAssertEqual(auth?.entitlement, "standard")
        XCTAssertEqual(auth?.username, "tidal-user")
        XCTAssertEqual(auth?.profileName, "Tidal Listener")
        let expiresAt = auth?.expiresAt ?? 0
        XCTAssertGreaterThan(expiresAt, Int64(Date().timeIntervalSince1970) + 3500)

        let displayName = await controller.displayName
        let signedIn = await controller.isSignedIn
        let stillSigningIn = await controller.isSigningIn
        let pendingAfter = await controller.pendingCode
        XCTAssertEqual(displayName, "Tidal Listener")
        XCTAssertTrue(signedIn)
        XCTAssertFalse(stillSigningIn)
        XCTAssertNil(pendingAfter)

        // Each poll waits the current interval: 1 s for the pending poll,
        // still 1 s for the poll that answers slow_down, then 1 + 5 = 6 s.
        XCTAssertEqual(sleeps.get(), [1, 1, 6])

        let entries = log.snapshot()
        XCTAssertEqual(entries.map { $0.request.url?.path }, [
            "/v1/oauth2/device_authorization",
            "/v1/oauth2/token",
            "/v1/oauth2/token",
            "/v1/oauth2/token",
            "/v1/users/42"
        ])

        let deviceEntry = entries[0]
        XCTAssertEqual(deviceEntry.request.httpMethod, "POST")
        XCTAssertEqual(deviceEntry.request.url?.host, "auth.tidal.com")
        XCTAssertEqual(deviceEntry.request.value(forHTTPHeaderField: "User-Agent"), "Ryotunes/1.0.0 (iOS)")
        XCTAssertEqual(deviceEntry.request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertEqual(TidalRequestLog.formBody(deviceEntry), [
            "client_id": "fX2JxdmntZWK0ixT",
            "scope": "r_usr w_usr"
        ])

        let tokenForm = TidalRequestLog.formBody(entries[1])
        XCTAssertEqual(tokenForm["client_id"], "fX2JxdmntZWK0ixT")
        XCTAssertEqual(tokenForm["client_secret"], "1Nn9AfDAjxrgJFJbKNWLeAyKGVGmINuXPPLHVXAvxAg=")
        XCTAssertEqual(tokenForm["device_code"], "device-1")
        XCTAssertEqual(tokenForm["grant_type"], "urn:ietf:params:oauth:grant-type:device_code")
        XCTAssertEqual(tokenForm["scope"], "r_usr w_usr")
        XCTAssertEqual(entries[1].request.url?.path, "/v1/oauth2/token")

        let profileEntry = entries[4]
        XCTAssertEqual(profileEntry.request.httpMethod, "GET")
        XCTAssertEqual(profileEntry.request.value(forHTTPHeaderField: "Authorization"), "Bearer access-1")
        XCTAssertEqual(profileEntry.request.value(forHTTPHeaderField: "User-Agent"), "Ryotunes/1.0.0 (iOS)")
        XCTAssertEqual(queryItems(of: profileEntry.request)["countryCode"], "GB")

        // Persisted blob restores in a fresh controller.
        let restored = await MainActor.run { TidalAuthController(settings: settings).auth }
        XCTAssertEqual(restored, auth)
        let stored = try XCTUnwrap(settings.string("tidal_auth"))
        XCTAssertTrue(stored.contains("\"access_token\":\"access-1\""))
        XCTAssertTrue(stored.contains("\"refresh_token\":\"refresh-1\""))
        XCTAssertTrue(stored.contains("\"profile_name\":\"Tidal Listener\""))
    }

    func testDeviceSignInCancelStopsPolling() async throws {
        let settings = try makeSettings()
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.path == "/v1/oauth2/device_authorization" {
                return self.stub(body: #"{"deviceCode":"device-1","userCode":"RYO-KU","verificationUri":"link.tidal.com","interval":1}"#)
            }
            return self.stub(status: 400, body: #"{"error":"authorization_pending"}"#)
        }
        let controller = await makeTidalAuthController(settings: settings, session: makeStubbedSession())

        try await controller.startSignIn()
        await controller.cancelSignIn()
        let pendingAfterCancel = await controller.pendingCode
        let signingInAfterCancel = await controller.isSigningIn
        let authAfterCancel = await controller.auth
        XCTAssertNil(pendingAfterCancel)
        XCTAssertFalse(signingInAfterCancel)
        XCTAssertNil(authAfterCancel)

        let countBefore = log.count()
        await expectCancellation { try await controller.pollForToken() }
        XCTAssertEqual(log.count(), countBefore)

        // signOut clears a pending code and the stored auth.
        try await controller.startSignIn()
        await controller.signOut()
        let pendingAfterSignOut = await controller.pendingCode
        let signingInAfterSignOut = await controller.isSigningIn
        XCTAssertNil(pendingAfterSignOut)
        XCTAssertFalse(signingInAfterSignOut)
        XCTAssertNil(settings.string("tidal_auth"))
    }

    func testCancelSignInStopsInFlightPoll() async throws {
        let settings = try makeSettings()
        let tokenCalls = TidalCounter()
        TidalStubURLProtocol.handler = { request in
            if request.url?.path == "/v1/oauth2/device_authorization" {
                return self.stub(body: #"{"deviceCode":"device-1","userCode":"RYO-KU","verificationUri":"link.tidal.com","expiresIn":300,"interval":5}"#)
            }
            tokenCalls.next()
            return self.stub(status: 400, body: #"{"error":"authorization_pending"}"#)
        }
        let controller = await makeTidalAuthController(
            settings: settings,
            session: makeStubbedSession(),
            sleep: nil
        )
        try await controller.startSignIn()
        let pollTask = Task { try await controller.pollForToken() }
        try await Task.sleep(nanoseconds: 150_000_000)
        await controller.cancelSignIn()

        let pending = await controller.pendingCode
        let signingIn = await controller.isSigningIn
        XCTAssertNil(pending)
        XCTAssertFalse(signingIn)
        do {
            try await pollTask.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }
        let callsAtCancel = tokenCalls.count()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(tokenCalls.count(), callsAtCancel)
        let auth = await controller.auth
        XCTAssertNil(auth)
    }

    func testDeviceSignInExpiredToken() async throws {
        let settings = try makeSettings()
        TidalStubURLProtocol.handler = { request in
            if request.url?.path == "/v1/oauth2/device_authorization" {
                return self.stub(body: #"{"deviceCode":"device-1","userCode":"RYO-KU","verificationUri":"link.tidal.com","interval":1}"#)
            }
            return self.stub(status: 400, body: #"{"error":"expired_token"}"#)
        }
        let controller = await makeTidalAuthController(settings: settings, session: makeStubbedSession())
        try await controller.startSignIn()
        do {
            try await controller.pollForToken()
            XCTFail("expected TidalAuthError.codeExpired")
        } catch let error as TidalAuthError {
            XCTAssertEqual(error, .codeExpired)
        } catch {
            XCTFail("expected TidalAuthError.codeExpired, got \(error)")
        }
        let pending = await controller.pendingCode
        let signingIn = await controller.isSigningIn
        let auth = await controller.auth
        XCTAssertNil(pending)
        XCTAssertFalse(signingIn)
        XCTAssertNil(auth)
        XCTAssertNil(settings.string("tidal_auth"))
    }

    func testStartSignInMapsDeviceAuthorizationFailure() async throws {
        let settings = try makeSettings()
        TidalStubURLProtocol.handler = { _ in self.stub(status: 503, body: "down") }
        let controller = await makeTidalAuthController(settings: settings, session: makeStubbedSession())
        await expectProviderError(.offline) { try await controller.startSignIn() }
        let pending = await controller.pendingCode
        let signingIn = await controller.isSigningIn
        XCTAssertNil(pending)
        XCTAssertFalse(signingIn)

        TidalStubURLProtocol.handler = { _ in self.stub(status: 400, body: #"{"error":"invalid_client"}"#) }
        await expectProviderError(.http(400)) { try await controller.startSignIn() }
    }

    // MARK: - Token refresh

    func testRefreshNearExpiryPersistsRotatedTokenBeforeUse() async throws {
        let events = TidalEventLog()
        let log = TidalRequestLog()
        let currentAuth = TidalBox<TidalAuth?>(makeAuth(
            accessToken: "access-old",
            refreshToken: "refresh-old",
            expiresIn: 30,
            userID: 42,
            countryCode: "GB",
            entitlement: "standard",
            username: "tidal-user",
            profileName: "Tidal Listener"
        ))
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            let path = request.url?.path ?? ""
            if path == "/v1/oauth2/token" {
                events.append("token")
                return self.stub(body: #"{"access_token":"access-new","refresh_token":"refresh-new","expires_in":3600}"#)
            }
            if path == "/v1/tracks/123" {
                let header = log.last()?.request.value(forHTTPHeaderField: "Authorization") ?? ""
                events.append("api:" + header)
                return self.stub(body: self.jsonString(self.trackDict(id: 123)))
            }
            return self.stub(status: 404, body: "{}")
        }
        let client = TidalClient(
            auth: { currentAuth.get() },
            onPersist: { rotated in
                events.append("persist:" + rotated.accessToken + ":" + (rotated.refreshToken ?? ""))
                currentAuth.set(rotated)
            },
            session: makeStubbedSession(),
            retryDelays: []
        )

        let raw: TidalTrack = try await client.get("/tracks/123")
        XCTAssertEqual(raw.id, 123)
        XCTAssertEqual(events.snapshot(), [
            "token",
            "persist:access-new:refresh-new",
            "api:Bearer access-new"
        ])

        let entries = log.snapshot()
        XCTAssertEqual(entries.map { $0.request.url?.path }, ["/v1/oauth2/token", "/v1/tracks/123"])
        let tokenForm = TidalRequestLog.formBody(entries[0])
        XCTAssertEqual(tokenForm["grant_type"], "refresh_token")
        XCTAssertEqual(tokenForm["refresh_token"], "refresh-old")
        XCTAssertEqual(tokenForm["scope"], "r_usr w_usr")
        XCTAssertEqual(tokenForm["client_id"], "fX2JxdmntZWK0ixT")
        XCTAssertEqual(tokenForm["client_secret"], "1Nn9AfDAjxrgJFJbKNWLeAyKGVGmINuXPPLHVXAvxAg=")
        let apiEntry = entries[1]
        XCTAssertEqual(apiEntry.request.value(forHTTPHeaderField: "Authorization"), "Bearer access-new")
        XCTAssertEqual(apiEntry.request.value(forHTTPHeaderField: "User-Agent"), "Ryotunes/1.0.0 (iOS)")
        XCTAssertEqual(queryItems(of: apiEntry.request)["countryCode"], "GB")

        let persisted = try XCTUnwrap(currentAuth.get())
        XCTAssertEqual(persisted.accessToken, "access-new")
        XCTAssertEqual(persisted.refreshToken, "refresh-new")
        XCTAssertEqual(persisted.userID, 42)
        XCTAssertEqual(persisted.countryCode, "GB")
        XCTAssertEqual(persisted.entitlement, "standard")
        XCTAssertEqual(persisted.username, "tidal-user")
        XCTAssertEqual(persisted.profileName, "Tidal Listener")
        XCTAssertGreaterThan(persisted.expiresAt, Int64(Date().timeIntervalSince1970) + 3500)
    }

    func testRefreshMissingRefreshTokenKeepsPrior() async throws {
        let currentAuth = TidalBox<TidalAuth?>(makeAuth(
            accessToken: "access-old",
            refreshToken: "refresh-old",
            expiresIn: -60,
            userID: 42,
            countryCode: "US"
        ))
        let persisted = TidalBox<TidalAuth?>(nil)
        TidalStubURLProtocol.handler = { request in
            if request.url?.path == "/v1/oauth2/token" {
                return self.stub(body: #"{"access_token":"access-new","refresh_token":" ","expires_in":3600}"#)
            }
            return self.stub(body: #"{"id": 42, "profileName": "Tidal Listener"}"#)
        }
        let client = TidalClient(
            auth: { currentAuth.get() },
            onPersist: { rotated in
                persisted.set(rotated)
                currentAuth.set(rotated)
            },
            session: makeStubbedSession(),
            retryDelays: []
        )
        let value: TidalJSONValue = try await client.get("/users/42")
        guard case .object = value else { return XCTFail("expected object") }
        let rotated = try XCTUnwrap(persisted.get())
        XCTAssertEqual(rotated.accessToken, "access-new")
        XCTAssertEqual(rotated.refreshToken, "refresh-old")
        XCTAssertEqual(rotated.userID, 42)
        XCTAssertEqual(rotated.entitlement, "standard")
    }

    func testRefreshSingleFlightAcrossConcurrentCalls() async throws {
        let currentAuth = TidalBox<TidalAuth?>(makeAuth(
            accessToken: "access-old",
            refreshToken: "refresh-old",
            expiresIn: -60
        ))
        let tokenCalls = TidalCounter()
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.path == "/v1/oauth2/token" {
                tokenCalls.next()
                Thread.sleep(forTimeInterval: 0.05)
                return self.stub(body: #"{"access_token":"access-new","refresh_token":"refresh-new","expires_in":3600}"#)
            }
            return self.stub(body: self.jsonString(self.pageDict(items: [], total: 0)))
        }
        let client = TidalClient(
            auth: { currentAuth.get() },
            onPersist: { rotated in currentAuth.set(rotated) },
            session: makeStubbedSession(),
            retryDelays: []
        )
        let counts = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    let page: TidalPage<TidalTrack> = try await client.get(
                        "/search",
                        query: ["query": "x", "limit": "20", "offset": "0"]
                    )
                    return page.items.count
                }
            }
            var results: [Int] = []
            for try await count in group {
                results.append(count)
            }
            return results
        }
        XCTAssertEqual(counts.count, 8)
        XCTAssertEqual(tokenCalls.count(), 1)
        let apiRequests = log.snapshot().filter { $0.request.url?.path == "/v1/search" }
        XCTAssertEqual(apiRequests.count, 8)
        for entry in apiRequests {
            XCTAssertEqual(entry.request.value(forHTTPHeaderField: "Authorization"), "Bearer access-new")
        }
    }

    func testRefreshInvalidGrantAndAccessDeniedSignOut() async throws {
        let cases: [(Int, String)] = [
            (400, #"{"error":"invalid_grant","error_description":"refresh token expired"}"#),
            (401, #"{"error":"access_denied"}"#),
            (403, #"{"error":"invalid_grant"}"#)
        ]
        for (status, body) in cases {
            let currentAuth = TidalBox<TidalAuth?>(makeAuth(
                accessToken: "access-old",
                refreshToken: "refresh-old",
                expiresIn: -60
            ))
            let rejected = TidalCounter()
            let persisted = TidalCounter()
            TidalStubURLProtocol.handler = { request in
                if request.url?.path == "/v1/oauth2/token" {
                    return self.stub(status: status, body: body)
                }
                return self.stub(body: "{}")
            }
            let client = TidalClient(
                auth: { currentAuth.get() },
                onAuthRejected: {
                    rejected.next()
                    currentAuth.set(nil)
                },
                onPersist: { _ in persisted.next() },
                session: makeStubbedSession(),
                retryDelays: []
            )
            await expectProviderError(.signInRequired) {
                let _: TidalJSONValue = try await client.get("/tracks/1")
            }
            XCTAssertEqual(rejected.count(), 1, "status \(status)")
            XCTAssertEqual(persisted.count(), 0, "status \(status)")
            XCTAssertNil(currentAuth.get(), "status \(status)")
        }
    }

    func testRefreshInvalidClientKeepsSession() async throws {
        let cases: [(Int, String)] = [
            (401, #"{"error":"invalid_client","error_description":"Client not found"}"#),
            (400, #"{"error":"unauthorized_client"}"#),
            (400, "bad request")
        ]
        for (status, body) in cases {
            let currentAuth = TidalBox<TidalAuth?>(makeAuth(
                accessToken: "access-old",
                refreshToken: "refresh-old",
                expiresIn: -60
            ))
            let rejected = TidalCounter()
            let persisted = TidalCounter()
            TidalStubURLProtocol.handler = { request in
                if request.url?.path == "/v1/oauth2/token" {
                    return self.stub(status: status, body: body)
                }
                return self.stub(body: "{}")
            }
            let client = TidalClient(
                auth: { currentAuth.get() },
                onAuthRejected: { rejected.next() },
                onPersist: { _ in persisted.next() },
                session: makeStubbedSession(),
                retryDelays: []
            )
            await expectProviderError(.http(status)) {
                let _: TidalJSONValue = try await client.get("/tracks/1")
            }
            XCTAssertEqual(rejected.count(), 0, "status \(status)")
            XCTAssertEqual(persisted.count(), 0, "status \(status)")
            XCTAssertEqual(currentAuth.get()?.refreshToken, "refresh-old", "status \(status)")
        }
    }

    func testRefreshTransientFailuresMapOfflineAndKeepSession() async throws {
        enum Mode {
            case status(Int)
            case transport(URLError.Code)
        }
        let modes: [(String, Mode)] = [
            ("503", .status(503)),
            ("network", .transport(.notConnectedToInternet)),
            ("timeout", .transport(.timedOut))
        ]
        for (name, mode) in modes {
            let currentAuth = TidalBox<TidalAuth?>(makeAuth(
                accessToken: "access-old",
                refreshToken: "refresh-old",
                expiresIn: -60
            ))
            let rejected = TidalCounter()
            let persisted = TidalCounter()
            TidalStubURLProtocol.handler = { request in
                if request.url?.path == "/v1/oauth2/token" {
                    switch mode {
                    case .status(let code):
                        return self.stub(status: code, body: "temporarily unavailable")
                    case .transport(let code):
                        throw URLError(code)
                    }
                }
                return self.stub(body: "{}")
            }
            let client = TidalClient(
                auth: { currentAuth.get() },
                onAuthRejected: { rejected.next() },
                onPersist: { _ in persisted.next() },
                session: makeStubbedSession(),
                retryDelays: []
            )
            await expectProviderError(.offline) {
                let _: TidalJSONValue = try await client.get("/tracks/1")
            }
            XCTAssertEqual(rejected.count(), 0, name)
            XCTAssertEqual(persisted.count(), 0, name)
            XCTAssertEqual(currentAuth.get()?.refreshToken, "refresh-old", name)
        }
    }

    // MARK: - 401 subStatus table

    func testAPI401TokenSubStatusRefreshesAndRetries() async throws {
        let cases: [(String, String)] = [
            ("11001", #"{"status":401,"subStatus":11001}"#),
            ("11002", #"{"status":401,"subStatus":11002}"#),
            ("11003", #"{"status":401,"subStatus":11003,"userMessage":"The token has expired."}"#),
            ("11101", #"{"status":401,"subStatus":11101}"#),
            ("6001", #"{"status":401,"subStatus":6001}"#),
            ("missing", ""),
            ("string", #"{"status":401,"subStatus":"11003"}"#)
        ]
        for (name, body) in cases {
            let currentAuth = TidalBox<TidalAuth?>(makeAuth(
                accessToken: "access-old",
                refreshToken: "refresh-old",
                expiresIn: 3600
            ))
            let tokenCalls = TidalCounter()
            let log = TidalRequestLog()
            TidalStubURLProtocol.handler = { request in
                log.record(request)
                let path = request.url?.path ?? ""
                if path == "/v1/oauth2/token" {
                    tokenCalls.next()
                    return self.stub(body: #"{"access_token":"access-new","refresh_token":"refresh-new","expires_in":3600}"#)
                }
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer access-old" {
                    return self.stub(status: 401, body: body)
                }
                return self.stub(body: self.jsonString(self.trackDict(id: 123)))
            }
            let client = TidalClient(
                auth: { currentAuth.get() },
                onPersist: { rotated in currentAuth.set(rotated) },
                session: makeStubbedSession(),
                retryDelays: []
            )
            let raw: TidalTrack = try await client.get("/tracks/123")
            XCTAssertEqual(raw.id, 123, name)
            XCTAssertEqual(tokenCalls.count(), 1, name)
            let entries = log.snapshot()
            XCTAssertEqual(entries.map { $0.request.url?.path }, ["/v1/tracks/123", "/v1/oauth2/token", "/v1/tracks/123"], name)
            XCTAssertEqual(entries[2].request.value(forHTTPHeaderField: "Authorization"), "Bearer access-new", name)
            XCTAssertEqual(currentAuth.get()?.accessToken, "access-new", name)
            XCTAssertEqual(currentAuth.get()?.refreshToken, "refresh-new", name)
        }
    }

    func testAPI401NonTokenSubStatusDoesNotRefresh() async throws {
        let tokenCalls = TidalCounter()
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.path == "/v1/oauth2/token" {
                tokenCalls.next()
                return self.stub(body: #"{"access_token":"access-new","refresh_token":"refresh-new","expires_in":3600}"#)
            }
            return self.stub(status: 401, body: #"{"status":401,"subStatus":4005,"userMessage":"Asset is not ready for playback"}"#)
        }
        let auth = makeAuth(accessToken: "access-old", expiresIn: 3600)
        let client = TidalClient(
            auth: { auth },
            session: makeStubbedSession(),
            retryDelays: []
        )
        await expectProviderError(.http(401)) {
            let _: TidalJSONValue = try await client.get("/tracks/123/playbackinfopostpaywall")
        }
        XCTAssertEqual(tokenCalls.count(), 0)
        XCTAssertEqual(log.count(), 1)
    }

    func testPlaybackInfoNonToken401MapsToUnavailable() async throws {
        let tokenCalls = TidalCounter()
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.path == "/v1/oauth2/token" {
                tokenCalls.next()
                return self.stub(body: #"{"access_token":"access-new","refresh_token":"refresh-new","expires_in":3600}"#)
            }
            return self.stub(status: 401, body: #"{"status":401,"subStatus":4005,"userMessage":"Asset is not ready for playback"}"#)
        }
        let auth = makeAuth(accessToken: "access-old", expiresIn: 3600)
        let client = TidalClient(auth: { auth }, session: makeStubbedSession(), retryDelays: [])
        await expectProviderError(.unavailable) {
            _ = try await client.playbackInfo(trackID: 123)
        }
        XCTAssertEqual(tokenCalls.count(), 0)
        XCTAssertEqual(log.count(), 1)
    }

    func testAPI401SecondUnauthorizedAfterRefreshIsHTTP401AndNotRepeated() async throws {
        let currentAuth = TidalBox<TidalAuth?>(makeAuth(
            accessToken: "access-old",
            refreshToken: "refresh-old",
            expiresIn: 3600
        ))
        let tokenCalls = TidalCounter()
        let rejected = TidalCounter()
        let persistCalls = TidalCounter()
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            if request.url?.path == "/v1/oauth2/token" {
                tokenCalls.next()
                return self.stub(body: #"{"access_token":"access-new","refresh_token":"refresh-new","expires_in":3600}"#)
            }
            return self.stub(status: 401, body: #"{"status":401,"subStatus":11003}"#)
        }
        let client = TidalClient(
            auth: { currentAuth.get() },
            onAuthRejected: { rejected.next() },
            onPersist: { rotated in
                persistCalls.next()
                currentAuth.set(rotated)
            },
            session: makeStubbedSession(),
            retryDelays: []
        )
        for _ in 0..<4 {
            await expectProviderError(.http(401)) {
                let _: TidalJSONValue = try await client.get("/tracks/1")
            }
        }
        XCTAssertEqual(tokenCalls.count(), 1)
        XCTAssertEqual(persistCalls.count(), 1)
        XCTAssertEqual(rejected.count(), 0)
        XCTAssertEqual(currentAuth.get()?.accessToken, "access-new")
        XCTAssertEqual(currentAuth.get()?.refreshToken, "refresh-new")
        // First call: old token 401 + refreshed token 401. Remaining 3 calls
        // retry with the refused fresh token without refreshing again.
        let apiCount = log.snapshot().filter { $0.request.url?.path == "/v1/tracks/1" }.count
        XCTAssertEqual(apiCount, 5)
    }

    func testAPI401WithRejectedRefreshSignsOut() async throws {
        let currentAuth = TidalBox<TidalAuth?>(makeAuth(
            accessToken: "access-old",
            refreshToken: "refresh-old",
            expiresIn: 3600
        ))
        let rejected = TidalCounter()
        TidalStubURLProtocol.handler = { request in
            if request.url?.path == "/v1/oauth2/token" {
                return self.stub(status: 400, body: #"{"error":"invalid_grant","error_description":"refresh token expired"}"#)
            }
            return self.stub(status: 401, body: #"{"status":401,"subStatus":11003}"#)
        }
        let client = TidalClient(
            auth: { currentAuth.get() },
            onAuthRejected: {
                rejected.next()
                currentAuth.set(nil)
            },
            session: makeStubbedSession(),
            retryDelays: []
        )
        await expectProviderError(.signInRequired) {
            let _: TidalJSONValue = try await client.get("/tracks/1")
        }
        XCTAssertEqual(rejected.count(), 1)
        XCTAssertNil(currentAuth.get())
    }

    // MARK: - Client error mapping

    func testClientMaps404ToNotFound() async throws {
        let auth = makeAuth()
        TidalStubURLProtocol.handler = { _ in self.stub(status: 404, body: "{}") }
        let client = TidalClient(auth: { auth }, session: makeStubbedSession(), retryDelays: [])
        await expectProviderError(.notFound) {
            let _: TidalJSONValue = try await client.get("/tracks/999")
        }
    }

    func testClientRetries429BoundedThenThrows() async throws {
        let auth = makeAuth()

        // No retries configured: the first 429 is final.
        let noRetryLog = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            noRetryLog.record(request)
            return self.stub(status: 429, body: "{}")
        }
        let noRetry = TidalClient(auth: { auth }, session: makeStubbedSession(), retryDelays: [])
        await expectProviderError(.http(429)) {
            let _: TidalJSONValue = try await noRetry.get("/tracks/1")
        }
        XCTAssertEqual(noRetryLog.count(), 1)

        // Bounded retries: two 429s then success.
        let log = TidalRequestLog()
        let counter = TidalCounter()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            if counter.next() <= 2 {
                return self.stub(status: 429, body: "{}", headers: ["Retry-After": "0"])
            }
            return self.stub(body: "{}")
        }
        let retrying = TidalClient(auth: { auth }, session: makeStubbedSession(), retryDelays: [0, 0])
        let value: TidalJSONValue = try await retrying.get("/tracks/1")
        guard case .object = value else { return XCTFail("expected object") }
        XCTAssertEqual(log.count(), 3)

        // Retries exhausted.
        let exhaustedLog = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            exhaustedLog.record(request)
            return self.stub(status: 429, body: "{}")
        }
        let exhausted = TidalClient(auth: { auth }, session: makeStubbedSession(), retryDelays: [0])
        await expectProviderError(.http(429)) {
            let _: TidalJSONValue = try await exhausted.get("/tracks/1")
        }
        XCTAssertEqual(exhaustedLog.count(), 2)
    }

    func testClientMapsServerTransportAndDecodeErrors() async throws {
        let auth = makeAuth()
        for status in [500, 503] {
            TidalStubURLProtocol.handler = { _ in self.stub(status: status, body: "down") }
            let client = TidalClient(auth: { auth }, session: makeStubbedSession(), retryDelays: [])
            await expectProviderError(.offline) {
                let _: TidalJSONValue = try await client.get("/tracks/1")
            }
        }
        for code in [URLError.Code.notConnectedToInternet, .timedOut, .cannotFindHost] {
            TidalStubURLProtocol.handler = { _ in throw URLError(code) }
            let client = TidalClient(auth: { auth }, session: makeStubbedSession(), retryDelays: [])
            await expectProviderError(.offline) {
                let _: TidalJSONValue = try await client.get("/tracks/1")
            }
        }
        TidalStubURLProtocol.handler = { _ in self.stub(body: "not json") }
        let client = TidalClient(auth: { auth }, session: makeStubbedSession(), retryDelays: [])
        do {
            let _: TidalJSONValue = try await client.get("/tracks/1")
            XCTFail("expected decoding error")
        } catch let error as ProviderError {
            guard case .decoding = error else {
                return XCTFail("expected decoding, got \(error)")
            }
        }
    }

    func testClientSignedOutThrowsSignInRequiredWithoutNetwork() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        let signedOut = TidalClient(auth: { nil }, session: makeStubbedSession(), retryDelays: [])
        await expectProviderError(.signInRequired) {
            let _: TidalJSONValue = try await signedOut.get("/tracks/1")
        }
        let nonReusable = makeAuth(refreshToken: nil)
        let noRefresh = TidalClient(auth: { nonReusable }, session: makeStubbedSession(), retryDelays: [])
        await expectProviderError(.signInRequired) {
            let _: TidalJSONValue = try await noRefresh.get("/tracks/1")
        }
        XCTAssertEqual(log.count(), 0)
    }

    func testSubStatusAndRetryDelayHelpers() {
        XCTAssertTrue(TidalClient.isTokenSubStatus(nil))
        for code in ["11001", "11002", "11003", "11101", "6001"] {
            XCTAssertTrue(TidalClient.isTokenSubStatus(code), code)
        }
        XCTAssertFalse(TidalClient.isTokenSubStatus("4005"))
        XCTAssertEqual(TidalClient.subStatus(from: Data(#"{"status":401,"subStatus":11003}"#.utf8)), "11003")
        XCTAssertEqual(TidalClient.subStatus(from: Data(#"{"status":401,"subStatus":"11003"}"#.utf8)), "11003")
        XCTAssertNil(TidalClient.subStatus(from: Data(#"{"status":401}"#.utf8)))
        XCTAssertNil(TidalClient.subStatus(from: Data()))
        XCTAssertNil(TidalClient.subStatus(from: Data("not json".utf8)))

        XCTAssertEqual(TidalClient.retryDelay(retryAfterHeader: "5", fallback: 1), 5)
        XCTAssertEqual(TidalClient.retryDelay(retryAfterHeader: "999", fallback: 1), 30)
        XCTAssertEqual(TidalClient.retryDelay(retryAfterHeader: "soon", fallback: 2), 2)
        XCTAssertEqual(TidalClient.retryDelay(retryAfterHeader: nil, fallback: -3), 0)
    }

    // MARK: - URL, ID and cover mapping

    func testURLAndFormBuilding() throws {
        let url = TidalURL.apiURL(
            base: URL(string: "https://api.tidal.com/v1")!,
            path: "/search",
            query: ["query": "a+b & c", "limit": "20"],
            countryCode: "GB"
        )
        XCTAssertEqual(url.path, "/v1/search")
        let items = queryItems(of: URLRequest(url: url))
        XCTAssertEqual(items["query"], "a+b & c")
        XCTAssertEqual(items["limit"], "20")
        XCTAssertEqual(items["countryCode"], "GB")

        // countryCode is replaced, not duplicated, and existing query survives.
        let replaced = TidalURL.apiURL(
            base: URL(string: "https://api.tidal.com/v1/tracks/1?countryCode=US&foo=bar")!,
            path: "",
            query: [:],
            countryCode: "DE"
        )
        XCTAssertEqual(replaced.path, "/v1/tracks/1")
        XCTAssertTrue(replaced.absoluteString.contains("foo=bar"))
        XCTAssertTrue(replaced.absoluteString.contains("countryCode=DE"))
        XCTAssertFalse(replaced.absoluteString.contains("US"))
        XCTAssertEqual(replaced.absoluteString.components(separatedBy: "countryCode=").count - 1, 1)

        XCTAssertEqual(
            TidalURL.endpoint(base: URL(string: "https://auth.tidal.com")!, path: "/v1/oauth2/token").absoluteString,
            "https://auth.tidal.com/v1/oauth2/token"
        )
        XCTAssertEqual(
            TidalURL.endpoint(base: URL(string: "https://api.tidal.com/v1")!, path: "/tracks/1").absoluteString,
            "https://api.tidal.com/v1/tracks/1"
        )
        XCTAssertEqual(
            TidalURL.formEncode(["b": "r_usr w_usr", "a": "x+y=z"]),
            "a=x%2By%3Dz&b=r_usr%20w_usr"
        )

        // Path segments built with percentEncode survive endpoint joining
        // without being double-encoded.
        let escaped = TidalURL.apiURL(
            base: URL(string: "https://api.tidal.com/v1")!,
            path: "/playlists/" + TidalURL.percentEncode("a/b c"),
            query: [:],
            countryCode: "US"
        )
        XCTAssertEqual(escaped.absoluteString, "https://api.tidal.com/v1/playlists/a%2Fb%20c?countryCode=US")
    }

    func testIDAndCoverURLMapping() throws {
        XCTAssertEqual(TidalID.track(123), "tidal:track:123")
        XCTAssertEqual(TidalID.artist(7), "tidal:artist:7")
        XCTAssertEqual(TidalID.album(55), "tidal:album:55")
        XCTAssertEqual(TidalID.playlist("abc"), "tidal:playlist:abc")
        XCTAssertEqual(TidalID.mix("m1"), "tidal:mix:m1")
        XCTAssertEqual(try TidalID.parseNumeric("tidal:track:12345", prefix: TidalID.trackPrefix), 12345)
        XCTAssertThrowsError(try TidalID.parseNumeric("tidal:album:12345", prefix: TidalID.trackPrefix))
        XCTAssertThrowsError(try TidalID.parseNumeric("tidal:track:0", prefix: TidalID.trackPrefix))
        XCTAssertThrowsError(try TidalID.parseNumeric("tidal:track:-1", prefix: TidalID.trackPrefix))
        XCTAssertThrowsError(try TidalID.parseNumeric("tidal:track:abc", prefix: TidalID.trackPrefix))
        XCTAssertEqual(try TidalID.parseString("tidal:playlist:abc-def", prefix: TidalID.playlistPrefix), "abc-def")
        XCTAssertThrowsError(try TidalID.parseString("tidal:playlist:   ", prefix: TidalID.playlistPrefix))

        XCTAssertEqual(
            TidalID.coverString("abc-def-ghi", size: 320),
            "https://resources.tidal.com/images/abc/def/ghi/320x320.jpg"
        )
        XCTAssertEqual(
            TidalID.coverString("abc-def", size: 1280),
            "https://resources.tidal.com/images/abc/def/1280x1280.jpg"
        )
        XCTAssertNil(TidalID.coverString(nil, size: 320))
        XCTAssertNil(TidalID.coverString("  ", size: 320))
        XCTAssertEqual(
            TidalID.coverURL("a-b", size: 320)?.absoluteString,
            "https://resources.tidal.com/images/a/b/320x320.jpg"
        )
        XCTAssertEqual(TidalID.trackCount(1), "1 track")
        XCTAssertEqual(TidalID.trackCount(3), "3 tracks")

        // Search token round-trip.
        let token = TidalSearchToken(query: "a+b/c? d", offset: 40)
        let raw = try XCTUnwrap(TidalSearchToken.encodeToken(token))
        XCTAssertFalse(raw.contains("="))
        XCTAssertEqual(TidalSearchToken.decodeToken(raw), token)
        XCTAssertNil(TidalSearchToken.decodeToken("not-a-token"))
        XCTAssertNil(TidalSearchToken.decodeToken(""))
    }

    // MARK: - Track mapping and search

    func testTrackMappingAndIDParsing() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: self.jsonString(self.trackDict(
                id: 123,
                title: "Midnight Drive",
                artistID: 7,
                artistName: "Neon Artist",
                albumID: 99,
                albumTitle: "Neon Nights",
                cover: "abc-def-ghi",
                duration: 185
            )))
        }
        let provider = makeProvider(auth: makeAuth())
        let track = try await provider.track(id: "tidal:track:123")
        XCTAssertEqual(track.id, "tidal:track:123")
        XCTAssertEqual(track.title, "Midnight Drive")
        XCTAssertEqual(track.artists, ["Neon Artist"])
        XCTAssertEqual(track.artistID, "tidal:artist:7")
        XCTAssertEqual(track.album, "Neon Nights")
        XCTAssertEqual(track.albumID, "tidal:album:99")
        XCTAssertEqual(track.duration, 185)
        XCTAssertEqual(track.thumbnailURL, "https://resources.tidal.com/images/abc/def/ghi/320x320.jpg")
        XCTAssertEqual(track.source, .tidal)
        XCTAssertEqual(track.rating, .none)
        XCTAssertEqual(path(of: log.last()?.request), "/v1/tracks/123")
        XCTAssertEqual(queryItems(of: log.last()?.request)["countryCode"], "US")

        for bad in ["tidal:track:", "tidal:track:abc", "tidal:track:0", "tidal:album:123", "123"] {
            await expectProviderError(.notFound) { _ = try await provider.track(id: bad) }
        }
        XCTAssertEqual(log.count(), 1)
    }

    func testTrackMappingMultipleArtistsAndMissingAlbum() throws {
        let raw = try JSONDecoder().decode(TidalTrack.self, from: Data("""
        {"id": 5, "title": "Duet", "duration": 200, "artists": [{"id": 7, "name": "Artist A"}, {"id": 8, "name": "Artist B"}], "album": {"id": 99, "title": "  ", "cover": "cov"}, "explicit": true}
        """.utf8))
        let track = raw.toTrack()
        XCTAssertEqual(track.id, "tidal:track:5")
        XCTAssertEqual(track.title, "Duet")
        XCTAssertEqual(track.artists, ["Artist A", "Artist B"])
        XCTAssertEqual(track.artistID, "tidal:artist:7")
        XCTAssertEqual(track.album, "")
        XCTAssertEqual(track.albumID, "tidal:album:99")
        XCTAssertEqual(track.thumbnailURL, "https://resources.tidal.com/images/cov/320x320.jpg")
        XCTAssertEqual(track.duration, 200)
        XCTAssertEqual(track.source, .tidal)

        let bare = try JSONDecoder().decode(TidalTrack.self, from: Data(#"{"id": 6, "title": "Bare"}"#.utf8))
        let bareTrack = bare.toTrack()
        XCTAssertEqual(bareTrack.id, "tidal:track:6")
        XCTAssertTrue(bareTrack.artists.isEmpty)
        XCTAssertNil(bareTrack.artistID)
        XCTAssertEqual(bareTrack.album, "")
        XCTAssertNil(bareTrack.albumID)
        XCTAssertNil(bareTrack.thumbnailURL)
        XCTAssertEqual(bareTrack.duration, 0)
        XCTAssertEqual(bareTrack.source, .tidal)
    }

    func testSearchMappingNextTokenAndSearchMore() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            let query = self.queryItems(of: request)
            if query["offset"] == "0" {
                return self.stub(body: self.jsonString([
                    "tracks": self.pageDict(
                        items: [self.trackDict(id: 1), self.trackDict(id: 2, title: "Second")],
                        total: 3
                    )
                ]))
            }
            return self.stub(body: self.jsonString([
                "tracks": self.pageDict(items: [self.trackDict(id: 3, title: "Third")], total: 3)
            ]))
        }
        let provider = makeProvider(auth: makeAuth())

        let page = try await provider.search("daft punk", kind: .tracks, offset: 0, limit: 2)
        XCTAssertEqual(page.tracks.map { $0.id }, ["tidal:track:1", "tidal:track:2"])
        XCTAssertEqual(page.tracks.first?.title, "Track 1")
        XCTAssertEqual(page.tracks[1].title, "Second")
        let token = try XCTUnwrap(page.next)
        let decoded = try XCTUnwrap(TidalSearchToken.decodeToken(token))
        XCTAssertEqual(decoded, TidalSearchToken(query: "daft punk", offset: 2))

        let firstQuery = queryItems(of: log.last()?.request)
        XCTAssertEqual(path(of: log.last()?.request), "/v1/search")
        XCTAssertEqual(firstQuery["query"], "daft punk")
        XCTAssertEqual(firstQuery["limit"], "2")
        XCTAssertEqual(firstQuery["offset"], "0")
        XCTAssertEqual(firstQuery["countryCode"], "US")
        XCTAssertEqual(log.last()?.request.value(forHTTPHeaderField: "Authorization"), "Bearer access-old")

        let more = try await provider.searchMore(token)
        XCTAssertEqual(more.tracks.map { $0.id }, ["tidal:track:3"])
        XCTAssertNil(more.next)
        let secondQuery = queryItems(of: log.last()?.request)
        XCTAssertEqual(secondQuery["query"], "daft punk")
        XCTAssertEqual(secondQuery["limit"], "20")
        XCTAssertEqual(secondQuery["offset"], "2")

        // Last page: offset + count == total → no next token.
        let lastPage = try await provider.search("daft punk", kind: .tracks, offset: 2, limit: 20)
        XCTAssertEqual(lastPage.tracks.count, 1)
        XCTAssertNil(lastPage.next)

        // Invalid continuation tokens are decoding errors and make no request.
        let countBefore = log.count()
        await expectProviderError(.decoding("Invalid TIDAL search continuation")) {
            _ = try await provider.searchMore("not-a-token")
        }
        XCTAssertEqual(log.count(), countBefore)
    }

    func testSearchCardKindsMapFromSearchResponseWithoutContinuation() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: self.jsonString([
                "tracks": self.pageDict(items: [self.trackDict(id: 1)], total: 100),
                "albums": self.pageDict(
                    items: [self.albumDict(
                        id: 55,
                        title: "Neon Nights",
                        cover: "cov-er",
                        releaseDate: "2019-05-01T00:00:00.000+0000",
                        numberOfTracks: 10
                    )],
                    total: 100
                ),
                "artists": self.pageDict(
                    items: [["id": 7, "name": "Neon Artist", "picture": "pic-1"]],
                    total: 100
                ),
                "playlists": self.pageDict(
                    items: [[
                        "uuid": "uuid-1",
                        "title": "Late Night",
                        "numberOfTracks": 3,
                        "squareImage": "sq-1",
                        "image": "img-1"
                    ]],
                    total: 100
                )
            ]))
        }
        let provider = makeProvider(auth: makeAuth())
        XCTAssertEqual(provider.supportedSearchKinds, [.tracks, .albums, .artists, .playlists])

        let albums = try await provider.search("daft punk", kind: .albums, offset: 0, limit: 20)
        XCTAssertTrue(albums.tracks.isEmpty)
        XCTAssertEqual(albums.items.map(\.id), ["tidal:album:55"])
        XCTAssertEqual(albums.items.map(\.kind), [.album])
        XCTAssertEqual(albums.items[0].title, "Neon Nights")
        XCTAssertEqual(albums.items[0].subtitle, "Album · 2019")
        XCTAssertEqual(
            albums.items[0].thumbnailURL?.absoluteString,
            "https://resources.tidal.com/images/cov/er/320x320.jpg"
        )
        XCTAssertEqual(albums.items[0].provider, .tidal)
        XCTAssertNil(albums.next)

        let artists = try await provider.search("daft punk", kind: .artists, offset: 0, limit: 20)
        XCTAssertTrue(artists.tracks.isEmpty)
        XCTAssertEqual(artists.items.map(\.id), ["tidal:artist:7"])
        XCTAssertEqual(artists.items.map(\.kind), [.artist])
        XCTAssertEqual(artists.items[0].title, "Neon Artist")
        XCTAssertNil(artists.items[0].subtitle)
        XCTAssertEqual(
            artists.items[0].thumbnailURL?.absoluteString,
            "https://resources.tidal.com/images/pic/1/320x320.jpg"
        )
        XCTAssertNil(artists.next)

        let playlists = try await provider.search("daft punk", kind: .playlists, offset: 0, limit: 20)
        XCTAssertTrue(playlists.tracks.isEmpty)
        XCTAssertEqual(playlists.items.map(\.id), ["tidal:playlist:uuid-1"])
        XCTAssertEqual(playlists.items.map(\.kind), [.playlist])
        XCTAssertEqual(playlists.items[0].title, "Late Night")
        XCTAssertEqual(playlists.items[0].subtitle, "3 tracks")
        XCTAssertEqual(
            playlists.items[0].thumbnailURL?.absoluteString,
            "https://resources.tidal.com/images/sq/1/320x320.jpg"
        )
        XCTAssertNil(playlists.next)

        let urls = log.urls()
        XCTAssertEqual(urls.map(\.path), ["/v1/search", "/v1/search", "/v1/search"])
        let last = try XCTUnwrap(log.last())
        let query = queryItems(of: last.request)
        XCTAssertEqual(query["query"], "daft punk")
        XCTAssertEqual(query["limit"], "20")
        XCTAssertEqual(query["offset"], "0")
        XCTAssertEqual(query["countryCode"], "US")
        XCTAssertEqual(last.request.value(forHTTPHeaderField: "Authorization"), "Bearer access-old")
    }

    func testSearchCardKindsSignedOutThrowSignInRequired() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        let signedOut = makeProvider(auth: nil)
        for kind in [SearchKind.albums, .artists, .playlists] {
            await expectProviderError(.signInRequired) {
                _ = try await signedOut.search("x", kind: kind, offset: 0, limit: 20)
            }
        }
        XCTAssertEqual(log.count(), 0)
    }

    // MARK: - Playlist dispatch (album / playlist / mix)

    func testPlaylistAlbumDispatchWithPagination() async throws {
        let log = TidalRequestLog()
        let firstBatch = (1...100).map { trackDict(id: $0) }
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            let path = request.url?.path ?? ""
            let query = self.queryItems(of: request)
            if path == "/v1/albums/55" {
                return self.stub(body: self.jsonString(self.albumDict(
                    id: 55,
                    title: "Neon Nights",
                    cover: "cov-er",
                    releaseDate: "2019-05-01T00:00:00.000+0000",
                    numberOfTracks: 101
                )))
            }
            if path == "/v1/albums/55/tracks" {
                if query["offset"] == "100" {
                    return self.stub(body: self.jsonString(self.pageDict(items: [self.trackDict(id: 101)], total: 101)))
                }
                return self.stub(body: self.jsonString(self.pageDict(items: firstBatch, total: 101)))
            }
            if path == "/v1/albums/56" {
                return self.stub(body: self.jsonString(self.albumDict(
                    id: 56,
                    title: "Plain Album",
                    cover: nil,
                    releaseDate: nil,
                    artists: nil
                )))
            }
            if path == "/v1/albums/56/tracks" {
                return self.stub(body: self.jsonString(self.pageDict(items: [self.trackDict(id: 201)], total: 1)))
            }
            return self.stub(status: 404, body: "{}")
        }
        let provider = makeProvider(auth: makeAuth())

        let album = try await provider.playlist(id: "tidal:album:55")
        XCTAssertEqual(album.id, "tidal:album:55")
        XCTAssertEqual(album.title, "Neon Nights")
        XCTAssertEqual(album.subtitle, "Neon Artist · Album · 2019")
        XCTAssertEqual(album.thumbnailURL?.absoluteString, "https://resources.tidal.com/images/cov/er/1280x1280.jpg")
        XCTAssertEqual(album.tracks.count, 101)
        XCTAssertEqual(album.tracks.first?.id, "tidal:track:1")
        XCTAssertEqual(album.tracks.last?.id, "tidal:track:101")

        let entries = log.snapshot()
        XCTAssertEqual(entries.map { $0.request.url?.path }, [
            "/v1/albums/55",
            "/v1/albums/55/tracks",
            "/v1/albums/55/tracks"
        ])
        let firstTracksQuery = queryItems(of: entries[1].request)
        XCTAssertEqual(firstTracksQuery["limit"], "100")
        XCTAssertEqual(firstTracksQuery["offset"], "0")
        XCTAssertEqual(firstTracksQuery["countryCode"], "US")
        XCTAssertEqual(queryItems(of: entries[2].request)["offset"], "100")
        XCTAssertEqual(queryItems(of: entries[2].request)["limit"], "100")

        let plain = try await provider.playlist(id: "tidal:album:56")
        XCTAssertEqual(plain.id, "tidal:album:56")
        XCTAssertEqual(plain.title, "Plain Album")
        XCTAssertEqual(plain.subtitle, "Album")
        XCTAssertNil(plain.thumbnailURL)
        XCTAssertEqual(plain.tracks.map { $0.id }, ["tidal:track:201"])
    }

    func testPlaylistAndMixDispatch() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/v1/playlists/abc-def":
                return self.stub(body: self.jsonString([
                    "uuid": "abc-def",
                    "title": "Late Night",
                    "description": "Smooth",
                    "numberOfTracks": 2,
                    "squareImage": "sq-img",
                    "image": "wide-img"
                ]))
            case "/v1/playlists/abc-def/tracks":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [self.trackDict(id: 1), self.trackDict(id: 2)],
                    total: 2
                )))
            case "/v1/playlists/pl-2":
                return self.stub(body: self.jsonString([
                    "uuid": "pl-2",
                    "title": "Single",
                    "numberOfTracks": 1,
                    "image": "wide-img"
                ]))
            case "/v1/playlists/pl-2/tracks":
                return self.stub(body: self.jsonString(self.pageDict(items: [self.trackDict(id: 3)], total: 1)))
            case "/v1/mixes/mix-1":
                return self.stub(body: self.jsonString([
                    "title": "Daily Mix",
                    "subTitle": "Made for you",
                    "description": "Fresh picks",
                    "image": "mix-img"
                ]))
            case "/v1/mixes/mix-1/items":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [self.trackDict(id: 4), self.trackDict(id: 5)],
                    total: 2
                )))
            default:
                return self.stub(status: 404, body: "{}")
            }
        }
        let provider = makeProvider(auth: makeAuth())

        let playlist = try await provider.playlist(id: "tidal:playlist:abc-def")
        XCTAssertEqual(playlist.id, "tidal:playlist:abc-def")
        XCTAssertEqual(playlist.title, "Late Night")
        XCTAssertEqual(playlist.subtitle, "2 tracks")
        XCTAssertEqual(playlist.thumbnailURL?.absoluteString, "https://resources.tidal.com/images/sq/img/1280x1280.jpg")
        XCTAssertEqual(playlist.tracks.map { $0.id }, ["tidal:track:1", "tidal:track:2"])

        let single = try await provider.playlist(id: "tidal:playlist:pl-2")
        XCTAssertEqual(single.subtitle, "1 track")
        XCTAssertEqual(single.thumbnailURL?.absoluteString, "https://resources.tidal.com/images/wide/img/1280x1280.jpg")
        XCTAssertEqual(single.tracks.map { $0.id }, ["tidal:track:3"])

        let mix = try await provider.playlist(id: "tidal:mix:mix-1")
        XCTAssertEqual(mix.id, "tidal:mix:mix-1")
        XCTAssertEqual(mix.title, "Daily Mix")
        XCTAssertEqual(mix.subtitle, "Made for you")
        XCTAssertEqual(mix.thumbnailURL?.absoluteString, "https://resources.tidal.com/images/mix/img/1280x1280.jpg")
        XCTAssertEqual(mix.tracks.map { $0.id }, ["tidal:track:4", "tidal:track:5"])

        XCTAssertEqual(log.urls().map { $0.path }, [
            "/v1/playlists/abc-def",
            "/v1/playlists/abc-def/tracks",
            "/v1/playlists/pl-2",
            "/v1/playlists/pl-2/tracks",
            "/v1/mixes/mix-1",
            "/v1/mixes/mix-1/items"
        ])
        let mixItemsQuery = queryItems(of: log.last()?.request)
        XCTAssertEqual(mixItemsQuery["limit"], "100")
        XCTAssertEqual(mixItemsQuery["offset"], "0")
        XCTAssertEqual(mixItemsQuery["countryCode"], "US")

        await expectProviderError(.notFound) { _ = try await provider.playlist(id: "tidal:mix:") }
        await expectProviderError(.notFound) { _ = try await provider.playlist(id: "tidal:playlist:   ") }
        await expectProviderError(.notFound) { _ = try await provider.playlist(id: "sc:playlist:abc") }
    }

    func testPlaylistAndMixIDsArePathEscaped() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            let url = request.url?.absoluteString ?? ""
            if url.contains("/v1/playlists/a%2Fb%20c/tracks") {
                return self.stub(body: self.jsonString(self.pageDict(items: [], total: 0)))
            }
            if url.contains("/v1/playlists/a%2Fb%20c?") {
                return self.stub(body: self.jsonString([
                    "uuid": "a/b c",
                    "title": "Escaped Playlist",
                    "numberOfTracks": 0
                ]))
            }
            if url.contains("/v1/mixes/m%231/items") {
                return self.stub(body: self.jsonString(self.pageDict(items: [], total: 0)))
            }
            if url.contains("/v1/mixes/m%231?") {
                return self.stub(body: self.jsonString(["title": "Escaped Mix"]))
            }
            return self.stub(status: 404, body: "{}")
        }
        let provider = makeProvider(auth: makeAuth())

        let playlist = try await provider.playlist(id: "tidal:playlist:a/b c")
        XCTAssertEqual(playlist.title, "Escaped Playlist")
        let mix = try await provider.playlist(id: "tidal:mix:m#1")
        XCTAssertEqual(mix.title, "Escaped Mix")

        let urls = log.urls().map { $0.absoluteString }
        XCTAssertEqual(urls.count, 4)
        XCTAssertTrue(urls[0].contains("/v1/playlists/a%2Fb%20c?"), urls[0])
        XCTAssertTrue(urls[1].contains("/v1/playlists/a%2Fb%20c/tracks?"), urls[1])
        XCTAssertTrue(urls[2].contains("/v1/mixes/m%231?"), urls[2])
        XCTAssertTrue(urls[3].contains("/v1/mixes/m%231/items?"), urls[3])
    }

    // MARK: - Artist and radio

    func testArtistPageMapping() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/v1/artists/7":
                return self.stub(body: self.jsonString(["id": 7, "name": "Neon Artist", "picture": "pic-ture"]))
            case "/v1/artists/7/toptracks":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [self.trackDict(id: 1), self.trackDict(id: 2)],
                    total: 2
                )))
            case "/v1/artists/7/albums":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [self.albumDict(id: 55, title: "Neon Nights", cover: "cov-er", releaseDate: "2019-05-01")],
                    total: 1
                )))
            default:
                return self.stub(status: 404, body: "{}")
            }
        }
        let provider = makeProvider(auth: makeAuth())

        let artist = try await provider.artist(id: "tidal:artist:7")
        XCTAssertEqual(artist.id, "tidal:artist:7")
        XCTAssertEqual(artist.name, "Neon Artist")
        XCTAssertEqual(artist.thumbnailURL?.absoluteString, "https://resources.tidal.com/images/pic/ture/1280x1280.jpg")
        XCTAssertEqual(artist.topTracks.map { $0.id }, ["tidal:track:1", "tidal:track:2"])
        XCTAssertEqual(artist.albums.count, 1)
        XCTAssertEqual(artist.albums.first?.id, "tidal:album:55")
        XCTAssertEqual(artist.albums.first?.kind, .album)
        XCTAssertEqual(artist.albums.first?.subtitle, "Album · 2019")
        XCTAssertEqual(artist.albums.first?.thumbnailURL?.absoluteString, "https://resources.tidal.com/images/cov/er/320x320.jpg")
        XCTAssertEqual(artist.albums.first?.provider, .tidal)
        XCTAssertTrue(artist.playlists.isEmpty)

        let entries = log.snapshot()
        XCTAssertEqual(entries.map { $0.request.url?.path }, [
            "/v1/artists/7",
            "/v1/artists/7/toptracks",
            "/v1/artists/7/albums"
        ])
        XCTAssertEqual(queryItems(of: entries[1].request)["limit"], "20")
        XCTAssertEqual(queryItems(of: entries[2].request)["limit"], "50")

        await expectProviderError(.notFound) { _ = try await provider.artist(id: "tidal:track:7") }
        XCTAssertEqual(log.count(), 3)
    }

    func testRelatedRadioExcludesSeed() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: self.jsonString(self.pageDict(
                items: [self.trackDict(id: 123), self.trackDict(id: 124), self.trackDict(id: 125)],
                total: 3
            )))
        }
        let provider = makeProvider(auth: makeAuth())
        let related = try await provider.related(trackID: "tidal:track:123")
        XCTAssertEqual(related.map { $0.id }, ["tidal:track:124", "tidal:track:125"])
        XCTAssertEqual(path(of: log.last()?.request), "/v1/tracks/123/radio")
        XCTAssertEqual(queryItems(of: log.last()?.request)["limit"], "20")
        XCTAssertEqual(queryItems(of: log.last()?.request)["countryCode"], "US")

        await expectProviderError(.notFound) { _ = try await provider.related(trackID: "tidal:track:abc") }
    }

    // MARK: - Library and rate

    func testLibraryFavoritesEnvelopesAndPagination() async throws {
        let log = TidalRequestLog()
        let firstBatch = (1...100).map { favoriteEnvelope(trackDict(id: $0)) }
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            let path = request.url?.path ?? ""
            let query = self.queryItems(of: request)
            switch path {
            case "/v1/users/42/favorites/tracks":
                if query["offset"] == "100" {
                    return self.stub(body: self.jsonString(self.pageDict(
                        items: [self.favoriteEnvelope(self.trackDict(id: 101))],
                        total: 101
                    )))
                }
                return self.stub(body: self.jsonString(self.pageDict(items: firstBatch, total: 101)))
            case "/v1/users/42/favorites/albums":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [self.favoriteEnvelope(self.albumDict(id: 55))],
                    total: 1
                )))
            case "/v1/users/42/favorites/artists":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [self.favoriteEnvelope(["id": 7, "name": "Neon Artist", "picture": "pic-ture"])],
                    total: 1
                )))
            case "/v1/users/42/playlists":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [[
                        "uuid": "pl-1",
                        "title": "My List",
                        "numberOfTracks": 3,
                        "image": "list-img"
                    ]],
                    total: 1
                )))
            default:
                return self.stub(status: 404, body: "{}")
            }
        }
        let provider = makeProvider(auth: makeAuth())

        let library = try await provider.library()
        XCTAssertEqual(library.likedTracks.count, 101)
        XCTAssertEqual(library.likedTracks.first?.id, "tidal:track:1")
        XCTAssertEqual(library.likedTracks.last?.id, "tidal:track:101")
        XCTAssertEqual(library.likedTracks.first?.source, .tidal)
        XCTAssertEqual(library.likedTracks.first?.artists, ["Neon Artist"])
        XCTAssertEqual(library.likedTracks.first?.artistID, "tidal:artist:7")
        XCTAssertEqual(library.likedTracks.first?.album, "Neon Nights")
        XCTAssertEqual(library.likedTracks.first?.albumID, "tidal:album:99")
        XCTAssertEqual(library.likedTracks.first?.thumbnailURL, "https://resources.tidal.com/images/abc/def/320x320.jpg")

        XCTAssertEqual(library.albums.count, 1)
        XCTAssertEqual(library.albums.first?.id, "tidal:album:55")
        XCTAssertEqual(library.albums.first?.kind, .album)
        XCTAssertEqual(library.albums.first?.subtitle, "Album · 2019")
        XCTAssertEqual(library.albums.first?.thumbnailURL?.absoluteString, "https://resources.tidal.com/images/cov/er/320x320.jpg")

        XCTAssertEqual(library.artists.count, 1)
        XCTAssertEqual(library.artists.first?.id, "tidal:artist:7")
        XCTAssertEqual(library.artists.first?.kind, .artist)
        XCTAssertEqual(library.artists.first?.title, "Neon Artist")
        XCTAssertNil(library.artists.first?.subtitle)
        XCTAssertEqual(library.artists.first?.thumbnailURL?.absoluteString, "https://resources.tidal.com/images/pic/ture/320x320.jpg")

        XCTAssertEqual(library.playlists.count, 1)
        XCTAssertEqual(library.playlists.first?.id, "tidal:playlist:pl-1")
        XCTAssertEqual(library.playlists.first?.kind, .playlist)
        XCTAssertEqual(library.playlists.first?.subtitle, "3 tracks")
        XCTAssertEqual(library.playlists.first?.thumbnailURL?.absoluteString, "https://resources.tidal.com/images/list/img/320x320.jpg")

        let entries = log.snapshot()
        XCTAssertEqual(entries.map { $0.request.url?.path }, [
            "/v1/users/42/favorites/tracks",
            "/v1/users/42/favorites/tracks",
            "/v1/users/42/favorites/albums",
            "/v1/users/42/favorites/artists",
            "/v1/users/42/playlists"
        ])
        XCTAssertEqual(queryItems(of: entries[0].request)["offset"], "0")
        XCTAssertEqual(queryItems(of: entries[1].request)["offset"], "100")
        for entry in entries {
            let query = queryItems(of: entry.request)
            XCTAssertEqual(query["limit"], "100")
            XCTAssertEqual(query["countryCode"], "US")
            XCTAssertEqual(entry.request.value(forHTTPHeaderField: "Authorization"), "Bearer access-old")
        }
    }

    func testLibraryOptionalSectionFailuresKeepLikedTracks() async throws {
        // `/favorites/artists` is not called by Go and can answer 500; likes,
        // albums and playlists must still come back. A failing albums or
        // playlists call degrades to [] instead of failing the snapshot.
        let artistsFail = TidalBox<Bool>(true)
        let albumsFail = TidalBox<Bool>(true)
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/v1/users/42/favorites/tracks":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [self.favoriteEnvelope(self.trackDict(id: 10))],
                    total: 1
                )))
            case "/v1/users/42/favorites/albums":
                if albumsFail.get() {
                    return self.stub(status: 500, body: "down")
                }
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [self.favoriteEnvelope(self.albumDict(id: 55))],
                    total: 1
                )))
            case "/v1/users/42/favorites/artists":
                if artistsFail.get() {
                    return self.stub(status: 500, body: "down")
                }
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [self.favoriteEnvelope(["id": 7, "name": "Neon Artist"])],
                    total: 1
                )))
            case "/v1/users/42/playlists":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [["uuid": "pl-1", "title": "My List", "numberOfTracks": 2]],
                    total: 1
                )))
            default:
                return self.stub(status: 404, body: "{}")
            }
        }
        let provider = makeProvider(auth: makeAuth())

        let degraded = try await provider.library()
        XCTAssertEqual(degraded.likedTracks.map { $0.id }, ["tidal:track:10"])
        XCTAssertEqual(degraded.playlists.map { $0.id }, ["tidal:playlist:pl-1"])
        XCTAssertTrue(degraded.albums.isEmpty)
        XCTAssertTrue(degraded.artists.isEmpty)

        // Only the artists endpoint fails: likes, albums and playlists all load.
        artistsFail.set(false)
        albumsFail.set(false)
        let healthy = try await provider.library()
        XCTAssertEqual(healthy.likedTracks.map { $0.id }, ["tidal:track:10"])
        XCTAssertEqual(healthy.albums.map { $0.id }, ["tidal:album:55"])
        XCTAssertEqual(healthy.artists.map { $0.id }, ["tidal:artist:7"])
        XCTAssertEqual(healthy.playlists.map { $0.id }, ["tidal:playlist:pl-1"])

        // Every section is still requested, in the same order, both times.
        let paths = log.snapshot().map { $0.request.url?.path ?? "" }
        XCTAssertEqual(paths, [
            "/v1/users/42/favorites/tracks",
            "/v1/users/42/favorites/albums",
            "/v1/users/42/favorites/artists",
            "/v1/users/42/playlists",
            "/v1/users/42/favorites/tracks",
            "/v1/users/42/favorites/albums",
            "/v1/users/42/favorites/artists",
            "/v1/users/42/playlists"
        ])
    }

    func testRateLikedPostsNoneDeletesDislikedUnsupported() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        let provider = makeProvider(auth: makeAuth())

        try await provider.rate(trackID: "tidal:track:123", rating: .liked)
        let liked = try XCTUnwrap(log.last())
        XCTAssertEqual(liked.request.httpMethod, "POST")
        XCTAssertEqual(liked.request.url?.path, "/v1/users/42/favorites/tracks")
        XCTAssertEqual(queryItems(of: liked.request)["countryCode"], "US")
        XCTAssertEqual(liked.request.value(forHTTPHeaderField: "Authorization"), "Bearer access-old")
        XCTAssertEqual(liked.request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertEqual(TidalRequestLog.formBody(liked), ["trackIds": "123"])

        try await provider.rate(trackID: "tidal:track:123", rating: .none)
        let unliked = try XCTUnwrap(log.last())
        XCTAssertEqual(unliked.request.httpMethod, "DELETE")
        XCTAssertEqual(unliked.request.url?.path, "/v1/users/42/favorites/tracks/123")
        XCTAssertEqual(queryItems(of: unliked.request)["countryCode"], "US")
        XCTAssertEqual(unliked.request.value(forHTTPHeaderField: "Authorization"), "Bearer access-old")
        XCTAssertTrue(unliked.body.isEmpty)

        let countBefore = log.count()
        await expectProviderError(.unsupported) {
            try await provider.rate(trackID: "tidal:track:123", rating: .disliked)
        }
        await expectProviderError(.notFound) {
            try await provider.rate(trackID: "tidal:track:abc", rating: .liked)
        }
        XCTAssertEqual(log.count(), countBefore)

        let signedOut = makeProvider(auth: nil)
        await expectProviderError(.signInRequired) {
            try await signedOut.rate(trackID: "tidal:track:123", rating: .liked)
        }
        await expectProviderError(.signInRequired) {
            try await signedOut.rate(trackID: "tidal:track:123", rating: .disliked)
        }
        XCTAssertEqual(log.count(), countBefore)
    }

    func testProviderSignedOutCatalogueCallsThrowSignInRequired() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        // Provider without its own auth closure: the client enforces sign-in.
        let client = TidalClient(auth: { nil }, session: makeStubbedSession(), retryDelays: [])
        let provider = TidalProvider(client: client)

        let home = try await provider.home()
        XCTAssertTrue(home.isEmpty)
        await expectProviderError(.signInRequired) {
            _ = try await provider.search("x", kind: .tracks, offset: 0, limit: 20)
        }
        await expectProviderError(.signInRequired) {
            _ = try await provider.search("x", kind: .albums, offset: 0, limit: 20)
        }
        await expectProviderError(.signInRequired) { _ = try await provider.track(id: "tidal:track:123") }
        await expectProviderError(.signInRequired) { _ = try await provider.playlist(id: "tidal:playlist:abc") }
        await expectProviderError(.signInRequired) { _ = try await provider.artist(id: "tidal:artist:7") }
        await expectProviderError(.signInRequired) { _ = try await provider.related(trackID: "tidal:track:123") }
        await expectProviderError(.signInRequired) {
            _ = try await provider.resolveStream(Track(id: "tidal:track:123", title: "x", source: .tidal))
        }
        await expectProviderError(.signInRequired) { _ = try await provider.library() }
        await expectProviderError(.signInRequired) {
            try await provider.rate(trackID: "tidal:track:123", rating: .liked)
        }
        XCTAssertEqual(log.count(), 0)
    }

    func testProviderSettingsFallbackAndAuthClosurePriority() async throws {
        let settings = try makeSettings()
        let stored = makeAuth(accessToken: "access-stored", refreshToken: "refresh-stored")
        let storedJSON = String(data: try JSONEncoder().encode(stored), encoding: .utf8)!
        try settings.set(storedJSON, for: "tidal_auth")

        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: self.jsonString(self.trackDict(id: 123)))
        }

        // No auth closure: the provider reads the stored `tidal_auth` blob.
        let fromSettings = TidalProvider(settings: settings, session: makeStubbedSession())
        let track = try await fromSettings.track(id: "tidal:track:123")
        XCTAssertEqual(track.id, "tidal:track:123")
        XCTAssertEqual(log.last()?.request.value(forHTTPHeaderField: "Authorization"), "Bearer access-stored")

        // An explicit auth closure takes priority over the stored blob.
        let closureAuth = makeAuth(accessToken: "access-closure", refreshToken: "refresh-closure")
        let fromClosure = TidalProvider(
            settings: settings,
            session: makeStubbedSession(),
            auth: { closureAuth }
        )
        _ = try await fromClosure.track(id: "tidal:track:123")
        XCTAssertEqual(log.last()?.request.value(forHTTPHeaderField: "Authorization"), "Bearer access-closure")
    }

    // MARK: - Home

    func testHomeSignedOutReturnsEmptyWithoutNetwork() async throws {
        let log = TidalRequestLog()
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: "{}")
        }
        let signedOut = makeProvider(auth: nil)
        let shelves = try await signedOut.home()
        XCTAssertTrue(shelves.isEmpty)
        XCTAssertEqual(log.count(), 0)

        // Provider without its own auth closure relies on the client's auth.
        let client = TidalClient(auth: { nil }, session: makeStubbedSession(), retryDelays: [])
        let bare = TidalProvider(client: client)
        let bareShelves = try await bare.home()
        XCTAssertTrue(bareShelves.isEmpty)
        XCTAssertEqual(log.count(), 0)
    }

    func testHomeSignedInBuildsShelvesFromLibraryAndMixes() async throws {
        let log = TidalRequestLog()
        let homeJSON: [String: Any] = [
            "sections": [
                [
                    "items": [
                        ["type": "MIX", "title": "Daily Mix 1", "mixId": "mix-1", "subTitle": "Made for you", "image": "miximage1"],
                        ["type": "mix", "id": "mix-2", "title": "Mix 2", "image": "miximage2"],
                        ["type": "playlist", "id": "pl-1", "title": "Not a mix"],
                        ["id": "mix-3", "title": "Id Mix", "image": "miximage3"],
                        ["mixId": "mix-1", "title": "Duplicate Mix 1"]
                    ]
                ]
            ]
        ]
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/v1/users/42/favorites/tracks":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [self.favoriteEnvelope(self.trackDict(id: 10, artistName: "Neon Artist"))],
                    total: 1
                )))
            case "/v1/users/42/favorites/albums":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [self.favoriteEnvelope(self.albumDict(id: 55, releaseDate: "2019-05-01"))],
                    total: 1
                )))
            case "/v1/users/42/favorites/artists":
                return self.stub(body: self.jsonString(self.pageDict(items: [], total: 0)))
            case "/v1/users/42/playlists":
                return self.stub(body: self.jsonString(self.pageDict(
                    items: [[
                        "uuid": "pl-1",
                        "title": "My List",
                        "numberOfTracks": 3,
                        "image": "listimg"
                    ]],
                    total: 1
                )))
            case "/v1/pages/home":
                return self.stub(body: self.jsonString(homeJSON))
            default:
                return self.stub(status: 404, body: "{}")
            }
        }
        let provider = makeProvider(auth: makeAuth())
        let shelves = try await provider.home()

        XCTAssertEqual(shelves.map { $0.title }, ["Your playlists", "Your tracks", "Your albums", "Mixes for you"])
        XCTAssertEqual(shelves.map { $0.id }, [
            "tidal:home:playlists", "tidal:home:tracks", "tidal:home:albums", "tidal:home:mixes"
        ])

        XCTAssertEqual(shelves[0].items.map { $0.id }, ["tidal:playlist:pl-1"])
        XCTAssertEqual(shelves[0].items[0].kind, .playlist)
        XCTAssertEqual(shelves[0].items[0].subtitle, "3 tracks")
        XCTAssertEqual(shelves[0].items[0].thumbnailURL?.absoluteString, "https://resources.tidal.com/images/listimg/320x320.jpg")
        XCTAssertEqual(shelves[0].items[0].provider, .tidal)

        XCTAssertEqual(shelves[1].items.map { $0.id }, ["tidal:track:10"])
        XCTAssertEqual(shelves[1].items[0].kind, .song)
        XCTAssertEqual(shelves[1].items[0].title, "Track 10")
        XCTAssertEqual(shelves[1].items[0].subtitle, "Neon Artist")
        XCTAssertEqual(shelves[1].items[0].thumbnailURL?.absoluteString, "https://resources.tidal.com/images/abc/def/320x320.jpg")

        XCTAssertEqual(shelves[2].items.map { $0.id }, ["tidal:album:55"])
        XCTAssertEqual(shelves[2].items[0].kind, .album)
        XCTAssertEqual(shelves[2].items[0].subtitle, "Album · 2019")

        XCTAssertEqual(shelves[3].items.map { $0.id }, ["tidal:mix:mix-1", "tidal:mix:mix-2", "tidal:mix:mix-3"])
        XCTAssertEqual(shelves[3].items.map { $0.title }, ["Daily Mix 1", "Mix 2", "Id Mix"])
        XCTAssertEqual(shelves[3].items.map { $0.subtitle }, ["Made for you", nil, nil])
        XCTAssertEqual(shelves[3].items.map { $0.kind }, [.playlist, .playlist, .playlist])
        XCTAssertEqual(shelves[3].items[0].thumbnailURL?.absoluteString, "https://resources.tidal.com/images/miximage1/320x320.jpg")
        XCTAssertEqual(shelves[3].items[1].thumbnailURL?.absoluteString, "https://resources.tidal.com/images/miximage2/320x320.jpg")

        let homeEntry = try XCTUnwrap(log.last())
        XCTAssertEqual(homeEntry.request.url?.path, "/v1/pages/home")
        let homeQuery = queryItems(of: homeEntry.request)
        XCTAssertEqual(homeQuery["deviceType"], "BROWSER")
        XCTAssertEqual(homeQuery["countryCode"], "US")
    }

    func testHomeOmitsEmptyShelves() async throws {
        TidalStubURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path == "/v1/pages/home" {
                return self.stub(body: "{}")
            }
            return self.stub(body: self.jsonString(self.pageDict(items: [], total: 0)))
        }
        let provider = makeProvider(auth: makeAuth())
        let shelves = try await provider.home()
        XCTAssertTrue(shelves.isEmpty)
    }

    // MARK: - Stream resolution

    func testBTSManifestDecode() throws {
        let direct = base64(#"{"urls":["","https://audio.example/track.flac"],"codecs":"flac","encryptionType":"NONE"}"#)
        let info = TidalPlaybackInfo(
            manifestMimeType: "application/vnd.tidal.bts",
            manifest: direct,
            audioQuality: "LOSSLESS",
            assetPresentation: "FULL"
        )
        let stream = try info.streamInfo()
        XCTAssertEqual(stream.url.absoluteString, "https://audio.example/track.flac")
        XCTAssertEqual(stream.codec, "flac")
        XCTAssertTrue(stream.headers.isEmpty)
        XCTAssertNil(stream.expiresAt)

        // Missing codecs defaults to "flac"; lowercase "none" is unencrypted.
        let noCodec = TidalPlaybackInfo(
            manifestMimeType: "application/vnd.tidal.bts",
            manifest: base64(#"{"urls":["https://audio.example/t.flac"],"encryptionType":"none"}"#)
        )
        XCTAssertEqual(try noCodec.streamInfo().codec, "flac")
        XCTAssertEqual(try noCodec.streamInfo().url.absoluteString, "https://audio.example/t.flac")

        // Explicit codecs value is preserved; "full" is case-insensitive.
        let withCodec = TidalPlaybackInfo(
            manifestMimeType: "application/vnd.tidal.bts",
            manifest: base64(#"{"urls":["https://audio.example/t.flac"],"codecs":"mp4a.40.2"}"#),
            assetPresentation: "full"
        )
        XCTAssertEqual(try withCodec.streamInfo().codec, "mp4a.40.2")
        XCTAssertEqual(try withCodec.streamInfo().url.absoluteString, "https://audio.example/t.flac")
    }

    func testResolveStreamRejectsProtectedAndNonFullManifests() throws {
        let url = "https://audio.example/track.flac"
        func bts(_ json: String, presentation: String? = "FULL") -> TidalPlaybackInfo {
            TidalPlaybackInfo(
                manifestMimeType: "application/vnd.tidal.bts",
                manifest: base64(json),
                audioQuality: "LOSSLESS",
                assetPresentation: presentation
            )
        }
        let protectedCases = [
            #"{"urls":["\#(url)"],"encryptionType":"OLD_AES"}"#,
            #"{"urls":["\#(url)"],"encryptionType":"NONE","keyId":"key-1"}"#,
            #"{"urls":["\#(url)"],"keyId":"key-1"}"#
        ]
        for json in protectedCases {
            XCTAssertThrowsError(try bts(json).streamInfo()) { error in
                XCTAssertEqual(error as? ProviderError, .unavailable)
            }
        }

        // Preview / streamed / blank asset presentations are rejected.
        let fullJSON = #"{"urls":["\#(url)"],"encryptionType":"NONE"}"#
        for presentation in ["PREVIEW", "STREAM", ""] {
            XCTAssertThrowsError(try bts(fullJSON, presentation: presentation).streamInfo()) { error in
                XCTAssertEqual(error as? ProviderError, .unavailable)
            }
        }
        // Absent assetPresentation is accepted.
        XCTAssertEqual(try bts(fullJSON, presentation: nil).streamInfo().url.absoluteString, url)

        // No usable URL.
        for json in [#"{"codecs":"flac"}"#, #"{"urls":["","  "]}"#] {
            XCTAssertThrowsError(try bts(json).streamInfo()) { error in
                XCTAssertEqual(error as? ProviderError, .unavailable)
            }
        }

        // Unreadable manifests map to .decoding.
        let badBase64 = TidalPlaybackInfo(manifestMimeType: "application/vnd.tidal.bts", manifest: "!!!not-base64!!!")
        XCTAssertThrowsError(try badBase64.streamInfo()) { error in
            guard let providerError = error as? ProviderError, case .decoding = providerError else {
                return XCTFail("expected decoding, got \(error)")
            }
        }
        let badJSON = TidalPlaybackInfo(manifestMimeType: "application/vnd.tidal.bts", manifest: base64("not json"))
        XCTAssertThrowsError(try badJSON.streamInfo()) { error in
            guard let providerError = error as? ProviderError, case .decoding = providerError else {
                return XCTFail("expected decoding, got \(error)")
            }
        }
        let missingManifest = TidalPlaybackInfo(manifestMimeType: "application/vnd.tidal.bts", manifest: nil)
        XCTAssertThrowsError(try missingManifest.streamInfo()) { error in
            guard let providerError = error as? ProviderError, case .decoding = providerError else {
                return XCTFail("expected decoding, got \(error)")
            }
        }
    }

    func testResolveStreamDASHAndUnknownMimeUnavailable() throws {
        let dash = TidalPlaybackInfo(
            manifestMimeType: "application/dash+xml",
            manifest: base64("<MPD><Period><AdaptationSet/></Period></MPD>"),
            audioQuality: "LOSSLESS",
            assetPresentation: "FULL"
        )
        XCTAssertThrowsError(try dash.streamInfo()) { error in
            XCTAssertEqual(error as? ProviderError, .unavailable)
        }
        let protectedDASH = TidalPlaybackInfo(
            manifestMimeType: "application/dash+xml",
            manifest: base64(#"<MPD><ContentProtection schemeIdUri="urn:mpeg:dash:mp4protection:2011"/></MPD>"#),
            audioQuality: "LOSSLESS",
            assetPresentation: "FULL"
        )
        XCTAssertThrowsError(try protectedDASH.streamInfo()) { error in
            XCTAssertEqual(error as? ProviderError, .unavailable)
        }
        let unknown = TidalPlaybackInfo(manifestMimeType: "application/json", manifest: base64("{}"))
        XCTAssertThrowsError(try unknown.streamInfo()) { error in
            XCTAssertEqual(error as? ProviderError, .unavailable)
        }
        let missingMime = TidalPlaybackInfo(manifest: base64(#"{"urls":["https://audio.example/t.flac"]}"#))
        XCTAssertThrowsError(try missingMime.streamInfo()) { error in
            XCTAssertEqual(error as? ProviderError, .unavailable)
        }
    }

    func testProviderResolveStreamRequestsPlaybackInfoAndMaps() async throws {
        let log = TidalRequestLog()
        let manifest = base64(#"{"urls":["","https://audio.example/track.flac"],"codecs":"flac","encryptionType":"NONE"}"#)
        let btsBody = jsonString([
            "manifestMimeType": "application/vnd.tidal.bts",
            "manifest": manifest,
            "audioQuality": "LOSSLESS",
            "assetPresentation": "FULL",
            "sampleRate": 44100,
            "bitDepth": 16
        ])
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: btsBody)
        }
        let provider = makeProvider(auth: makeAuth(countryCode: "GB"))
        let track = Track(id: "tidal:track:123", title: "Midnight Drive", source: .tidal)
        let stream = try await provider.resolveStream(track)
        XCTAssertEqual(stream.url.absoluteString, "https://audio.example/track.flac")
        XCTAssertEqual(stream.codec, "flac")
        XCTAssertTrue(stream.headers.isEmpty)
        XCTAssertNil(stream.expiresAt)

        let entry = try XCTUnwrap(log.last())
        XCTAssertEqual(entry.request.url?.path, "/v1/tracks/123/playbackinfopostpaywall")
        let query = queryItems(of: entry.request)
        XCTAssertEqual(query["audioquality"], "LOSSLESS")
        XCTAssertEqual(query["playbackmode"], "STREAM")
        XCTAssertEqual(query["assetpresentation"], "FULL")
        XCTAssertEqual(query["immersiveaudio"], "false")
        XCTAssertEqual(query["countryCode"], "GB")
        XCTAssertEqual(entry.request.value(forHTTPHeaderField: "Authorization"), "Bearer access-old")
        XCTAssertEqual(entry.request.value(forHTTPHeaderField: "User-Agent"), "Ryotunes/1.0.0 (iOS)")

        // DASH presentations are unavailable in pass 4.
        let dashBody = jsonString([
            "manifestMimeType": "application/dash+xml",
            "manifest": base64("<MPD><Period/></MPD>"),
            "audioQuality": "LOSSLESS",
            "assetPresentation": "FULL"
        ])
        TidalStubURLProtocol.handler = { _ in self.stub(body: dashBody) }
        await expectProviderError(.unavailable) { _ = try await provider.resolveStream(track) }

        // Preview assets are rejected.
        let previewBody = jsonString([
            "manifestMimeType": "application/vnd.tidal.bts",
            "manifest": manifest,
            "audioQuality": "LOSSLESS",
            "assetPresentation": "PREVIEW"
        ])
        TidalStubURLProtocol.handler = { _ in self.stub(body: previewBody) }
        await expectProviderError(.unavailable) { _ = try await provider.resolveStream(track) }

        await expectProviderError(.notFound) {
            _ = try await provider.resolveStream(Track(id: "tidal:album:123", title: "x", source: .tidal))
        }
    }

    func testProviderResolveStreamRequestsHiResForHiresEntitlement() async throws {
        let log = TidalRequestLog()
        let manifest = base64(#"{"urls":["https://audio.example/hires.flac"],"codecs":"flac","encryptionType":"NONE"}"#)
        let body = jsonString([
            "manifestMimeType": "application/vnd.tidal.bts",
            "manifest": manifest,
            "audioQuality": "HI_RES_LOSSLESS",
            "assetPresentation": "FULL"
        ])
        TidalStubURLProtocol.handler = { request in
            log.record(request)
            return self.stub(body: body)
        }
        let provider = makeProvider(auth: makeAuth(entitlement: "hires"))
        let track = Track(id: "tidal:track:123", title: "Hi-Res", source: .tidal)
        let stream = try await provider.resolveStream(track)
        XCTAssertEqual(stream.url.absoluteString, "https://audio.example/hires.flac")
        let query = queryItems(of: log.last()?.request)
        XCTAssertEqual(query["audioquality"], "HI_RES_LOSSLESS")
        XCTAssertEqual(query["assetpresentation"], "FULL")
        XCTAssertEqual(query["playbackmode"], "STREAM")
        XCTAssertEqual(query["immersiveaudio"], "false")

        XCTAssertEqual(TidalClient.playbackQuality(forEntitlement: "hires"), "HI_RES_LOSSLESS")
        XCTAssertEqual(TidalClient.playbackQuality(forEntitlement: "HIRES"), "HI_RES_LOSSLESS")
        XCTAssertEqual(TidalClient.playbackQuality(forEntitlement: "standard"), "LOSSLESS")
        XCTAssertEqual(TidalClient.playbackQuality(forEntitlement: ""), "LOSSLESS")
    }
}
