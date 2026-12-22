import Foundation

/// Discovers and caches the public SoundCloud `client_id` used by guest
/// (signed-out) api-v2 requests.
///
/// Pass 3 note: while a valid `SoundCloudAuth` exists, `SoundCloudClient`
/// sends that auth's `clientID` (mirroring Go `p.clientID = auth.ClientID`);
/// this provider remains the guest/fallback source and is still used when the
/// stored auth carries no valid 32-character client id.
///
/// Mirrors Go `internal/provider/soundcloud/soundcloud.go` (`getClientID` /
/// `discoverClientID`): fetch `https://soundcloud.com/` with a Chrome user
/// agent, find the newest `a-v2.sndcdn.com/assets/*.js` script tags, fetch
/// those bundles in reverse document order and pull the 32-character
/// `client_id` out of the JavaScript.
///
/// The id is cached in memory and persisted under the `soundcloud_client_id`
/// settings key. If scraping fails, the well-known public fallback id is
/// returned (not persisted) so the next `invalidate()` retries discovery.
actor SoundCloudClientID {

    /// Settings key holding the cached 32-character client id.
    static let settingsKey = "soundcloud_client_id"

    /// Public fallback client id, used only when scraping fails.
    static let fallbackClientID = "3uJIGBRwdofKn6QKzONvDxUM1Vs4bTv9"

    /// Chrome user agent matching the Go reference.
    static let userAgent = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    static let defaultHomeURL = URL(string: "https://soundcloud.com/")!

    private let settings: SettingsStore?
    private let session: URLSession
    private let homeURL: URL

    private var cached: String?
    private var inFlight: Task<String, Never>?
    private var generation = 0

    init(
        settings: SettingsStore? = nil,
        session: URLSession? = nil,
        homeURL: URL = SoundCloudClientID.defaultHomeURL
    ) {
        self.settings = settings
        self.session = session ?? SoundCloudClientID.makeDefaultSession()
        self.homeURL = homeURL
    }

    /// Ephemeral session with a 60 s timeout and the Chrome user agent.
    static func makeDefaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }

    // MARK: - Public API

    /// Returns the cached client id, loading it from settings or discovering
    /// it. Never throws: falls back to `fallbackClientID` when scraping fails
    /// (the fallback is not memoised, so a later call retries discovery).
    func clientID() async -> String {
        if let cached {
            return cached
        }
        if let stored = settings?.string(Self.settingsKey), Self.isValidClientID(stored) {
            cached = stored
            return stored
        }
        if let inFlight {
            return await inFlight.value
        }
        let currentGeneration = generation
        let session = self.session
        let homeURL = self.homeURL
        let task = Task {
            await SoundCloudClientID.discover(session: session, homeURL: homeURL)
        }
        inFlight = task
        let id = await task.value
        guard currentGeneration == generation else {
            // invalidate() ran while discovery was in flight; do not cache the
            // possibly stale result.
            return id
        }
        inFlight = nil
        if id == Self.fallbackClientID {
            // Do not memoise the fallback in memory or settings: a transient
            // scrape failure must not stick until a 401/403 invalidates it, so
            // the next call re-attempts discovery.
            return id
        }
        cached = id
        if let settings = self.settings {
            try? settings.set(id, for: Self.settingsKey)
        }
        return id
    }

    /// Forgets the cached and persisted client id so the next `clientID()`
    /// rediscovers it. Called on 401/403 responses.
    func invalidate() async {
        generation += 1
        cached = nil
        inFlight = nil
        if let settings = self.settings {
            try? settings.set(nil, for: Self.settingsKey)
        }
    }

    // MARK: - Discovery

    /// Scrapes SoundCloud for a client id; returns `fallbackClientID` on any
    /// failure. Discovery is bounded: at most the newest 8 script bundles are
    /// tried, each with a 15 s request timeout.
    static func discover(session: URLSession, homeURL: URL) async -> String {
        guard let html = await fetchText(session: session, url: homeURL) else {
            return fallbackClientID
        }
        let scriptURLs = extractScriptURLs(fromHTML: html)
        for scriptString in scriptURLs.reversed().prefix(8) {
            guard let scriptURL = URL(string: scriptString) else { continue }
            guard let js = await fetchText(session: session, url: scriptURL) else { continue }
            if let id = extractClientID(fromJS: js) {
                return id
            }
        }
        return fallbackClientID
    }

    private static func fetchText(session: URLSession, url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }

    // MARK: - Pure parsing helpers (unit-tested)

    /// Extracts `https://a-v2.sndcdn.com/assets/*.js` URLs from `src="..."`
    /// attributes, in document order. Discovery walks the result in reverse.
    static func extractScriptURLs(fromHTML html: String) -> [String] {
        let pattern = #"src="(https://a-v2\.sndcdn\.com/assets/[^"]+\.js)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = html as NSString
        let matches = regex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { (match: NSTextCheckingResult) -> String? in
            guard match.numberOfRanges > 1 else { return nil }
            let range = match.range(at: 1)
            guard range.location != NSNotFound else { return nil }
            return ns.substring(with: range)
        }
    }

    /// Extracts the first valid 32-character alphanumeric client id from a
    /// JavaScript bundle (`client_id: "..."` or `client_id = "..."`).
    static func extractClientID(fromJS js: String) -> String? {
        let pattern = #"client_id\s*[:=]\s*"([A-Za-z0-9]{32})""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = js as NSString
        guard let match = regex.firstMatch(in: js, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else {
            return nil
        }
        let range = match.range(at: 1)
        guard range.location != NSNotFound else { return nil }
        let candidate = ns.substring(with: range)
        return isValidClientID(candidate) ? candidate : nil
    }

    /// `^[A-Za-z0-9]{32}$`.
    static func isValidClientID(_ value: String) -> Bool {
        guard value.utf8.count == 32 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)      // 0-9
                || (scalar.value >= 65 && scalar.value <= 90)   // A-Z
                || (scalar.value >= 97 && scalar.value <= 122)  // a-z
        }
    }
}
