import Foundation

// MARK: - InnerTube client identities

/// One InnerTube client identity (mirrors the `clients` table in Go
/// `internal/provider/youtube/clients.go`). `webRemix` is used for browse,
/// search, next and track metadata; `streamClients` is the player chain.
struct YTClientConfig: Sendable, Equatable {
    let key: String
    let name: String
    let version: String
    /// `X-YouTube-Client-Name` header value (numeric id).
    let id: String
    let userAgent: String
    let osName: String?
    let osVersion: String?
    let deviceMake: String?
    let deviceModel: String?
    let androidSDKVersion: String?
    let buildID: String?
    let cronetVersion: String?
    let packageName: String?
    let friendlyName: String?
    let loginRequired: Bool
    /// Whether InnerTube accepts a browser session for this client (Go
    /// `clientConfig.loginSupported`): only WEB_REMIX here. Player clients
    /// (VISIONOS / ANDROID_VR_*) never carry session headers.
    let loginSupported: Bool
    let signature: Bool

    init(
        key: String,
        name: String,
        version: String,
        id: String,
        userAgent: String,
        osName: String? = nil,
        osVersion: String? = nil,
        deviceMake: String? = nil,
        deviceModel: String? = nil,
        androidSDKVersion: String? = nil,
        buildID: String? = nil,
        cronetVersion: String? = nil,
        packageName: String? = nil,
        friendlyName: String? = nil,
        loginRequired: Bool = false,
        loginSupported: Bool = false,
        signature: Bool = false
    ) {
        self.key = key
        self.name = name
        self.version = version
        self.id = id
        self.userAgent = userAgent
        self.osName = osName
        self.osVersion = osVersion
        self.deviceMake = deviceMake
        self.deviceModel = deviceModel
        self.androidSDKVersion = androidSDKVersion
        self.buildID = buildID
        self.cronetVersion = cronetVersion
        self.packageName = packageName
        self.friendlyName = friendlyName
        self.loginRequired = loginRequired
        self.loginSupported = loginSupported
        self.signature = signature
    }

    /// Builds the `context` object of an InnerTube request body
    /// (mirrors `clientConfig.context` in Go `clients.go`).
    func context(visitorData: String?) -> [String: Any] {
        var client: [String: Any] = [
            "clientName": name,
            "clientVersion": version,
            "gl": "US",
            "hl": "en"
        ]
        if let visitorData = visitorData, !visitorData.isEmpty { client["visitorData"] = visitorData }
        if let osName = osName { client["osName"] = osName }
        if let osVersion = osVersion { client["osVersion"] = osVersion }
        if let deviceMake = deviceMake { client["deviceMake"] = deviceMake }
        if let deviceModel = deviceModel { client["deviceModel"] = deviceModel }
        if let androidSDKVersion = androidSDKVersion { client["androidSdkVersion"] = androidSDKVersion }
        if let buildID = buildID { client["buildId"] = buildID }
        if let cronetVersion = cronetVersion { client["cronetVersion"] = cronetVersion }
        if let packageName = packageName { client["packageName"] = packageName }
        if let friendlyName = friendlyName { client["friendlyName"] = friendlyName }
        let request: [String: Any] = [
            "internalExperimentFlags": [Any](),
            "useSsl": true
        ]
        let user: [String: Any] = ["lockedSafetyMode": false]
        return [
            "client": client,
            "request": request,
            "user": user
        ]
    }
}

extension YTClientConfig {
    /// WEB_REMIX browser client for browse / search / next / metadata.
    static let webRemix = YTClientConfig(
        key: "WEB_REMIX",
        name: "WEB_REMIX",
        version: "1.20260213.01.00",
        id: "67",
        userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0",
        loginSupported: true,
        signature: true
    )

    static let visionOS = YTClientConfig(
        key: "VISIONOS",
        name: "VISIONOS",
        version: "0.1",
        id: "101",
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
        osName: "visionOS",
        osVersion: "1.3.21O771",
        deviceMake: "Apple",
        deviceModel: "RealityDevice14,1",
        friendlyName: "visionOS",
        signature: true
    )

    static let androidVR165 = YTClientConfig(
        key: "ANDROID_VR_1_65_10",
        name: "ANDROID_VR",
        version: "1.65.10",
        id: "28",
        userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
        osName: "Android",
        osVersion: "12L",
        deviceMake: "Oculus",
        deviceModel: "Quest 3",
        androidSDKVersion: "32",
        friendlyName: "Android VR 1.65"
    )

    static let androidVR143 = YTClientConfig(
        key: "ANDROID_VR_1_43_32",
        name: "ANDROID_VR",
        version: "1.43.32",
        id: "28",
        userAgent: "com.google.android.apps.youtube.vr.oculus/1.43.32 (Linux; U; Android 12; en_US; Quest 3; Build/SQ3A.220605.009.A1; Cronet/107.0.5284.2)",
        osName: "Android",
        osVersion: "12",
        deviceMake: "Oculus",
        deviceModel: "Quest 3",
        androidSDKVersion: "32",
        buildID: "SQ3A.220605.009.A1",
        cronetVersion: "107.0.5284.2",
        packageName: "com.google.android.apps.youtube.vr.oculus",
        friendlyName: "Android VR 1.43"
    )

    /// IOS_MUSIC client used for timed lyrics browse (Go `clients.go`
    /// IOS_MUSIC): mobile client, no login support, no signature deciphering.
    static let iosMusic = YTClientConfig(
        key: "IOS_MUSIC",
        name: "IOS_MUSIC",
        version: "7.01.05",
        id: "26",
        userAgent: "com.google.ios.youtubemusic/7.01.05 (iPhone16,2; U; CPU iOS 18_2 like Mac OS X;)",
        osName: "iOS",
        osVersion: "18.2.22C152",
        deviceMake: "Apple",
        deviceModel: "iPhone16,2",
        friendlyName: "iOS Music",
        loginSupported: false,
        signature: false
    )

    /// Player client chain for `resolveStream` (Go `ordinaryStreamClients`
    /// minus WEB_REMIX, per the pass-3 contract).
    static let streamClients: [YTClientConfig] = [.visionOS, .androidVR165, .androidVR143]
}

// MARK: - Client

/// YouTube Music InnerTube client (guest or signed-in session).
///
/// Mirrors Go `internal/provider/youtube/transport.go`:
/// `POST https://music.youtube.com/youtubei/v1/<endpoint>?prettyPrint=false`
/// with a WEB_REMIX (or injected player client) context, a cached
/// `visitorData` from `GET https://music.youtube.com/sw.js_data`, bounded
/// retries on 429/5xx/transport failures and SoundCloud-style error mapping
/// (404 → `.notFound`, 429 after retries → `.http(429)`, 5xx/transport →
/// `.offline`).
///
/// When an auth provider returns a session with a `SAPISID` cookie, requests
/// from a `loginSupported` client (WEB_REMIX) carry `Cookie: <cookieHeader>`
/// and `Authorization: SAPISIDHASH <epoch>_<sha1>` (personalized home,
/// personal writes). Player clients (VISIONOS / ANDROID_VR_*) are not
/// `loginSupported` and never carry session headers. `authenticated: true`
/// calls throw `.signInRequired` without hitting the network when signed out;
/// a 401 on a request that carried a session reports the rejection through
/// `onAuthRejected` and throws `.signInRequired` (a 401 on a non-loginSupported
/// player request stays `.http(401)` and never signs the user out; 403 stays
/// `.http(403)`: YouTube also answers 403 for its bot gate).
actor YouTubeClient {

    /// Settings key holding the cached visitorData string (documented in
    /// `ios/PERSISTENCE.md`).
    static let settingsKey = "youtube_visitor_data"

    static let defaultAPIBase = URL(string: "https://music.youtube.com/youtubei/v1/")!
    static let musicOrigin = "https://music.youtube.com"
    static let musicReferer = "https://music.youtube.com/"
    static let visitorURL = URL(string: "https://music.youtube.com/sw.js_data")!
    static let visitorUserAgent = YTClientConfig.webRemix.userAgent

    private let settings: SettingsStore?
    private let session: URLSession
    private let apiBase: URL
    private let retryDelays: [TimeInterval]
    private let visitorCooldown: TimeInterval
    private let now: @Sendable () -> Date
    private let auth: (@Sendable () async -> YouTubeAuth?)?
    private let onAuthRejected: (@Sendable () async -> Void)?

    private var visitor: String?
    private var lastVisitorRefresh: Date?
    private var visitorFetchTask: Task<String?, Never>?

    /// - Parameters:
    ///   - settings: When provided, `visitorData` is persisted under
    ///     `youtube_visitor_data` and reused across launches.
    ///   - session: Injectable session (tests pass a `URLProtocol` stub);
    ///     defaults to an ephemeral 30 s session.
    ///   - apiBase: InnerTube base; overridable for tests.
    ///   - retryDelays: Backoff schedule for 429/5xx/transport retries; one
    ///     entry per retry. Defaults to 0.5 s, 1.0 s (3 attempts total, like
    ///     Go's `for attempt := range 3`).
    ///   - visitorCooldown: Minimum interval between visitorData refreshes
    ///     (Go `RefreshVisitorData` 5-minute cooldown).
    ///   - now: Clock used for the cooldown (injectable for tests).
    ///   - auth: Resolves the current YouTube session (nil when signed out).
    ///     Defaults to nil (guest-only client).
    ///   - onAuthRejected: Called before throwing `.signInRequired` when a
    ///     request that carried a session gets 401. Defaults to nil.
    init(
        settings: SettingsStore? = nil,
        session: URLSession? = nil,
        apiBase: URL = YouTubeClient.defaultAPIBase,
        retryDelays: [TimeInterval] = [0.5, 1.0],
        visitorCooldown: TimeInterval = 300,
        now: @escaping @Sendable () -> Date = { Date() },
        auth: (@Sendable () async -> YouTubeAuth?)? = nil,
        onAuthRejected: (@Sendable () async -> Void)? = nil
    ) {
        self.settings = settings
        self.session = session ?? YouTubeClient.makeDefaultSession()
        self.apiBase = apiBase
        self.retryDelays = retryDelays
        self.visitorCooldown = visitorCooldown
        self.now = now
        self.auth = auth
        self.onAuthRejected = onAuthRejected
    }

    /// Ephemeral session with a 30 s timeout.
    static func makeDefaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }

    // MARK: - Visitor data

    /// Returns the cached visitorData, loading it from settings or fetching
    /// `sw.js_data` on first use. Never throws: a failed fetch returns nil and
    /// the request proceeds without a visitor id.
    func currentVisitorData() async -> String? {
        if let cached = visitor, !cached.isEmpty { return cached }
        if let stored = settings?.string(Self.settingsKey), !stored.isEmpty {
            visitor = stored
            return stored
        }
        if let fetched = await fetchVisitorData() {
            visitor = fetched
            try? settings?.set(fetched, for: Self.settingsKey)
            return fetched
        }
        return nil
    }

    /// Fetches a fresh visitorData for a bot-gate heal, honouring the
    /// 5-minute cooldown (mirrors Go `RefreshVisitorData`). Returns the new
    /// visitor string when a fresh identity was fetched, or nil inside the
    /// cooldown / on failure — in that case the caller must not retry the
    /// resolve, because the identity did not change.
    @discardableResult
    func refreshVisitorData() async -> String? {
        if let last = lastVisitorRefresh,
           now().timeIntervalSince(last) < visitorCooldown,
           let cached = visitor, !cached.isEmpty {
            return nil
        }
        lastVisitorRefresh = now()
        guard let fetched = await fetchVisitorData() else { return nil }
        visitor = fetched
        try? settings?.set(fetched, for: Self.settingsKey)
        return fetched
    }

    private func fetchVisitorData() async -> String? {
        if let task = visitorFetchTask {
            return await task.value
        }
        let session = self.session
        let url = Self.visitorURL
        let userAgent = Self.visitorUserAgent
        let task = Task { await YouTubeClient.fetchVisitorData(session: session, url: url, userAgent: userAgent) }
        visitorFetchTask = task
        let result = await task.value
        visitorFetchTask = nil
        return result
    }

    private static func fetchVisitorData(session: URLSession, url: URL, userAgent: String) async -> String? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return parseVisitorData(data)
        } catch {
            return nil
        }
    }

    /// Parses `music.youtube.com/sw.js_data`: strips the `)]}'` prefix, reads
    /// the JSON array root, takes `root[0][2]` and returns the first string
    /// starting `Cgt` or `Cgs` (mirrors Go `parseVisitorData`).
    static func parseVisitorData(_ data: Data) -> String? {
        guard let start = data.firstIndex(of: 0x5B) else { return nil }
        let slice = data.subdata(in: start..<data.count)
        guard let object = try? JSONSerialization.jsonObject(with: slice, options: []),
              let root = object as? [Any],
              let row = root.first as? [Any],
              row.count > 2,
              let values = row[2] as? [Any] else {
            return nil
        }
        for value in values {
            if let text = value as? String, text.hasPrefix("Cgt") || text.hasPrefix("Cgs") {
                return text
            }
        }
        return nil
    }

    // MARK: - InnerTube POST

    /// POSTs a JSON body to `youtubei/v1/<endpoint>` and returns the decoded
    /// JSON object. Adds `context` (client identity, visitorData, request,
    /// user.lockedSafetyMode=false) and the browser/InnerTube headers.
    ///
    /// When a signed-in session with a `SAPISID` cookie exists and the client
    /// is `loginSupported` (WEB_REMIX), the request carries `Cookie` +
    /// `Authorization: SAPISIDHASH …` (even when `authenticated` is false, so
    /// home/search personalize like Go). Player clients are not
    /// `loginSupported`: their requests never carry session headers, and a 401
    /// on them throws `.http(401)` without calling `onAuthRejected`. With
    /// `authenticated: true` a missing session throws `.signInRequired`
    /// without touching the network. A 401 on a request that carried a
    /// session calls `onAuthRejected` and throws `.signInRequired`; 403 keeps
    /// the plain `.http(403)` mapping (YouTube also uses 403 for its bot gate).
    func post(
        _ endpoint: String,
        body: [String: Any] = [:],
        client: YTClientConfig = .webRemix,
        authenticated: Bool = false
    ) async throws -> [String: Any] {
        guard let url = endpointURL(endpoint) else {
            throw ProviderError.decoding("Invalid YouTube endpoint: \(endpoint)")
        }
        let currentAuth = await auth?()
        let resolvedAt = now()
        var usableAuth: YouTubeAuth?
        if let currentAuth,
           let sapisid = YouTubeAuth.sapisidValue(from: currentAuth.cookies, now: resolvedAt),
           !sapisid.isEmpty {
            usableAuth = currentAuth
        }
        if authenticated && usableAuth == nil {
            throw ProviderError.signInRequired
        }
        // Session headers are only attached for loginSupported clients; a 401
        // on an authenticated call or one that carried the session reports
        // the rejection. Player requests are neither, so their 401 stays
        // `.http(401)` and must not sign the user out.
        let sessionAttached = client.loginSupported && usableAuth != nil
        let visitorData = await currentVisitorData()
        var payload = body
        payload["context"] = client.context(visitorData: visitorData)
        let encoded: Data
        do {
            encoded = try JSONSerialization.data(withJSONObject: payload, options: [])
        } catch {
            throw ProviderError.decoding("Invalid YouTube request body")
        }

        var lastError: Error = ProviderError.offline
        let maxAttempts = max(1, retryDelays.count + 1)
        for attempt in 0..<maxAttempts {
            if attempt > 0 {
                let delay = retryDelays[min(attempt - 1, retryDelays.count - 1)]
                if delay > 0 {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    } catch {
                        // Only cancellation makes Task.sleep throw.
                        throw CancellationError()
                    }
                }
            }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            request.httpBody = encoded
            Self.applyHeaders(
                to: &request,
                client: client,
                visitorData: visitorData,
                auth: usableAuth,
                now: now()
            )

            let data: Data
            let http: HTTPURLResponse
            do {
                let (responseData, response) = try await session.data(for: request)
                guard let responseHTTP = response as? HTTPURLResponse else {
                    lastError = ProviderError.offline
                    continue
                }
                data = responseData
                http = responseHTTP
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                // URLError (offline, timeout, DNS, ...) or anything else from
                // the transport: retry, then report unreachable.
                lastError = ProviderError.offline
                continue
            }

            switch http.statusCode {
            case 200..<300:
                if data.isEmpty { return [:] }
                guard let object = try? JSONSerialization.jsonObject(with: data, options: []),
                      let dictionary = object as? [String: Any] else {
                    throw ProviderError.decoding("YouTube sent a response that could not be decoded")
                }
                return dictionary
            case 401, 403:
                if http.statusCode == 401,
                   usableAuth != nil,
                   authenticated || sessionAttached {
                    await onAuthRejected?()
                    throw ProviderError.signInRequired
                }
                throw ProviderError.http(http.statusCode)
            case 404:
                throw ProviderError.notFound
            case 429:
                lastError = ProviderError.http(429)
                continue
            case 500..<600:
                lastError = ProviderError.offline
                continue
            default:
                throw ProviderError.http(http.statusCode)
            }
        }
        throw lastError
    }

    // MARK: - Account / continuations (pass 5)

    /// `account/account_menu` for the signed-in session: the active account
    /// header (`accountName`, `email`, `channelHandle`, `browseId`).
    func accountMenu() async throws -> YouTubeAccountMenu {
        let root = try await post(
            YouTubeAuthDefaults.accountMenuEndpoint,
            body: [:],
            client: .webRemix,
            authenticated: true
        )
        return YouTubeParser.accountMenu(from: root)
    }

    /// Continues a browse shelf (`browse?ctoken=<token>&continuation=<token>&type=next`
    /// with an empty body, mirroring Go `browseMore`). Requires a signed-in
    /// session: library shelves and grids only exist for an account.
    func browseMore(_ token: String) async throws -> [String: Any] {
        let encoded = YTStreamURL.percentEncode(token)
        let endpoint = "browse?ctoken=\(encoded)&continuation=\(encoded)&type=next"
        return try await post(endpoint, body: [:], client: .webRemix, authenticated: true)
    }

    // MARK: - Request building

    private func endpointURL(_ endpoint: String) -> URL? {
        let base = apiBase.absoluteString.hasSuffix("/") ? apiBase.absoluteString : apiBase.absoluteString + "/"
        let separator = endpoint.contains("?") ? "&" : "?"
        return URL(string: base + endpoint + separator + "prettyPrint=false")
    }

    /// Applies the InnerTube headers for `client` (Go `setHeaders`) and, only
    /// when `client.loginSupported` and `auth` carries a `SAPISID` cookie, the
    /// `Cookie` and `Authorization: SAPISIDHASH …` headers. Non-loginSupported
    /// player clients never send session headers.
    static func applyHeaders(
        to request: inout URLRequest,
        client: YTClientConfig,
        visitorData: String?,
        auth: YouTubeAuth? = nil,
        now: Date = Date()
    ) {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("1", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        request.setValue(client.id, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue(Self.musicOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue(Self.musicOrigin, forHTTPHeaderField: "Origin")
        request.setValue(Self.musicReferer, forHTTPHeaderField: "Referer")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        if let visitorData, !visitorData.isEmpty {
            request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }
        if client.loginSupported, let auth {
            let cookieHeader = auth.cookieHeader(now: now)
            if !cookieHeader.isEmpty {
                request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            }
            if let sapisid = YouTubeAuth.sapisidValue(from: auth.cookies, now: now), !sapisid.isEmpty {
                request.setValue(
                    YouTubeAuth.sapisidHash(sapisid: sapisid, origin: Self.musicOrigin, now: now),
                    forHTTPHeaderField: "Authorization"
                )
            }
        }
    }
}
