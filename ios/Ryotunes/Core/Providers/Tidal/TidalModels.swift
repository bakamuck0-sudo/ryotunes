import Foundation

// MARK: - IDs and URLs

/// Provider-qualified TIDAL ids and shared mapping helpers.
///
/// Mirrors Go `internal/provider/tidal/models.go` (`parseNumericID`,
/// `parseStringID`, `coverURL`, `trackModel`, `albumCard`, ...).
enum TidalID {
    static let trackPrefix = "tidal:track:"
    static let artistPrefix = "tidal:artist:"
    static let albumPrefix = "tidal:album:"
    static let playlistPrefix = "tidal:playlist:"
    static let mixPrefix = "tidal:mix:"

    static func track(_ n: UInt64) -> String { trackPrefix + String(n) }
    static func artist(_ n: UInt64) -> String { artistPrefix + String(n) }
    static func album(_ n: UInt64) -> String { albumPrefix + String(n) }
    static func playlist(_ uuid: String) -> String { playlistPrefix + uuid }
    static func mix(_ id: String) -> String { mixPrefix + id }

    /// Strips `prefix` and parses a positive base-10 integer; a missing
    /// prefix, empty/non-digit body, overflow or zero throws `.notFound`.
    static func parseNumeric(_ id: String, prefix: String) throws -> UInt64 {
        guard id.hasPrefix(prefix) else { throw ProviderError.notFound }
        let raw = String(id.dropFirst(prefix.count))
        guard !raw.isEmpty,
              raw.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
              let value = UInt64(raw),
              value > 0 else {
            throw ProviderError.notFound
        }
        return value
    }

    /// Strips `prefix` and returns the trimmed non-empty remainder (playlist
    /// uuids, mix ids); throws `.notFound` when the prefix is missing or the
    /// remainder is blank.
    static func parseString(_ id: String, prefix: String) throws -> String {
        guard id.hasPrefix(prefix) else { throw ProviderError.notFound }
        let raw = String(id.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw ProviderError.notFound }
        return raw
    }

    /// TIDAL cover art URL: `https://resources.tidal.com/images/<cover with
    /// "-"→"/">/<size>x<size>.jpg`; nil for a missing or blank cover id.
    static func coverString(_ cover: String?, size: Int) -> String? {
        guard let cover else { return nil }
        let trimmed = cover.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let path = trimmed.replacingOccurrences(of: "-", with: "/")
        return "https://resources.tidal.com/images/\(path)/\(size)x\(size).jpg"
    }

    static func coverURL(_ cover: String?, size: Int) -> URL? {
        coverString(cover, size: size).flatMap { URL(string: $0) }
    }

    /// "1 track" / "N tracks" (Go `countTracks`).
    static func trackCount(_ count: Int) -> String {
        count == 1 ? "1 track" : "\(count) tracks"
    }
}

/// URL and form building shared by the auth controller and the API client.
enum TidalURL {
    /// Joins `base` and `path` without dropping the base's path component
    /// (`https://api.tidal.com/v1` + `/tracks/1` → `…/v1/tracks/1`).
    ///
    /// `path` is an already percent-encoded URL path (build variable
    /// segments with `percentEncode`): the encoded path is assigned directly
    /// so a `%2F` inside a segment is not double-encoded.
    static func endpoint(base: URL, path: String) -> URL {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return base
        }
        var joined = components.percentEncodedPath
        if joined.hasSuffix("/") {
            joined.removeLast()
        }
        if !path.isEmpty {
            joined += path.hasPrefix("/") ? path : "/" + path
        }
        components.percentEncodedPath = joined
        return components.url ?? base
    }

    /// RFC 3986 unreserved characters only (`A-Z a-z 0-9 - . _ ~`); everything
    /// else is UTF-8 percent-encoded (spaces become `%20`, never `+`). Used
    /// for query/form values and single path segments (`url.PathEscape`).
    static func percentEncode(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// `application/x-www-form-urlencoded` body (keys sorted for determinism).
    static func formEncode(_ form: [String: String]) -> String {
        form.keys.sorted().map { key in
            "\(percentEncode(key))=\(percentEncode(form[key] ?? ""))"
        }.joined(separator: "&")
    }

    /// Builds an API URL: `base` + `path`, `query` parameters (sorted) and
    /// `countryCode=<countryCode>` appended last. Any query already present on
    /// `base` is preserved; an existing `countryCode` is replaced.
    static func apiURL(base: URL, path: String, query: [String: String], countryCode: String) -> URL {
        let url = endpoint(base: base, path: path)
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        var items: [(String, String)] = []
        for existing in components.queryItems ?? [] where existing.name != "countryCode" {
            items.append((existing.name, existing.value ?? ""))
        }
        for key in query.keys.sorted() {
            if let value = query[key] {
                items.append((key, value))
            }
        }
        items.append(("countryCode", countryCode))
        components.percentEncodedQuery = items
            .map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }
            .joined(separator: "&")
        return components.url ?? url
    }
}

// MARK: - Flexible JSON

/// JSON tree for endpoints without a fixed shape (`/pages/home`); mirrors the
/// `any` walk in Go `homeMixes`. Keys inside an object are unordered here and
/// walked in sorted order by callers that need deterministic output.
enum TidalJSONValue: Decodable, Sendable {
    case object([String: TidalJSONValue])
    case array([TidalJSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([TidalJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: TidalJSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    /// The string payload, when this node is a JSON string (Go `node["x"].(string)`).
    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }
}

// MARK: - API models (mirror Go internal/provider/tidal/models.go)

struct TidalArtist: Decodable, Equatable, Sendable {
    let id: UInt64
    let name: String
    let picture: String?
}

struct TidalAlbum: Decodable, Equatable, Sendable {
    let id: UInt64
    let title: String
    let cover: String?
    let numberOfTracks: Int?
    let releaseDate: String?
    let artists: [TidalArtist]?
}

struct TidalTrack: Decodable, Equatable, Sendable {
    let id: UInt64
    let title: String
    let duration: Int?
    let trackNumber: Int?
    let artists: [TidalArtist]?
    let album: TidalAlbum?
    let audioQuality: String?
    let streamReady: Bool?
    let explicit: Bool?
}

struct TidalPlaylist: Decodable, Equatable, Sendable {
    let uuid: String
    let title: String
    let description: String?
    let numberOfTracks: Int?
    let image: String?
    let squareImage: String?
}

struct TidalMix: Decodable, Equatable, Sendable {
    /// Optional because `/mixes/{id}` metadata may omit it; the page id is
    /// always the provider-qualified id the caller asked for.
    let id: String?
    let title: String
    let subTitle: String?
    let description: String?
    let image: String?
}

/// `{items, totalNumberOfItems}` page envelope; a missing `items` key decodes
/// as an empty array (Go's nil slice).
struct TidalPage<Item: Decodable & Sendable>: Decodable, Sendable {
    let items: [Item]
    let totalNumberOfItems: Int?

    enum CodingKeys: String, CodingKey {
        case items
        case totalNumberOfItems
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.items = try container.decodeIfPresent([Item].self, forKey: .items) ?? []
        self.totalNumberOfItems = try container.decodeIfPresent(Int.self, forKey: .totalNumberOfItems)
    }
}

/// Favorites envelope `{created, item}` used by `/users/{uid}/favorites/*`.
struct TidalFavorite<Item: Decodable & Sendable>: Decodable, Sendable {
    let created: String?
    let item: Item
}

struct TidalSearchResults: Decodable, Sendable {
    let tracks: TidalPage<TidalTrack>?
    let albums: TidalPage<TidalAlbum>?
    let artists: TidalPage<TidalArtist>?
    let playlists: TidalPage<TidalPlaylist>?
}

// MARK: - Playback manifest models

/// `GET /tracks/{id}/playbackinfopostpaywall` response (Go `playbackInfo`).
struct TidalPlaybackInfo: Decodable, Equatable, Sendable {
    static let btsMimeType = "application/vnd.tidal.bts"
    static let dashMimeType = "application/dash+xml"

    let manifestMimeType: String?
    let manifest: String?
    let audioQuality: String?
    let assetPresentation: String?
    let sampleRate: Int?
    let bitDepth: Int?

    init(
        manifestMimeType: String? = nil,
        manifest: String? = nil,
        audioQuality: String? = nil,
        assetPresentation: String? = nil,
        sampleRate: Int? = nil,
        bitDepth: Int? = nil
    ) {
        self.manifestMimeType = manifestMimeType
        self.manifest = manifest
        self.audioQuality = audioQuality
        self.assetPresentation = assetPresentation
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
    }

    /// Decodes the base64 manifest into a playable `StreamInfo`.
    ///
    /// - `assetPresentation` present and not `FULL` → `.unavailable`
    ///   (preview/streamed assets are not the full track).
    /// - `application/vnd.tidal.bts`: JSON `{urls, codecs, encryptionType,
    ///   keyId}`; encrypted manifests (`encryptionType` non-empty and not
    ///   `NONE`, or a non-empty `keyId`) → `.unavailable`; the first non-empty
    ///   URL becomes `StreamInfo(url:headers: [:], codec: codecs ?? "flac",
    ///   expiresAt: nil)`.
    /// - `application/dash+xml`: `.unavailable` in pass 4 — the DASH→HLS
    ///   custom-scheme shim is deferred, and protected manifests
    ///   (`ContentProtection`) are rejected as well, so every DASH
    ///   presentation maps to the same error.
    /// - Missing/unknown MIME type, no URL, or an unparseable URL →
    ///   `.unavailable`; an unreadable manifest (bad base64 / bad JSON) →
    ///   `.decoding`.
    func streamInfo() throws -> StreamInfo {
        if let presentation = assetPresentation, presentation.uppercased() != "FULL" {
            throw ProviderError.unavailable
        }
        let rawManifest = manifest?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawManifest.isEmpty, let raw = Data(base64Encoded: rawManifest) else {
            throw ProviderError.decoding("TIDAL manifest is missing or not valid base64")
        }
        let mime = (manifestMimeType ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch mime {
        case Self.btsMimeType:
            let parsed: TidalBTSManifest
            do {
                parsed = try JSONDecoder().decode(TidalBTSManifest.self, from: raw)
            } catch {
                throw ProviderError.decoding("TIDAL direct manifest is not valid JSON")
            }
            let encryption = (parsed.encryptionType ?? "NONE")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let keyID = parsed.keyID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if (!encryption.isEmpty && encryption.uppercased() != "NONE") || !keyID.isEmpty {
                throw ProviderError.unavailable
            }
            guard let rawURL = (parsed.urls ?? []).first(where: {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) else {
                throw ProviderError.unavailable
            }
            let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmedURL) else {
                throw ProviderError.unavailable
            }
            let codec = parsed.codecs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return StreamInfo(
                url: url,
                headers: [:],
                codec: codec.isEmpty ? "flac" : codec,
                expiresAt: nil
            )
        case Self.dashMimeType:
            // Pass 4: DASH playback is deferred (DASH→HLS custom-scheme shim);
            // protected manifests (ContentProtection) are unplayable too.
            throw ProviderError.unavailable
        default:
            throw ProviderError.unavailable
        }
    }
}

/// JSON payload inside an `application/vnd.tidal.bts` manifest (Go `btsManifest`).
struct TidalBTSManifest: Decodable, Equatable, Sendable {
    let urls: [String]?
    let codecs: String?
    let encryptionType: String?
    let keyID: String?

    enum CodingKeys: String, CodingKey {
        case urls
        case codecs
        case encryptionType
        case keyID = "keyId"
    }
}

// MARK: - Mapping to app models

extension TidalArtist {
    /// Comma-joined non-blank artist names (Go `artistLine`).
    static func line(_ artists: [TidalArtist]) -> String {
        artists.compactMap { artist -> String? in
            let trimmed = artist.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : artist.name
        }.joined(separator: ", ")
    }

    func toBrowseItem() -> BrowseItem {
        BrowseItem(
            id: TidalID.artist(id),
            kind: .artist,
            title: name,
            subtitle: nil,
            thumbnailURL: TidalID.coverURL(picture, size: 320),
            provider: .tidal
        )
    }
}

extension TidalAlbum {
    /// Album card: subtitle "Album" or "Album · YYYY".
    func toBrowseItem() -> BrowseItem {
        var subtitle = "Album"
        if let releaseDate, releaseDate.count >= 4 {
            subtitle += " · " + String(releaseDate.prefix(4))
        }
        return BrowseItem(
            id: TidalID.album(id),
            kind: .album,
            title: title,
            subtitle: subtitle,
            thumbnailURL: TidalID.coverURL(cover, size: 320),
            provider: .tidal
        )
    }
}

extension TidalPlaylist {
    /// Playlist card: subtitle "N tracks", cover from `squareImage` else
    /// `image` (Go `playlistCard`).
    func toBrowseItem() -> BrowseItem {
        BrowseItem(
            id: TidalID.playlist(uuid),
            kind: .playlist,
            title: title,
            subtitle: numberOfTracks.map { TidalID.trackCount($0) },
            thumbnailURL: TidalID.coverURL(squareImage ?? image, size: 320),
            provider: .tidal
        )
    }
}

extension TidalMix {
    func toBrowseItem() -> BrowseItem {
        BrowseItem(
            id: TidalID.mix(id ?? ""),
            kind: .playlist,
            title: title,
            subtitle: subTitle,
            thumbnailURL: TidalID.coverURL(image, size: 320),
            provider: .tidal
        )
    }
}

extension TidalTrack {
    /// Maps to the app `Track`:
    /// - id `tidal:track:<n>`
    /// - artists = non-blank artist names
    /// - artistID `tidal:artist:<first.id>` (nil when there are no artists)
    /// - album / albumID from `album{id,title}` (album "" when the title is
    ///   blank, albumID still set)
    /// - duration = seconds, thumbnail = cover 320, source `.tidal`
    func toTrack() -> Track {
        let artistList = artists ?? []
        let names = artistList.compactMap { artist -> String? in
            artist.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : artist.name
        }
        let firstArtistID = artistList.first.map { TidalID.artist($0.id) }
        var albumTitle = ""
        var albumID: String?
        var thumbnail: String?
        if let album {
            if !album.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                albumTitle = album.title
            }
            albumID = TidalID.album(album.id)
            thumbnail = TidalID.coverString(album.cover, size: 320)
        }
        return Track(
            id: TidalID.track(id),
            title: title,
            artists: names,
            artistID: firstArtistID,
            album: albumTitle,
            albumID: albumID,
            duration: Double(max(0, duration ?? 0)),
            thumbnailURL: thumbnail,
            source: .tidal
        )
    }

    /// "song" card for home shelves.
    func toSongBrowseItem() -> BrowseItem {
        toTrack().toSongBrowseItem()
    }
}

extension Track {
    /// Song card (`BrowseItemKind.song`) with the artists line as subtitle.
    func toSongBrowseItem() -> BrowseItem {
        let subtitle = artists.isEmpty ? nil : artists.joined(separator: ", ")
        return BrowseItem(
            id: id,
            kind: .song,
            title: title,
            subtitle: subtitle,
            thumbnailURL: thumbnailURL.flatMap { URL(string: $0) },
            provider: source
        )
    }
}

// MARK: - Search continuation token

/// Continuation token for TIDAL track search: base64url JSON
/// `{ "query": ..., "offset": ... }`.
struct TidalSearchToken: Codable, Equatable, Sendable {
    let query: String
    let offset: Int

    static func encodeToken(_ token: TidalSearchToken) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(token) else { return nil }
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeToken(_ raw: String) -> TidalSearchToken? {
        guard !raw.isEmpty else { return nil }
        var base64 = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return try? JSONDecoder().decode(TidalSearchToken.self, from: data)
    }
}
