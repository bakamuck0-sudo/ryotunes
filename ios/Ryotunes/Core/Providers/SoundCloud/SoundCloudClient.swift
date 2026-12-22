import Foundation

/// Guest (signed-out) SoundCloud api-v2 client.
///
/// Wraps an ephemeral `URLSession` configured with a Chrome user agent and a
/// 60 s timeout. Every request carries the discovered `client_id`; 401/403
/// invalidates the id and retries once, 404 maps to `.notFound`, 429 retries
/// with bounded backoff, and 5xx/transport failures map to `.offline`.
///
/// Mirrors Go `internal/provider/soundcloud/soundcloud.go` (`getAbsolute`,
/// `Resolve`, `chooseTranscoding`).
actor SoundCloudClient {

    static let defaultAPIBase = URL(string: "https://api-v2.soundcloud.com")!
    static let userAgent = SoundCloudClientID.userAgent

    private let clientID: SoundCloudClientID
    private let session: URLSession
    private let apiBase: URL
    private let retryDelays: [TimeInterval]

    /// - Parameters:
    ///   - clientID: Shared client-id provider.
    ///   - session: Injectable session (tests pass one backed by a
    ///     `URLProtocol` stub); defaults to an ephemeral session.
    ///   - apiBase: api-v2 origin; overridable for tests.
    ///   - retryDelays: Backoff schedule for 429 responses. One entry per
    ///     retry; defaults to 1 s, 2 s, 4 s.
    init(
        clientID: SoundCloudClientID,
        session: URLSession? = nil,
        apiBase: URL = SoundCloudClient.defaultAPIBase,
        retryDelays: [TimeInterval] = [1, 2, 4]
    ) {
        self.clientID = clientID
        self.session = session ?? SoundCloudClient.makeDefaultSession()
        self.apiBase = apiBase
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

    /// GETs a path relative to the api-v2 origin (or an absolute `http(s)` URL)
    /// with the `client_id` query parameter added, and decodes the JSON body.
    func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        guard let base = resolveBase(path) else {
            throw ProviderError.decoding("Invalid SoundCloud URL: \(path)")
        }
        let data = try await perform(url: base, query: query)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ProviderError.decoding(String(describing: error))
        }
    }

    /// Resolves a fresh guest HLS stream for a numeric SoundCloud track id.
    ///
    /// `GET /tracks/{id}` → pick a playable HLS transcoding → GET the
    /// transcoding URL with `client_id` and `track_authorization` → decode
    /// `{ "url": ... }`. Codec is `"aac"` for mp4/AAC transcodings and `"mp3"`
    /// for mpeg ones.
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

    // MARK: - Core request loop

    private func resolveBase(_ path: String) -> URL? {
        if let absolute = URL(string: path), let scheme = absolute.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return absolute
        }
        let normalized = path.hasPrefix("/") ? path : "/" + path
        return URL(string: normalized, relativeTo: apiBase)?.absoluteURL
    }

    private func perform(url baseURL: URL, query: [String: String]) async throws -> Data {
        var currentClientID = await clientID.clientID()
        var didRetryAuth = false
        var retryAttempt = 0

        while true {
            let url = Self.buildURL(base: baseURL, query: query, clientID: currentClientID)
            let (data, http) = try await fetch(url)
            let status = http.statusCode

            switch status {
            case 200..<300:
                return data
            case 401, 403:
                // Guest requests: refresh the client id once, then give up.
                if !didRetryAuth {
                    didRetryAuth = true
                    await clientID.invalidate()
                    currentClientID = await clientID.clientID()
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
                if delay > 0 {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    } catch {
                        // Task.sleep only throws when the calling task was
                        // cancelled: propagate cancellation, do not report the
                        // caller's cancellation as being offline.
                        throw CancellationError()
                    }
                }
                continue
            case 500..<600:
                throw ProviderError.offline
            default:
                throw ProviderError.http(status)
            }
        }
    }

    private func fetch(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 60
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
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
