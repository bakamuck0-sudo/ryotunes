import Foundation

/// SoundCloud api-v2 client.
///
/// Wraps an ephemeral `URLSession` configured with a Chrome user agent and a
/// 60 s timeout. Every request carries a `client_id` (the signed-in auth's
/// client id when valid, otherwise the discovered public id); 401/403 on a
/// request that carried an `Authorization: OAuth` token reports the rejection
/// and throws `.signInRequired`, while guest 401/403 invalidates the public id
/// and retries once. 404 maps to `.notFound`, 429 retries with bounded
/// backoff, and 5xx/transport failures map to `.offline`.
///
/// Mirrors Go `internal/provider/soundcloud/soundcloud.go` (`getAbsolute`,
/// `write`, `Resolve`, `chooseTranscoding`, `Library`, `Rate`).
actor SoundCloudClient {

    static let defaultAPIBase = URL(string: "https://api-v2.soundcloud.com")!
    static let userAgent = SoundCloudClientID.userAgent
    /// Maximum pages followed through `next_href` when collecting likes or
    /// playlists (`library()` / `likes()`).
    static let libraryPageCap = 10

    private let clientID: SoundCloudClientID
    private let session: URLSession
    private let apiBase: URL
    private let retryDelays: [TimeInterval]
    private let auth: (@Sendable () async -> SoundCloudAuth?)?
    private let onAuthRejected: (@Sendable () async -> Void)?
    /// Optional browser-context write transport (hidden `WKWebView` fetch).
    /// `rate` tries it first for likes/unlikes and falls back to the
    /// URLSession `write` path when it returns nil.
    private let webAction: (@Sendable (_ method: String, _ url: URL, _ token: String) async -> Int?)?

    /// - Parameters:
    ///   - clientID: Shared public client-id provider.
    ///   - session: Injectable session (tests pass one backed by a
    ///     `URLProtocol` stub); defaults to an ephemeral session.
    ///   - apiBase: api-v2 origin; overridable for tests.
    ///   - retryDelays: Backoff schedule for 429 responses. One entry per
    ///     retry; defaults to 1 s, 2 s, 4 s.
    ///   - auth: Resolves the current SoundCloud authorization (nil when
    ///     signed out). Defaults to nil (guest-only client).
    ///   - onAuthRejected: Called before throwing `.signInRequired` when a
    ///     request that carried a token gets 401/403. Defaults to nil.
    ///   - webAction: Optional browser-context transport for `rate` writes
    ///     (runs the PUT/DELETE as a page-context `fetch` inside a hidden
    ///     `WKWebView`, carrying the DataDome/session cookies). Called with
    ///     `(method, url, token)`; returns the HTTP status or nil to fall
    ///     back to the URLSession write. Defaults to nil.
    init(
        clientID: SoundCloudClientID,
        session: URLSession? = nil,
        apiBase: URL = SoundCloudClient.defaultAPIBase,
        retryDelays: [TimeInterval] = [1, 2, 4],
        auth: (@Sendable () async -> SoundCloudAuth?)? = nil,
        onAuthRejected: (@Sendable () async -> Void)? = nil,
        webAction: (@Sendable (_ method: String, _ url: URL, _ token: String) async -> Int?)? = nil
    ) {
        self.clientID = clientID
        self.session = session ?? SoundCloudClient.makeDefaultSession()
        self.apiBase = apiBase
        self.retryDelays = retryDelays
        self.auth = auth
        self.onAuthRejected = onAuthRejected
        self.webAction = webAction
    }

    /// Ephemeral session with a 60 s timeout.
    static func makeDefaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }

    // MARK: - Requests

    /// GETs a path relative to the api-v2 origin (or an absolute `http(s)` URL)
    /// with the `client_id` query parameter added, and decodes the JSON body.
    ///
    /// When `personal` is true the request requires a valid authorization and
    /// throws `.signInRequired` without hitting the network when signed out.
    /// Public requests carry `Authorization: OAuth <token>` only while a valid
    /// (unexpired) authorization exists; an expired token is omitted.
    func get<T: Decodable>(_ path: String, query: [String: String] = [:], personal: Bool = false) async throws -> T {
        guard let base = resolveBase(path) else {
            throw ProviderError.decoding("Invalid SoundCloud URL: \(path)")
        }
        let data = try await perform(url: base, query: query, personal: personal)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ProviderError.decoding(String(describing: error))
        }
    }

    /// Resolves a fresh HLS stream for a numeric SoundCloud track id.
    ///
    /// `GET /tracks/{id}` → pick a playable HLS transcoding → GET the
    /// transcoding URL with `client_id` and `track_authorization` → decode
    /// `{ "url": ... }`. Both requests carry `Authorization: OAuth <token>`
    /// when a valid authorization exists (Go does the same; signed-in accounts
    /// get `hq` transcodings). Codec is `"aac"` for mp4/AAC transcodings and
    /// `"mp3"` for mpeg ones.
    func resolveStream(trackID: Int64) async throws -> StreamInfo {
        let track: SCTrack = try await get("/tracks/\(trackID)")
        guard let chosen = Self.chooseTranscoding(track.transcodings) else {
            throw ProviderError.unavailable
        }
        var query: [String: String] = [:]
        if let authorization = track.trackAuthorization, !authorization.isEmpty {
            query["track_authorization"] = authorization
        }
        let resolved: SCResolvedStream = try await get(chosen.url, query: query)
        guard let url = URL(string: resolved.url), !resolved.url.isEmpty else {
            throw ProviderError.decoding("SoundCloud returned an invalid stream URL")
        }
        // SoundCloud's resolved HLS URLs are tied to the guest session's user
        // agent (the Go client sets it on the resolved stream request too), so
        // carry it as a header for AVURLAsset.
        return StreamInfo(
            url: url,
            headers: ["User-Agent": SoundCloudClient.userAgent],
            codec: Self.codec(for: chosen),
            expiresAt: nil
        )
    }

    // MARK: - Account (pass 3)

    /// The signed-in user's numeric id as a string: from the stored auth when
    /// present, otherwise `GET /me`.
    func meID() async throws -> String {
        if let current = await currentValidAuth(), !current.userID.isEmpty {
            return current.userID
        }
        let me: SCUser = try await get("/me", personal: true)
        guard me.id > 0 else {
            throw ProviderError.decoding("SoundCloud /me returned no user id")
        }
        return String(me.id)
    }

    /// Likes (`.liked`), unlikes (`.none`) or rejects `.disliked` (SoundCloud
    /// has no dislike API; mirrors Go `Rate`).
    ///
    /// - Parameters:
    ///   - trackID: Numeric SoundCloud track id (the provider strips the
    ///     `sc:track:` prefix).
    ///   - rating: Desired rating.
    func rate(trackID: String, rating: Rating) async throws {
        guard let current = await currentValidAuth() else {
            throw ProviderError.signInRequired
        }
        guard rating != .disliked else {
            throw ProviderError.unsupported
        }
        let method: String
        switch rating {
        case .liked:
            method = "PUT"
        case .none:
            method = "DELETE"
        case .disliked:
            throw ProviderError.unsupported
        }
        let me = try await meID()
        let path = "/users/\(me)/track_likes/\(trackID)"
        // Likes/unlikes go through the injected browser-context transport
        // first: SoundCloud's write endpoints are behind DataDome, which
        // rejects plain URLSession requests with 403. When the transport is
        // absent or fails to produce a status (nil), fall back to the
        // URLSession write below.
        if webAction != nil {
            let handled = try await performWebAction(method: method, path: path, current: current)
            if handled {
                return
            }
        }
        try await write(method: method, path: path)
    }

    /// Runs a like/unlike write through `webAction` (the hidden-`WKWebView`
    /// fetch). Returns `true` when the request succeeded; throws the mapped
    /// `ProviderError` for a non-2xx status; returns `false` when no transport
    /// is configured or it produced no status, so the caller falls back to
    /// `write`.
    private func performWebAction(
        method: String,
        path: String,
        current: SoundCloudAuth
    ) async throws -> Bool {
        guard let webAction else { return false }
        guard let base = resolveBase(path) else {
            throw ProviderError.decoding("Invalid SoundCloud URL: \(path)")
        }
        let requestClientID: String
        if SoundCloudClientID.isValidClientID(current.clientID) {
            requestClientID = current.clientID
        } else {
            requestClientID = await clientID.clientID() ?? SoundCloudClientID.fallbackClientID
        }
        let url = Self.buildURL(base: base, query: [:], clientID: requestClientID)
        guard let status = await webAction(method, url, current.accessToken) else {
            return false
        }
        switch status {
        case 200..<300:
            return true
        case 401, 403:
            // Same rule as the URLSession write: confirm the session with
            // `GET /me` before clearing it, so a refused like cannot log the
            // user out on its own.
            if await sessionStillValid(current) {
                throw ProviderError.http(status)
            }
            await onAuthRejected?()
            throw ProviderError.signInRequired
        case 404:
            throw ProviderError.notFound
        default:
            throw ProviderError.http(status)
        }
    }

    /// Liked tracks from `GET /users/{me}/likes?limit=<limit>`, following
    /// `next_href` for at most `libraryPageCap` pages.
    func likes(limit: Int = 50) async throws -> [Track] {
        let me = try await meID()
        let tracks: [Track] = try await collectPages(
            firstPath: "/users/\(me)/likes",
            firstQuery: ["limit": String(max(1, limit))],
            maxPages: Self.libraryPageCap,
            nextHref: { (page: SCLibraryLikes) -> String? in page.nextHref },
            elements: { (page: SCLibraryLikes) -> [Track] in page.tracks.map { $0.toTrack() } }
        )
        return tracks
    }

    /// The signed-in user's library: likes (envelope `{track: …}` or bare
    /// tracks) plus playlists split by `is_album` into albums/playlists.
    /// Requires a valid authorization (throws `.signInRequired` otherwise).
    /// Followed artists are not fetched (the iOS snapshot leaves `artists`
    /// empty, per the pass-3 contract).
    func library() async throws -> LibrarySnapshot {
        let me = try await meID()
        let likedTracks: [Track] = try await collectPages(
            firstPath: "/users/\(me)/likes",
            firstQuery: ["limit": "50"],
            maxPages: Self.libraryPageCap,
            nextHref: { (page: SCLibraryLikes) -> String? in page.nextHref },
            elements: { (page: SCLibraryLikes) -> [Track] in page.tracks.map { $0.toTrack() } }
        )
        let lists: [SCPlaylist] = try await collectPages(
            firstPath: "/users/\(me)/playlists",
            firstQuery: ["limit": "50"],
            maxPages: Self.libraryPageCap,
            nextHref: { (page: SCCollection<SCPlaylist>) -> String? in page.nextHref },
            elements: { (page: SCCollection<SCPlaylist>) -> [SCPlaylist] in page.collection }
        )
        var albums: [BrowseItem] = []
        var playlists: [BrowseItem] = []
        for playlist in lists {
            if playlist.isAlbum {
                albums.append(playlist.toBrowseItem())
            } else {
                playlists.append(playlist.toBrowseItem())
            }
        }
        return LibrarySnapshot(
            likedTracks: likedTracks,
            playlists: playlists,
            albums: albums,
            artists: []
        )
    }

    /// Walks a `{collection, next_href}` endpoint up to `maxPages` pages.
    private func collectPages<Page: Decodable, Element>(
        firstPath: String,
        firstQuery: [String: String],
        maxPages: Int,
        nextHref: (Page) -> String?,
        elements: (Page) -> [Element]
    ) async throws -> [Element] {
        var result: [Element] = []
        var next: String?
        var pageIndex = 0
        while pageIndex < maxPages {
            let page: Page
            if pageIndex == 0 {
                page = try await get(firstPath, query: firstQuery, personal: true)
            } else {
                guard let href = next else { break }
                page = try await get(href, personal: true)
            }
            pageIndex += 1
            result.append(contentsOf: elements(page))
            if let candidate = nextHref(page)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !candidate.isEmpty {
                next = candidate
            } else {
                next = nil
            }
            if next == nil { break }
        }
        return result
    }

    // MARK: - Core request loop

    private func resolveBase(_ path: String) -> URL? {
        if let absolute = URL(string: path), let scheme = absolute.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return absolute
        }
        let normalized = path.hasPrefix("/") ? path : "/" + path
        return URL(string: normalized, relativeTo: apiBase)?.absoluteURL
    }

    /// The stored auth when it is still valid (expiry margin applied).
    private func currentValidAuth() async -> SoundCloudAuth? {
        guard let current = await auth?(), current.isValid() else { return nil }
        return current
    }

    /// Confirms the stored session is still accepted by SoundCloud before a
    /// 401/403 on another request is allowed to clear it: `GET /me` with the
    /// same token. Returns true when the token still works (2xx or an
    /// inconclusive transport failure) and false only when `/me` itself
    /// refuses it (401/403).
    private func sessionStillValid(_ auth: SoundCloudAuth) async -> Bool {
        guard let base = resolveBase("/me") else { return true }
        let requestClientID: String
        if SoundCloudClientID.isValidClientID(auth.clientID) {
            requestClientID = auth.clientID
        } else {
            requestClientID = await clientID.clientID() ?? SoundCloudClientID.fallbackClientID
        }
        let url = Self.buildURL(base: base, query: [:], clientID: requestClientID)
        guard let (_, http) = try? await send(method: "GET", url: url, authorization: auth.accessToken) else {
            return true
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            return false
        }
        return true
    }

    private func perform(url baseURL: URL, query: [String: String], personal: Bool = false) async throws -> Data {
        var discoveredClientID: String?
        var didRetryClientID = false
        var retryAttempt = 0

        while true {
            let validAuth = await currentValidAuth()
            if personal, validAuth == nil {
                throw ProviderError.signInRequired
            }
            let token = validAuth?.accessToken
            let requestClientID: String
            if !didRetryClientID, let validAuth, SoundCloudClientID.isValidClientID(validAuth.clientID) {
                // Signed-in requests use the auth's own client id (Go sets
                // p.clientID = auth.ClientID); no public scrape needed. After a
                // public 401/403 retry we fall back to the rediscovered id.
                requestClientID = validAuth.clientID
            } else {
                if discoveredClientID == nil {
                    discoveredClientID = await clientID.clientID()
                }
                requestClientID = discoveredClientID ?? SoundCloudClientID.fallbackClientID
            }
            let url = Self.buildURL(base: baseURL, query: query, clientID: requestClientID)
            let (data, http) = try await send(method: "GET", url: url, authorization: token)
            let status = http.statusCode

            switch status {
            case 200..<300:
                return data
            case 401, 403:
                if personal {
                    // A personal request that carried a token was refused.
                    // Confirm with `GET /me` before clearing the session: one
                    // refused call (e.g. a like the API rejects) must not log
                    // the user out; only a refused `/me` ends the session.
                    if let validAuth, token != nil {
                        let isMe = baseURL.path.hasSuffix("/me")
                        let stillValid: Bool
                        if isMe {
                            stillValid = false
                        } else {
                            stillValid = await sessionStillValid(validAuth)
                        }
                        if !stillValid {
                            await onAuthRejected?()
                            throw ProviderError.signInRequired
                        }
                        throw ProviderError.http(status)
                    }
                    throw ProviderError.http(status)
                }
                // Public requests: a 401/403 says nothing definitive about the
                // session (Go only expires auth on personal requests). Retry
                // once with a rediscovered client id; never clear auth here.
                if !didRetryClientID {
                    didRetryClientID = true
                    discoveredClientID = nil
                    await clientID.invalidate()
                    continue
                }
                throw ProviderError.http(status)
            case 404:
                throw ProviderError.notFound
            case 429:
                guard retryAttempt < retryDelays.count else {
                    throw ProviderError.http(429)
                }
                let fallback = retryDelays[retryAttempt]
                let delay = Self.retryDelay(
                    retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After"),
                    fallback: fallback
                )
                retryAttempt += 1
                try await sleepForRetry(delay)
                continue
            case 500..<600:
                throw ProviderError.offline
            default:
                throw ProviderError.http(status)
            }
        }
    }

    /// Authenticated write (PUT/DELETE) for `rate`: requires a valid auth and
    /// maps 401/403 to `onAuthRejected()` + `.signInRequired`.
    private func write(method: String, path: String) async throws {
        guard let base = resolveBase(path) else {
            throw ProviderError.decoding("Invalid SoundCloud URL: \(path)")
        }
        var discoveredClientID: String?
        var retryAttempt = 0

        while true {
            guard let current = await currentValidAuth() else {
                throw ProviderError.signInRequired
            }
            let requestClientID: String
            if SoundCloudClientID.isValidClientID(current.clientID) {
                requestClientID = current.clientID
            } else {
                if discoveredClientID == nil {
                    discoveredClientID = await clientID.clientID()
                }
                requestClientID = discoveredClientID ?? SoundCloudClientID.fallbackClientID
            }
            let url = Self.buildURL(base: base, query: [:], clientID: requestClientID)
            let (_, http) = try await send(method: method, url: url, authorization: current.accessToken)
            let status = http.statusCode

            switch status {
            case 200..<300:
                return
            case 401, 403:
                // Confirm the session with `GET /me` before clearing it: a
                // refused like/write must not log the user out on its own.
                if await sessionStillValid(current) {
                    throw ProviderError.http(status)
                }
                await onAuthRejected?()
                throw ProviderError.signInRequired
            case 404:
                throw ProviderError.notFound
            case 429:
                guard retryAttempt < retryDelays.count else {
                    throw ProviderError.http(429)
                }
                let fallback = retryDelays[retryAttempt]
                let delay = Self.retryDelay(
                    retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After"),
                    fallback: fallback
                )
                retryAttempt += 1
                try await sleepForRetry(delay)
                continue
            case 500..<600:
                throw ProviderError.offline
            default:
                throw ProviderError.http(status)
            }
        }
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

    private func send(method: String, url: URL, authorization: String?) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let authorization {
            request.setValue("OAuth \(authorization)", forHTTPHeaderField: "Authorization")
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
            // URLError (offline, timeout, DNS, ...) and anything else from the
            // transport: treat as unreachable.
            throw ProviderError.offline
        }
    }

    // MARK: - URL building

    /// Adds `query` and `client_id` to `base`, preserving any existing query
    /// parameters (transcoding URLs may already carry `secret_token`, ...).
    /// Query values are strictly percent-encoded so base64 tokens containing
    /// `+`, `/` or `=` survive the round trip.
    static func buildURL(base: URL, query: [String: String], clientID: String) -> URL {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return base
        }
        var replaced = Set(query.keys)
        replaced.insert("client_id")

        var items: [(String, String)] = []
        for existing in components.queryItems ?? [] where !replaced.contains(existing.name) {
            items.append((existing.name, existing.value ?? ""))
        }
        for key in query.keys.sorted() {
            if let value = query[key] {
                items.append((key, value))
            }
        }
        items.append(("client_id", clientID))

        components.percentEncodedQuery = items
            .map { "\(percentEncodeQuery($0.0))=\(percentEncodeQuery($0.1))" }
            .joined(separator: "&")
        return components.url ?? base
    }

    /// RFC 3986 unreserved characters only (`A-Z a-z 0-9 - . _ ~`); everything
    /// else is UTF-8 percent-encoded.
    static func percentEncodeQuery(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Caps a `Retry-After` header (delta seconds) or fallback delay to a
    /// sane bound so a hostile header cannot stall the queue for minutes.
    static func retryDelay(retryAfterHeader: String?, fallback: TimeInterval) -> TimeInterval {
        let maximum: TimeInterval = 30
        if let raw = retryAfterHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let seconds = TimeInterval(raw) {
            return min(max(0, seconds), maximum)
        }
        return min(max(0, fallback), maximum)
    }

    // MARK: - Transcoding selection (pure, unit-tested)

    /// Picks a playable HLS transcoding:
    /// - only `format.protocol == "hls"` (this rejects `progressive`,
    ///   `cbc-encrypted-hls` and `ctr-encrypted-hls`);
    /// - prefers mime containing `mp4` (AAC) over `mpeg` (MP3);
    /// - among matching mime types prefers quality `hq` over `sq` (then the
    ///   first remaining entry, e.g. when `quality` is absent).
    ///
    /// Returns `nil` when no playable transcoding exists (caller throws
    /// `.unavailable`).
    static func chooseTranscoding(_ transcodings: [SCTranscoding]) -> SCTranscoding? {
        let hls = transcodings.filter {
            $0.format.protocolName.lowercased() == "hls" && !$0.url.isEmpty
        }
        for fragment in ["mp4", "mpeg"] {
            let matching = hls.filter { $0.format.mimeType.lowercased().contains(fragment) }
            if let chosen = preferredQuality(in: matching) {
                return chosen
            }
        }
        return nil
    }

    private static func preferredQuality(in transcodings: [SCTranscoding]) -> SCTranscoding? {
        for quality in ["hq", "sq"] {
            if let match = transcodings.first(where: { ($0.quality ?? "").lowercased() == quality }) {
                return match
            }
        }
        return transcodings.first
    }

    /// `"mp3"` for mpeg transcodings, `"aac"` otherwise (mp4).
    static func codec(for transcoding: SCTranscoding) -> String {
        transcoding.format.mimeType.lowercased().contains("mpeg") ? "mp3" : "aac"
    }
}
