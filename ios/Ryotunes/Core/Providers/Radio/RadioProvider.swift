import Foundation

// MARK: - Query and paging helpers

/// RFC 3986 query encoding for the Radio Browser directory endpoints.
enum RadioQuery {
    /// Encodes pairs with unreserved characters only (`A-Z a-z 0-9 - . _ ~`),
    /// sorted by key (mirrors Go `url.Values.Encode` ordering).
    static func encode(_ pairs: [(String, String)]) -> String {
        pairs
            .sorted { $0.0 < $1.0 }
            .map { encodeComponent($0.0) + "=" + encodeComponent($0.1) }
            .joined(separator: "&")
    }

    /// Percent-encodes a single query or path component (spaces become `%20`,
    /// `&`, `=` and `+` are escaped).
    static func encodeComponent(_ value: String) -> String {
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

/// Clamped `offset`/`limit` for directory requests (mirrors Go `Stations`).
///
/// - `offset` is clamped to `0...10_000`.
/// - `limit == 0` means "default" (36), negative limits become 1, and the
///   upper bound is 50.
struct RadioPage: Equatable, Sendable {
    let offset: Int
    let limit: Int

    init(offset: Int, limit: Int) {
        self.offset = min(max(0, offset), RadioClient.maxOffset)
        if limit == 0 {
            self.limit = RadioClient.defaultLimit
        } else if limit < 0 {
            self.limit = 1
        } else {
            self.limit = min(limit, RadioClient.maxLimit)
        }
    }
}

// MARK: - Client

/// Radio Browser directory client: mirror fallback, tolerant decoding and the
/// bounded station cache used to resolve live-radio queues.
///
/// Mirrors Go `internal/provider/radio/radio.go` (`getJSON`, `Stations`,
/// `Station`, `remember`), minus the optional `/json/servers` discovery and
/// click counting.
actor RadioClient {

    /// Cache bound for normalized stations remembered from directory results.
    static let maxCachedStations = 256
    /// Longest accepted search query (longer input is clamped).
    static let maxQueryCharacters = 128
    static let defaultLimit = 36
    static let maxLimit = 50
    static let maxOffset = 10_000

    private let session: URLSession
    private let baseURLs: [URL]
    /// Normalized stations keyed by lowercased UUID.
    private var cache: [String: RadioStation] = [:]
    /// Insertion order for FIFO eviction once the cache exceeds its bound.
    private var cacheOrder: [String] = []

    init(session: URLSession? = nil, baseURLs: [URL] = RadioProvider.defaultBaseURLs) {
        self.session = session ?? RadioClient.makeDefaultSession()
        self.baseURLs = baseURLs
    }

    /// Ephemeral session with a 20 s timeout.
    static func makeDefaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }

    // MARK: Directory endpoints

    /// Top-voted stations: `GET /json/stations/topvote`.
    func topStations(offset: Int, limit: Int) async throws -> [RadioStation] {
        let page = RadioPage(offset: offset, limit: limit)
        let query = RadioQuery.encode([
            ("hidebroken", "true"),
            ("limit", String(page.limit)),
            ("offset", String(page.offset))
        ])
        let rows: [RadioStationJSON] = try await getJSON(
            [RadioStationJSON].self,
            path: "/json/stations/topvote?" + query
        )
        return rememberRows(rows)
    }

    /// Station-name search: `GET /json/stations/search` ordered by votes.
    /// The trimmed query is clamped to 128 characters before encoding.
    func searchStations(query: String, offset: Int, limit: Int) async throws -> [RadioStation] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = String(trimmed.prefix(RadioClient.maxQueryCharacters))
        let page = RadioPage(offset: offset, limit: limit)
        let queryString = RadioQuery.encode([
            ("hidebroken", "true"),
            ("limit", String(page.limit)),
            ("name", name),
            ("offset", String(page.offset)),
            ("order", "votes"),
            ("reverse", "true")
        ])
        let rows: [RadioStationJSON] = try await getJSON(
            [RadioStationJSON].self,
            path: "/json/stations/search?" + queryString
        )
        return rememberRows(rows)
    }

    /// Resolves one station by UUID: bounded in-memory cache first, then
    /// `GET /json/stations/byuuid/<uuid>`. The first normalized station whose
    /// UUID matches (case-insensitive) wins; otherwise `.notFound`.
    func station(uuid: String) async throws -> RadioStation {
        let trimmed = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RadioID.isValidUUID(trimmed) else {
            throw ProviderError.notFound
        }
        let key = trimmed.lowercased()
        if let cached = cache[key] {
            return cached
        }
        let path = "/json/stations/byuuid/" + RadioQuery.encodeComponent(trimmed)
        let rows: [RadioStationJSON] = try await getJSON([RadioStationJSON].self, path: path)
        for row in rows {
            guard let candidate = row.normalized(), candidate.uuid.lowercased() == key else {
                continue
            }
            remember([candidate])
            return candidate
        }
        throw ProviderError.notFound
    }

    // MARK: Cache

    /// Stores normalized stations, evicting the oldest entries (FIFO) so the
    /// cache never holds more than `maxCachedStations` stations.
    func remember(_ stations: [RadioStation]) {
        for station in stations {
            let key = station.uuid.lowercased()
            if cache[key] == nil {
                cacheOrder.append(key)
            }
            cache[key] = station
        }
        while cacheOrder.count > RadioClient.maxCachedStations {
            let oldest = cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    private func rememberRows(_ rows: [RadioStationJSON]) -> [RadioStation] {
        let stations = rows.compactMap { $0.normalized() }
        remember(stations)
        return stations
    }

    // MARK: HTTP

    /// GETs `path` (including any query string) and decodes `T`.
    ///
    /// Mirrors are tried in order (de1 → nl1 → at1). Transport errors, 429,
    /// 5xx and other non-success statuses fall through to the next mirror;
    /// 404 stops immediately with `.notFound`; a 2xx body that does not decode
    /// stops with `.decoding`; exhausting every mirror throws `.offline`.
    func getJSON<T: Decodable & Sendable>(_ type: T.Type, path: String) async throws -> T {
        for base in baseURLs {
            var baseString = base.absoluteString
            while baseString.hasSuffix("/") {
                baseString.removeLast()
            }
            guard let url = URL(string: baseString + path) else {
                continue
            }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            request.setValue(RadioProvider.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: request)
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                continue
            }

            let data = result.0
            guard let http = result.1 as? HTTPURLResponse else {
                continue
            }

            switch http.statusCode {
            case 200..<300:
                do {
                    return try JSONDecoder().decode(type, from: data)
                } catch {
                    throw ProviderError.decoding(String(describing: error))
                }
            case 404:
                throw ProviderError.notFound
            default:
                // 429, 5xx and any other non-success answer: try the next mirror.
                continue
            }
        }
        throw ProviderError.offline
    }
}

// MARK: - Provider

/// Radio Browser provider: top-voted stations, station-name search and live
/// stream resolution. Radio has no account, playlist or library surface, so
/// those methods throw `.unsupported` (`library()` returns `.empty`).
///
/// Mirrors Go `internal/provider/radio/radio.go` with the pass-5 iOS contract
/// (`ios/ARCHITECTURE.md`).
final class RadioProvider: MusicProvider, Sendable {

    /// Radio Browser mirrors tried in order.
    static let defaultBaseURLs: [URL] = [
        URL(string: "https://de1.api.radio-browser.info")!,
        URL(string: "https://nl1.api.radio-browser.info")!,
        URL(string: "https://at1.api.radio-browser.info")!
    ]
    static let userAgent = "Ryotunes/1.0.0 (iOS)"
    static let homeLimit = 36

    let id: ProviderID = .radio
    private let client: RadioClient

    // MARK: - Init

    /// Injectable initializer for tests.
    init(client: RadioClient) {
        self.client = client
    }

    /// Production initializer.
    ///
    /// - Parameters:
    ///   - settings: Accepted for symmetry with the other providers; radio has
    ///     no account and persists no settings.
    ///   - session: Injectable `URLSession` (tests); defaults to an ephemeral
    ///     20 s session.
    ///   - baseURLs: Radio Browser mirrors tried in order; defaults to
    ///     de1 → nl1 → at1.
    init(
        settings: SettingsStore? = nil,
        session: URLSession? = nil,
        baseURLs: [URL] = RadioProvider.defaultBaseURLs
    ) {
        _ = settings
        self.client = RadioClient(session: session, baseURLs: baseURLs)
    }

    // MARK: - Home

    /// One shelf of the top-voted stations (`GET /json/stations/topvote`,
    /// limit 36, `hidebroken=true`). No stations → no shelves.
    func home() async throws -> [Shelf] {
        let stations = try await client.topStations(offset: 0, limit: RadioProvider.homeLimit)
        guard !stations.isEmpty else { return [] }
        return [
            Shelf(
                id: "radio:top",
                title: "Top stations",
                items: stations.map { $0.toBrowseItem() }
            )
        ]
    }

    // MARK: - Search

    /// Station search.
    ///
    /// - `.tracks`: an empty (or whitespace-only) query lists the top-voted
    ///   stations; otherwise `GET /json/stations/search` with
    ///   `name=<q>&order=votes&reverse=true&limit=<limit>&offset=<offset>&hidebroken=true`.
    ///   The query is trimmed and clamped to 128 characters; offset is clamped
    ///   to `0...10_000`, limit defaults to 36 when 0 and is clamped to 1...50.
    /// - other kinds: empty page, no network request.
    ///
    /// Results are never paginated beyond the requested page (`next == nil`).
    func search(_ query: String, kind: SearchKind, offset: Int, limit: Int) async throws -> SearchPage {
        guard kind == .tracks else {
            return SearchPage(tracks: [], next: nil)
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let stations: [RadioStation]
        if trimmed.isEmpty {
            stations = try await client.topStations(offset: offset, limit: limit)
        } else {
            stations = try await client.searchStations(query: trimmed, offset: offset, limit: limit)
        }
        return SearchPage(tracks: stations.map { $0.toTrack() }, next: nil)
    }

    /// Radio Browser has no continuation tokens.
    func searchMore(_ token: String) async throws -> SearchPage {
        throw ProviderError.unsupported
    }

    // MARK: - Entities

    /// Resolves a `RYOTUNES_RADIO:<uuid>` id to its live-radio `Track`.
    /// Malformed ids throw `.notFound` without a request.
    func track(id: String) async throws -> Track {
        guard let uuid = RadioID.uuid(fromID: id) else {
            throw ProviderError.notFound
        }
        let station = try await client.station(uuid: uuid)
        return station.toTrack()
    }

    /// Unsupported: radio has no playlists.
    func playlist(id: String) async throws -> PlaylistPage {
        throw ProviderError.unsupported
    }

    /// Unsupported: radio has no artists.
    func artist(id: String) async throws -> ArtistPage {
        throw ProviderError.unsupported
    }

    /// Unsupported: radio has no related tracks.
    func related(trackID: String) async throws -> [Track] {
        throw ProviderError.unsupported
    }

    // MARK: - Playback

    /// Resolves a live-radio track to its station stream: the cached station
    /// or `GET /json/stations/byuuid/<uuid>`, then `StreamInfo` with the
    /// station URL, no extra headers, the station codec and no expiry.
    /// Malformed ids and unknown stations throw `.notFound`; a station whose
    /// URL is not a usable http(s) URL throws `.unavailable`.
    func resolveStream(_ track: Track) async throws -> StreamInfo {
        guard let uuid = RadioID.uuid(fromID: track.id) else {
            throw ProviderError.notFound
        }
        let station = try await client.station(uuid: uuid)
        guard let rawURL = RadioText.httpURL(station.url),
              let url = URL(string: rawURL) else {
            throw ProviderError.unavailable
        }
        return StreamInfo(url: url, headers: [:], codec: station.codec, expiresAt: nil)
    }

    // MARK: - Account

    /// Radio has no account library.
    func library() async throws -> LibrarySnapshot {
        .empty
    }

    /// Unsupported: radio stations cannot be rated.
    func rate(trackID: String, rating: Rating) async throws {
        throw ProviderError.unsupported
    }
}
