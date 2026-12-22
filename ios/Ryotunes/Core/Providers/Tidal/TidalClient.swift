import Foundation

// MARK: - Token endpoint errors

/// Error payload from the OAuth token endpoint (non-2xx response).
struct TidalTokenEndpointError: Error, Equatable, Sendable {
    let status: Int
    let code: String
    let description: String

    /// The refresh token itself is dead (`invalid_grant` / `access_denied`):
    /// the session must be dropped and the user asked to sign in again.
    var rejectsSession: Bool {
        let lower = code.lowercased()
        return lower == "invalid_grant" || lower == "access_denied"
    }

    /// The client id or secret was refused (`invalid_client` /
    /// `unauthorized_client`): the refresh token is kept so restoring the
    /// client works again.
    var refusesClient: Bool {
        let lower = code.lowercased()
        return lower == "invalid_client" || lower == "unauthorized_client"
    }
}

/// Result of one `POST /v1/oauth2/token` refresh attempt.
enum TidalTokenPostResult: Sendable {
    case success(TidalTokenResponse)
    case failure(TidalTokenEndpointError)
}

// MARK: - Client

/// TIDAL v1 API client.
///
/// Every API request carries `Authorization: Bearer <access_token>`,
/// `User-Agent` and `countryCode=<auth.countryCode>`. The access token is
/// refreshed single-flight when it is within the 60 s expiry margin or when a
/// 401 names a token sub-status; the rotated token is persisted before use.
/// 404 maps to `.notFound`, 429 retries with bounded backoff, and 5xx /
/// transport failures map to `.offline` without signing the account out.
/// Signed-out catalogue calls throw `.signInRequired`.
///
/// Mirrors Go `internal/provider/tidal/{tidal.go,auth.go}` (`api`,
/// `ensureFresh`, `accessTokenRejected`, `Library`, `Rate`).
actor TidalClient {

    static let defaultAPIBase = TidalAuthDefaults.apiBase
    static let defaultAuthBase = TidalAuthDefaults.authBase

    private let clientID: String
    private let clientSecret: String
    private let authProvider: @Sendable () async -> TidalAuth?
    private let onAuthRejected: @Sendable () async -> Void
    private let onPersist: @Sendable (TidalAuth) async -> Void
    private let session: URLSession
    private let apiBase: URL
    private let authBase: URL
    private let retryDelays: [TimeInterval]

    /// In-flight token refresh; shared by concurrent callers (single-flight).
    private var refreshTask: Task<TidalAuth, Error>?
    /// An access token TIDAL refused right after a refresh. Refreshing again
    /// cannot help until the token is replaced (Go `refusedFresh`).
    private var refusedFreshToken: String?

    /// - Parameters:
    ///   - clientID: OAuth device client id used for token refreshes.
    ///   - clientSecret: OAuth device client secret.
    ///   - auth: Resolves the current TIDAL auth (nil when signed out).
    ///   - onAuthRejected: Called when the refresh token is rejected
    ///     (`invalid_grant`/`access_denied`), before throwing `.signInRequired`.
    ///   - onPersist: Called with the rotated auth after a refresh, before the
    ///     new token is used.
    ///   - session: Injectable session (tests pass one backed by a
    ///     `URLProtocol` stub); defaults to an ephemeral 60 s session.
    ///   - apiBase: v1 API base (`https://api.tidal.com/v1`); overridable for
    ///     tests.
    ///   - authBase: OAuth origin (`https://auth.tidal.com`); the token
    ///     endpoint is `<authBase>/v1/oauth2/token`.
    ///   - retryDelays: Backoff schedule for 429 responses (one entry per
    ///     retry); defaults to 1 s, 2 s, 4 s.
    init(
        clientID: String = TidalAuthDefaults.clientID,
        clientSecret: String = TidalAuthDefaults.clientSecret,
        auth: @escaping @Sendable () async -> TidalAuth? = { nil },
        onAuthRejected: @escaping @Sendable () async -> Void = {},
        onPersist: @escaping @Sendable (TidalAuth) async -> Void = { _ in },
        session: URLSession? = nil,
        apiBase: URL = TidalClient.defaultAPIBase,
        authBase: URL = TidalClient.defaultAuthBase,
        retryDelays: [TimeInterval] = [1, 2, 4]
    ) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.authProvider = auth
        self.onAuthRejected = onAuthRejected
        self.onPersist = onPersist
        self.session = session ?? TidalClient.makeDefaultSession()
        self.apiBase = apiBase
        self.authBase = authBase
        self.retryDelays = retryDelays
    }

    /// Ephemeral session with a 60 s timeout.
    static func makeDefaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }

    // MARK: - Requests

    /// Authenticated GET decoded into `T`.
    func get<T: Decodable & Sendable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        let data = try await perform(method: "GET", path: path, query: query, form: nil)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ProviderError.decoding(String(describing: error))
        }
    }

    /// Authenticated GET decoded as a flexible JSON tree (`/pages/home`).
    func getJSON(_ path: String, query: [String: String] = [:]) async throws -> TidalJSONValue {
        let data = try await perform(method: "GET", path: path, query: query, form: nil)
        do {
            return try JSONDecoder().decode(TidalJSONValue.self, from: data)
        } catch {
            throw ProviderError.decoding(String(describing: error))
        }
    }

    /// Authenticated form POST (favorites `trackIds=…`).
    func postForm(_ path: String, form: [String: String]) async throws {
        _ = try await perform(method: "POST", path: path, query: [:], form: form)
    }

    /// Authenticated DELETE (unfavorite).
    func delete(_ path: String) async throws {
        _ = try await perform(method: "DELETE", path: path, query: [:], form: nil)
    }

    /// `GET /tracks/{id}/playbackinfopostpaywall` with the pass-4 query:
    /// `audioquality` is `HI_RES_LOSSLESS` when the signed-in auth carries
    /// the `hires` entitlement and `LOSSLESS` otherwise (Go `qualityFor` with
    /// the entitlement ceiling); the rest is
    /// `playbackmode=STREAM&assetpresentation=FULL&immersiveaudio=false`
    /// (`countryCode` is added by the request loop).
    ///
    /// A 401 that is not a token sub-status (e.g. 4005 "Asset is not ready
    /// for playback") maps to `.unavailable` so the queue skips the track
    /// instead of pausing on an error; token sub-status 401s still refresh
    /// and retry inside `perform`.
    func playbackInfo(trackID: UInt64) async throws -> TidalPlaybackInfo {
        let auth = try await validAuth()
        let query = [
            "audioquality": Self.playbackQuality(forEntitlement: auth.entitlement),
            "playbackmode": "STREAM",
            "assetpresentation": "FULL",
            "immersiveaudio": "false"
        ]
        do {
            return try await get("/tracks/\(trackID)/playbackinfopostpaywall", query: query)
        } catch let error as ProviderError where error == .http(401) {
            throw ProviderError.unavailable
        }
    }

    /// `audioquality` requested for an entitlement (Go `ceilingForEntitlement`
    /// + `qualityFor` with an automatic request): `hires` asks for
    /// `HI_RES_LOSSLESS`, every other entitlement for `LOSSLESS`.
    static func playbackQuality(forEntitlement entitlement: String) -> String {
        entitlement.caseInsensitiveCompare("hires") == .orderedSame ? "HI_RES_LOSSLESS" : "LOSSLESS"
    }

    /// Whether a reusable auth is available (used by `home()` to decide
    /// between `[]` and the signed-in shelves before any network work).
    func hasReusableAuth() async -> Bool {
        guard let current = await authProvider() else { return false }
        return current.isReusable
    }

    // MARK: - Library and rating

    /// The signed-in user's favorites and playlists, all pages (`limit=100`):
    /// `/users/{uid}/favorites/tracks` (required — its failure fails the
    /// snapshot), then `/favorites/albums`, `/favorites/artists` (each
    /// `{created, item}` envelopes) and `/users/{uid}/playlists` (plain
    /// items), each best-effort: a failing optional section degrades to an
    /// empty list so it never discards the likes that did load. In particular
    /// `/favorites/artists` is not called by Go and must not fail the page.
    func library() async throws -> LibrarySnapshot {
        let auth = try await validAuth()
        let uid = auth.userID
        let trackFavorites: [TidalFavorite<TidalTrack>] = try await collectPages("/users/\(uid)/favorites/tracks")
        let albumFavorites: [TidalFavorite<TidalAlbum>] = await bestEffortPages("/users/\(uid)/favorites/albums")
        let artistFavorites: [TidalFavorite<TidalArtist>] = await bestEffortPages("/users/\(uid)/favorites/artists")
        let playlists: [TidalPlaylist] = await bestEffortPages("/users/\(uid)/playlists")
        return LibrarySnapshot(
            likedTracks: trackFavorites.map { $0.item.toTrack() },
            playlists: playlists.map { $0.toBrowseItem() },
            albums: albumFavorites.map { $0.item.toBrowseItem() },
            artists: artistFavorites.map { $0.item.toBrowseItem() }
        )
    }

    /// Collects every page of an optional library section; any failure
    /// (HTTP, transport, decode) degrades to an empty list.
    private func bestEffortPages<Item: Decodable & Sendable>(_ path: String) async -> [Item] {
        do {
            return try await collectPages(path)
        } catch {
            return []
        }
    }

    /// `.liked` POSTs `trackIds=<id>` to `/users/{uid}/favorites/tracks`,
    /// `.none` DELETEs `/users/{uid}/favorites/tracks/<id>`; `.disliked` is
    /// unsupported (TIDAL has no dislike API). Requires a reusable auth.
    func rate(trackID: String, rating: Rating) async throws {
        let auth = try await validAuth()
        switch rating {
        case .disliked:
            throw ProviderError.unsupported
        case .liked:
            try await postForm("/users/\(auth.userID)/favorites/tracks", form: ["trackIds": trackID])
        case .none:
            try await delete("/users/\(auth.userID)/favorites/tracks/\(trackID)")
        }
    }

    /// Walks a `{items, totalNumberOfItems}` endpoint in batches of 100 until
    /// a short page or the reported total is reached (Go `collectPages`).
    private func collectPages<Item: Decodable & Sendable>(_ path: String) async throws -> [Item] {
        let batch = 100
        var out: [Item] = []
        while true {
            let page: TidalPage<Item> = try await get(
                path,
                query: ["limit": String(batch), "offset": String(out.count)]
            )
            out.append(contentsOf: page.items)
            if page.items.count < batch || (page.totalNumberOfItems.map { out.count >= $0 } ?? false) {
                return out
            }
        }
    }

    // MARK: - Core request loop

    private func perform(
        method: String,
        path: String,
        query: [String: String],
        form: [String: String]?
    ) async throws -> Data {
        var didRefreshAfter401 = false
        var rateLimitAttempt = 0

        while true {
            let auth = try await validAuth()
            let url = TidalURL.apiURL(base: apiBase, path: path, query: query, countryCode: auth.countryCode)
            let (data, http) = try await send(method: method, url: url, accessToken: auth.accessToken, form: form)
            let status = http.statusCode

            switch status {
            case 200..<300:
                return data

            case 401:
                let subStatus = Self.subStatus(from: data)
                guard Self.isTokenSubStatus(subStatus) else {
                    // e.g. 4005 "Asset is not ready for playback": a refresh
                    // cannot fix this 401.
                    throw ProviderError.http(status)
                }
                if !didRefreshAfter401, refusedFreshToken != auth.accessToken {
                    didRefreshAfter401 = true
                    // Another request may already have replaced the refused
                    // token; retry with that one instead of refreshing again.
                    if let latest = await authProvider(), latest.isReusable,
                       latest.accessToken != auth.accessToken, !latest.isExpired {
                        continue
                    }
                    // Throws `.signInRequired` (with onAuthRejected) when the
                    // refresh token is dead, `.offline` on transient failures.
                    _ = try await validAuth(forceRefresh: true)
                    continue
                }
                if didRefreshAfter401 {
                    // The freshly refreshed token was refused too: keep the
                    // session and stop refreshing on every call until the
                    // token is replaced (Go `refusedFresh`).
                    refusedFreshToken = auth.accessToken
                }
                throw ProviderError.http(401)

            case 404:
                throw ProviderError.notFound

            case 429:
                guard rateLimitAttempt < retryDelays.count else {
                    throw ProviderError.http(429)
                }
                let fallback = retryDelays[rateLimitAttempt]
                let delay = Self.retryDelay(
                    retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After"),
                    fallback: fallback
                )
                rateLimitAttempt += 1
                try await sleepForRetry(delay)
                continue

            case 500..<600:
                throw ProviderError.offline

            default:
                throw ProviderError.http(status)
            }
        }
    }

    /// Returns a usable auth, refreshing single-flight when the access token
    /// is empty or within the 60 s expiry margin, or when `forceRefresh` is
    /// set (after a token-sub-status 401).
    private func validAuth(forceRefresh: Bool = false) async throws -> TidalAuth {
        guard let current = await authProvider(), current.isReusable else {
            throw ProviderError.signInRequired
        }
        if !forceRefresh, !current.accessToken.isEmpty, !current.isExpired {
            return current
        }
        if let existing = refreshTask {
            return try await existing.value
        }
        let task = Task { try await self.performRefresh(prior: current) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    /// Exchanges the refresh token for a new access token and persists the
    /// rotated auth before it is returned (Go `ensureFresh`).
    private func performRefresh(prior: TidalAuth) async throws -> TidalAuth {
        guard let refreshToken = prior.refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !refreshToken.isEmpty else {
            throw ProviderError.signInRequired
        }
        let form: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "scope": TidalAuthDefaults.scope,
            "client_id": clientID,
            "client_secret": clientSecret
        ]
        let result = try await postToken(form: form)
        switch result {
        case .failure(let error):
            if error.rejectsSession {
                await onAuthRejected()
                throw ProviderError.signInRequired
            }
            if error.refusesClient {
                throw ProviderError.http(error.status)
            }
            if (500..<600).contains(error.status) {
                throw ProviderError.offline
            }
            throw ProviderError.http(error.status)
        case .success(let token):
            let rotated = TidalAuthController.adoptToken(
                token,
                entitlement: prior.entitlement,
                prior: prior
            )
            guard rotated.isReusable,
                  !rotated.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ProviderError.decoding("TIDAL returned an incomplete refreshed session")
            }
            await onPersist(rotated)
            return rotated
        }
    }

    private func postToken(form: [String: String]) async throws -> TidalTokenPostResult {
        var request = URLRequest(url: TidalURL.endpoint(base: authBase, path: TidalAuthDefaults.tokenPath))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(TidalAuthDefaults.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(TidalURL.formEncode(form).utf8)

        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw ProviderError.offline
        }
        let data = result.0
        let response = result.1
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.offline
        }
        if (200..<300).contains(http.statusCode) {
            do {
                return .success(try JSONDecoder().decode(TidalTokenResponse.self, from: data))
            } catch {
                throw ProviderError.decoding(String(describing: error))
            }
        }
        let payload = Self.tokenErrorPayload(from: data)
        return .failure(TidalTokenEndpointError(
            status: http.statusCode,
            code: payload.code,
            description: payload.description
        ))
    }

    /// Parses `{error, error_description}` from a token endpoint error body;
    /// non-JSON bodies become the description (Go `postForm`).
    static func tokenErrorPayload(from data: Data) -> (code: String, description: String) {
        let raw = String(data: data, encoding: .utf8) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let code = object["error"] as? String ?? ""
            let description = object["error_description"] as? String ?? trimmed
            return (code, description)
        }
        return ("", trimmed)
    }

    private func send(
        method: String,
        url: URL,
        accessToken: String,
        form: [String: String]?
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(TidalAuthDefaults.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let form {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(TidalURL.formEncode(form).utf8)
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.offline
            }
            return (data, http)
        } catch let error as ProviderError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw ProviderError.offline
        }
    }

    // MARK: - 401 sub-status (pure, unit-tested)

    /// Reads `subStatus` from a 401 body; `nil` when the body is not JSON or
    /// carries no sub-status (Go treats that as a token rejection).
    static func subStatus(from data: Data) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raw = object["subStatus"] else {
            return nil
        }
        if let number = raw as? NSNumber {
            return number.stringValue
        }
        if let string = raw as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    /// Sub-statuses a token refresh can fix (Go `accessTokenRejected`); a
    /// missing sub-status counts as a token rejection.
    static func isTokenSubStatus(_ subStatus: String?) -> Bool {
        guard let subStatus else { return true }
        switch subStatus {
        case "11001", "11002", "11003", "11101", "6001":
            return true
        default:
            return false
        }
    }

    // MARK: - Retry helpers

    /// Caps a `Retry-After` header (delta seconds) or fallback delay so a
    /// hostile header cannot stall the caller for minutes.
    static func retryDelay(retryAfterHeader: String?, fallback: TimeInterval) -> TimeInterval {
        let maximum: TimeInterval = 30
        if let raw = retryAfterHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let seconds = TimeInterval(raw) {
            return min(max(0, seconds), maximum)
        }
        return min(max(0, fallback), maximum)
    }

    private func sleepForRetry(_ delay: TimeInterval) async throws {
        guard delay > 0 else { return }
        do {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        } catch {
            // Task.sleep only throws when the calling task was cancelled:
            // propagate cancellation, do not report it as being offline.
            throw CancellationError()
        }
    }
}
