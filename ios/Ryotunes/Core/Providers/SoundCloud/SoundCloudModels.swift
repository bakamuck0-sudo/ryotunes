import Foundation

// MARK: - Tolerant decoding helpers
//
// SoundCloud's api-v2 responses omit optional fields freely and sometimes
// carry `null` where a list item is expected. Every struct below decodes
// tolerantly: missing or mistyped scalar fields fall back to sensible
// defaults (0 / "" / nil) instead of failing the whole response.

/// Decodes a wrapped value as `nil` instead of throwing when the element is
/// `null` or malformed, so one bad array entry cannot fail a whole page.
struct SCNullable<Wrapped: Decodable & Sendable>: Decodable, Sendable {
    let value: Wrapped?

    init(from decoder: Decoder) throws {
        value = try? Wrapped(from: decoder)
    }
}

private func scOptionalInt64<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Int64? {
    if let value = (try? container.decodeIfPresent(Int64.self, forKey: key)) ?? nil {
        return value
    }
    if let text = (try? container.decodeIfPresent(String.self, forKey: key)) ?? nil, let value = Int64(text) {
        return value
    }
    return nil
}

private func scInt64<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K, default defaultValue: Int64 = 0) -> Int64 {
    scOptionalInt64(container, key) ?? defaultValue
}

private func scString<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K, default defaultValue: String = "") -> String {
    ((try? container.decodeIfPresent(String.self, forKey: key)) ?? nil) ?? defaultValue
}

private func scOptionalString<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> String? {
    (try? container.decodeIfPresent(String.self, forKey: key)) ?? nil
}

private func scBool<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K, default defaultValue: Bool = false) -> Bool {
    ((try? container.decodeIfPresent(Bool.self, forKey: key)) ?? nil) ?? defaultValue
}

// MARK: - Raw API models (mirrors internal/provider/soundcloud/models.go)

/// Embedded user reference on tracks, playlists and albums.
struct SCUserRef: Decodable, Sendable, Hashable {
    let id: Int64
    let username: String
    let permalink: String
    let avatarURL: String?

    init(id: Int64, username: String = "", permalink: String = "", avatarURL: String? = nil) {
        self.id = id
        self.username = username
        self.permalink = permalink
        self.avatarURL = avatarURL
    }

    private enum CodingKeys: String, CodingKey {
        case id, username, permalink
        case avatarURL = "avatar_url"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = scInt64(c, .id)
        username = scString(c, .username)
        permalink = scString(c, .permalink)
        avatarURL = scOptionalString(c, .avatarURL)
    }
}

/// Full user profile returned by `/users/{id}`.
struct SCUser: Decodable, Sendable {
    let id: Int64
    let username: String
    let fullName: String?
    let permalink: String
    let avatarURL: String?
    let followersCount: Int64
    let trackCount: Int64
    let city: String?
    let country: String?
    let countryCode: String?
    let description: String?
    let verified: Bool

    private enum CodingKeys: String, CodingKey {
        case id, username, permalink, city, country, description, verified
        case fullName = "full_name"
        case avatarURL = "avatar_url"
        case followersCount = "followers_count"
        case trackCount = "track_count"
        case countryCode = "country_code"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = scInt64(c, .id)
        username = scString(c, .username)
        fullName = scOptionalString(c, .fullName)
        permalink = scString(c, .permalink)
        avatarURL = scOptionalString(c, .avatarURL)
        followersCount = scInt64(c, .followersCount)
        trackCount = scInt64(c, .trackCount)
        city = scOptionalString(c, .city)
        country = scOptionalString(c, .country)
        countryCode = scOptionalString(c, .countryCode)
        description = scOptionalString(c, .description)
        verified = scBool(c, .verified)
    }
}

struct SCFormat: Decodable, Sendable, Equatable {
    /// `format.protocol` (`hls`, `progressive`, `cbc-encrypted-hls`, ...).
    let protocolName: String
    let mimeType: String

    init(protocolName: String = "", mimeType: String = "") {
        self.protocolName = protocolName
        self.mimeType = mimeType
    }

    private enum CodingKeys: String, CodingKey {
        case protocolName = "protocol"
        case mimeType = "mime_type"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolName = scString(c, .protocolName)
        mimeType = scString(c, .mimeType)
    }
}

struct SCTranscoding: Decodable, Sendable, Equatable {
    let url: String
    let preset: String?
    let quality: String?
    let format: SCFormat

    init(url: String, preset: String? = nil, quality: String? = nil, format: SCFormat) {
        self.url = url
        self.preset = preset
        self.quality = quality
        self.format = format
    }

    private enum CodingKeys: String, CodingKey {
        case url, preset, quality, format
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = scString(c, .url)
        preset = scOptionalString(c, .preset)
        quality = scOptionalString(c, .quality)
        format = ((try? c.decodeIfPresent(SCFormat.self, forKey: .format)) ?? nil) ?? SCFormat()
    }
}

/// The `media` envelope of a track.
struct SCMedia: Decodable, Sendable {
    let transcodings: [SCTranscoding]

    private enum CodingKeys: String, CodingKey {
        case transcodings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decodeIfPresent([SCNullable<SCTranscoding>].self, forKey: .transcodings)) ?? nil
        transcodings = (raw ?? []).compactMap(\.value)
    }
}

/// A SoundCloud track. `user` is absent on the stubs embedded in playlists;
/// the provider hydrates those through `GET /tracks?ids=`.
struct SCTrack: Decodable, Sendable {
    let id: Int64
    let kind: String
    let title: String
    let user: SCUserRef?
    let duration: Int64
    let artworkURL: String?
    let genre: String?
    let playbackCount: Int64?
    let likesCount: Int64?
    let createdAt: String?
    let permalinkURL: String
    let waveformURL: String?
    let trackAuthorization: String?
    let transcodings: [SCTranscoding]
    let description: String?

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, user, duration, genre, description, media
        case artworkURL = "artwork_url"
        case playbackCount = "playback_count"
        case likesCount = "likes_count"
        case createdAt = "created_at"
        case permalinkURL = "permalink_url"
        case waveformURL = "waveform_url"
        case trackAuthorization = "track_authorization"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = scInt64(c, .id)
        kind = scString(c, .kind)
        title = scString(c, .title)
        user = (try? c.decodeIfPresent(SCUserRef.self, forKey: .user)) ?? nil
        duration = scInt64(c, .duration)
        artworkURL = scOptionalString(c, .artworkURL)
        genre = scOptionalString(c, .genre)
        playbackCount = scOptionalInt64(c, .playbackCount)
        likesCount = scOptionalInt64(c, .likesCount)
        createdAt = scOptionalString(c, .createdAt)
        permalinkURL = scString(c, .permalinkURL)
        waveformURL = scOptionalString(c, .waveformURL)
        trackAuthorization = scOptionalString(c, .trackAuthorization)
        let media = (try? c.decodeIfPresent(SCMedia.self, forKey: .media)) ?? nil
        transcodings = media?.transcodings ?? []
        description = scOptionalString(c, .description)
    }
}

/// A SoundCloud playlist or album (`is_album` marks albums).
struct SCPlaylist: Decodable, Sendable {
    let id: Int64
    let kind: String
    let title: String
    let user: SCUserRef?
    let artworkURL: String?
    let isAlbum: Bool
    let setType: String?
    let trackCount: Int64
    let releaseDate: String?
    let duration: Int64
    let description: String?
    /// Secret token of a private/secret playlist (`"s-..."`); required as the
    /// `secret_token` query parameter to fetch the playlist, otherwise the
    /// API answers 404. Empty/blank values decode as nil.
    let secretToken: String?
    let tracks: [SCTrack]

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, user, duration, description, tracks
        case artworkURL = "artwork_url"
        case isAlbum = "is_album"
        case setType = "set_type"
        case trackCount = "track_count"
        case releaseDate = "release_date"
        case secretToken = "secret_token"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = scInt64(c, .id)
        kind = scString(c, .kind)
        title = scString(c, .title)
        user = (try? c.decodeIfPresent(SCUserRef.self, forKey: .user)) ?? nil
        artworkURL = scOptionalString(c, .artworkURL)
        isAlbum = scBool(c, .isAlbum)
        setType = scOptionalString(c, .setType)
        let rawTracks = (try? c.decodeIfPresent([SCNullable<SCTrack>].self, forKey: .tracks)) ?? nil
        let decodedTracks = (rawTracks ?? []).compactMap(\.value)
        tracks = decodedTracks
        // When track_count is absent, fall back to the embedded track list.
        trackCount = scOptionalInt64(c, .trackCount) ?? Int64(decodedTracks.count)
        releaseDate = scOptionalString(c, .releaseDate)
        duration = scInt64(c, .duration)
        description = scOptionalString(c, .description)
        if let secret = scOptionalString(c, .secretToken),
           !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            secretToken = secret
        } else {
            secretToken = nil
        }
    }
}

/// A SoundCloud editorial/system playlist (charts, moods, ...).
struct SCSystemPlaylist: Decodable, Sendable {
    let urn: String
    let kind: String
    let permalink: String
    let title: String
    let shortTitle: String
    let description: String?
    let calculatedArtworkURL: String?
    let artworkURL: String?
    let trackCount: Int64?
    let tracks: [SCTrack]

    private enum CodingKeys: String, CodingKey {
        case urn, kind, permalink, title, description, tracks
        case shortTitle = "short_title"
        case calculatedArtworkURL = "calculated_artwork_url"
        case artworkURL = "artwork_url"
        case trackCount = "track_count"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        urn = scString(c, .urn)
        kind = scString(c, .kind)
        permalink = scString(c, .permalink)
        title = scString(c, .title)
        shortTitle = scString(c, .shortTitle)
        description = scOptionalString(c, .description)
        calculatedArtworkURL = scOptionalString(c, .calculatedArtworkURL)
        artworkURL = scOptionalString(c, .artworkURL)
        trackCount = scOptionalInt64(c, .trackCount)
        let rawTracks = (try? c.decodeIfPresent([SCNullable<SCTrack>].self, forKey: .tracks)) ?? nil
        tracks = (rawTracks ?? []).compactMap(\.value)
    }
}

/// A page of results: `{ "collection": [...], "next_href": "..." }`.
struct SCCollection<Item: Decodable & Sendable>: Decodable, Sendable {
    let collection: [Item]
    let nextHref: String?

    private enum CodingKeys: String, CodingKey {
        case collection
        case nextHref = "next_href"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decodeIfPresent([SCNullable<Item>].self, forKey: .collection)) ?? nil
        collection = (raw ?? []).compactMap(\.value)
        nextHref = scOptionalString(c, .nextHref)
    }
}

/// One entry of a `/mixed-selections` shelf: either a playlist or a system
/// playlist; other kinds (tracks, ...) are carried with nil payloads and
/// skipped by the provider.
struct SCHomeItem: Decodable, Sendable {
    let kind: String
    let playlist: SCPlaylist?
    let systemPlaylist: SCSystemPlaylist?

    private enum KindKey: String, CodingKey {
        case kind
    }

    init(from decoder: Decoder) throws {
        let probe = try decoder.container(keyedBy: KindKey.self)
        let kind = ((try? probe.decodeIfPresent(String.self, forKey: .kind)) ?? nil) ?? ""
        self.kind = kind
        switch kind {
        case "playlist":
            playlist = try? SCPlaylist(from: decoder)
            systemPlaylist = nil
        case "system-playlist":
            playlist = nil
            systemPlaylist = try? SCSystemPlaylist(from: decoder)
        default:
            playlist = nil
            systemPlaylist = nil
        }
    }
}

/// One shelf of `/mixed-selections`: `{ "urn": ..., "title": ..., "items": { "collection": [...] } }`.
struct SCHomeSelection: Decodable, Sendable {
    let urn: String
    let title: String
    let items: [SCHomeItem]

    private enum CodingKeys: String, CodingKey {
        case urn, title, items
    }

    private enum ItemsKeys: String, CodingKey {
        case collection
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        urn = scString(c, .urn)
        title = scString(c, .title)
        var decoded: [SCHomeItem] = []
        if let itemsContainer = (try? c.nestedContainer(keyedBy: ItemsKeys.self, forKey: .items)) ?? nil {
            let raw = (try? itemsContainer.decodeIfPresent([SCNullable<SCHomeItem>].self, forKey: .collection)) ?? nil
            decoded = (raw ?? []).compactMap(\.value)
        }
        items = decoded
    }
}

/// One entry of a likes collection: usually `{ "track": {...} }`, sometimes a
/// bare track object.
struct SCLikeEntry: Decodable, Sendable {
    let track: SCTrack?

    private enum CodingKeys: String, CodingKey {
        case track
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let envelope = (try? c.decodeIfPresent(SCTrack.self, forKey: .track)) ?? nil {
            track = envelope
            return
        }
        if let direct = try? SCTrack(from: decoder), direct.id > 0 {
            track = direct
            return
        }
        track = nil
    }
}

/// `/users/{id}/likes` response envelope (used from pass 3 sign-in on).
struct SCLibraryLikes: Decodable, Sendable {
    let collection: [SCLikeEntry]
    let nextHref: String?

    private enum CodingKeys: String, CodingKey {
        case collection
        case nextHref = "next_href"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? c.decodeIfPresent([SCNullable<SCLikeEntry>].self, forKey: .collection)) ?? nil
        collection = (raw ?? []).compactMap(\.value)
        nextHref = scOptionalString(c, .nextHref)
    }

    /// Liked tracks in API order.
    var tracks: [SCTrack] {
        collection.compactMap(\.track)
    }
}

/// Response of a transcoding URL request: `{ "url": "https://..." }`.
struct SCResolvedStream: Decodable, Sendable {
    let url: String

    private enum CodingKeys: String, CodingKey {
        case url
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = scString(c, .url)
    }
}

// MARK: - Provider-qualified ids

/// SoundCloud id prefixes, matching Go `internal/provider/soundcloud/models.go`.
enum SoundCloudID {
    static let trackPrefix = "sc:track:"
    static let userPrefix = "sc:user:"
    static let playlistPrefix = "sc:playlist:"
    static let systemPrefix = "sc:system:"

    static func track(_ n: Int64) -> String { trackPrefix + String(n) }
    static func user(_ n: Int64) -> String { userPrefix + String(n) }
    /// `sc:playlist:<n>` for public playlists, `sc:playlist:<n>~<secret>`
    /// when the playlist carries a `secret_token`.
    static func playlist(_ n: Int64, secret: String? = nil) -> String {
        let base = playlistPrefix + String(n)
        guard let secret, !secret.isEmpty else { return base }
        return base + "~" + secret
    }
    static func system(_ permalink: String) -> String { systemPrefix + permalink }

    /// Parses `sc:playlist:<n>` or `sc:playlist:<n>~<secret>` into the numeric
    /// playlist id and the optional `secret_token`. The numeric part follows
    /// `parseNumeric` rules; a present secret must be non-empty and free of
    /// whitespace/control characters. Any malformed id throws `.notFound`.
    static func parsePlaylistID(_ id: String) throws -> (number: Int64, secret: String?) {
        guard id.hasPrefix(playlistPrefix) else { throw ProviderError.notFound }
        let remainder = String(id.dropFirst(playlistPrefix.count))
        let parts = remainder.split(separator: "~", maxSplits: 1, omittingEmptySubsequences: false)
        let numericPart = String(parts[0])
        let number = try parseNumeric(playlistPrefix + numericPart, prefix: playlistPrefix)
        guard parts.count > 1 else {
            return (number, nil)
        }
        let secret = String(parts[1])
        guard !secret.isEmpty,
              !secret.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }) else {
            throw ProviderError.notFound
        }
        return (number, secret)
    }

    /// Strips `prefix` and parses a positive base-10 integer; a missing
    /// prefix, empty/non-digit body, overflow or zero throws `.notFound`.
    static func parseNumeric(_ id: String, prefix: String) throws -> Int64 {
        guard id.hasPrefix(prefix) else { throw ProviderError.notFound }
        let raw = String(id.dropFirst(prefix.count))
        guard !raw.isEmpty,
              raw.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
              let value = Int64(raw),
              value > 0 else {
            throw ProviderError.notFound
        }
        return value
    }

    /// Upgrades a SoundCloud artwork URL by replacing the first `-large.` with
    /// `-t500x500.`; URLs without `-large.` are returned unchanged. Blank or
    /// whitespace-only strings become nil (mirrors Go `artwork`).
    static func artwork(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let range = trimmed.range(of: "-large.", options: .literal) {
            return trimmed.replacingCharacters(in: range, with: "-t500x500.")
        }
        return trimmed
    }

    static func artworkURL(_ raw: String?) -> URL? {
        artwork(raw).flatMap { URL(string: $0) }
    }

    static func trackCount(_ count: Int64) -> String {
        count == 1 ? "1 track" : "\(count) tracks"
    }
}

// MARK: - Mapping to app models

extension SCTrack {
    /// Maps to the app `Track`:
    /// id `sc:track:<n>`, artists `[user.username]`, artistID `sc:user:<id>`,
    /// album `""`, duration `ms / 1000`, thumbnail `artwork_url ?? user.avatar_url`
    /// with `-large.` upgraded, source `.soundcloud`.
    func toTrack() -> Track {
        var artists: [String] = []
        var artistID: String?
        var thumbnail = SoundCloudID.artwork(artworkURL)
        if let user {
            if !user.username.isEmpty {
                artists = [user.username]
            }
            if user.id > 0 {
                artistID = SoundCloudID.user(user.id)
            }
            if thumbnail == nil {
                thumbnail = SoundCloudID.artwork(user.avatarURL)
            }
        }
        return Track(
            id: SoundCloudID.track(id),
            title: title,
            artists: artists,
            artistID: artistID,
            album: "",
            duration: Double(max(0, duration)) / 1000.0,
            thumbnailURL: thumbnail,
            source: .soundcloud
        )
    }

    /// Maps a track to a browse card (`kind == .song`).
    func toBrowseItem() -> BrowseItem {
        let mapped = toTrack()
        return BrowseItem(
            id: mapped.id,
            kind: .song,
            title: mapped.title,
            subtitle: mapped.artists.isEmpty ? nil : mapped.artists.joined(separator: ", "),
            thumbnailURL: mapped.thumbnailURL.flatMap { URL(string: $0) },
            provider: .soundcloud
        )
    }
}

extension SCPlaylist {
    /// `"<owner> · <n> tracks"`, or just `"<n> tracks"` without an owner.
    var playlistSubtitle: String {
        let owner = user?.username ?? ""
        let count = SoundCloudID.trackCount(trackCount)
        if owner.isEmpty { return count }
        return owner + " · " + count
    }

    /// Playlist or album browse card (albums get `"Album · YYYY"` when a
    /// release date is present, mirroring Go `playlistCard`).
    func toBrowseItem() -> BrowseItem {
        let kind: BrowseItemKind = isAlbum ? .album : .playlist
        let subtitle: String
        if isAlbum {
            var text = "Album"
            if let releaseDate, releaseDate.count >= 4 {
                text += " · " + String(releaseDate.prefix(4))
            }
            subtitle = text
        } else {
            subtitle = playlistSubtitle
        }
        return BrowseItem(
            id: SoundCloudID.playlist(id, secret: secretToken),
            kind: kind,
            title: title,
            subtitle: subtitle,
            thumbnailURL: SoundCloudID.artworkURL(artworkURL),
            provider: .soundcloud
        )
    }

    /// Full playlist page from the hydrated track list.
    func toPlaylistPage(tracks: [SCTrack]) -> PlaylistPage {
        PlaylistPage(
            id: SoundCloudID.playlist(id, secret: secretToken),
            title: title,
            subtitle: playlistSubtitle,
            thumbnailURL: SoundCloudID.artworkURL(artworkURL),
            tracks: tracks.map { $0.toTrack() }
        )
    }
}

extension SCSystemPlaylist {
    /// Short title when present, else the full title.
    var displayTitle: String {
        shortTitle.isEmpty ? title : shortTitle
    }

    var resolvedThumbnailURL: URL? {
        SoundCloudID.artworkURL(calculatedArtworkURL) ?? SoundCloudID.artworkURL(artworkURL)
    }

    /// System playlists are shown as playlists with a `"Trending · N tracks"`
    /// subtitle (mirrors Go `systemCard`).
    func toBrowseItem() -> BrowseItem {
        let count = trackCount ?? Int64(tracks.count)
        return BrowseItem(
            id: SoundCloudID.system(permalink),
            kind: .playlist,
            title: displayTitle,
            subtitle: "Trending · " + SoundCloudID.trackCount(count),
            thumbnailURL: resolvedThumbnailURL,
            provider: .soundcloud
        )
    }

    /// Full playlist page from the hydrated track list; subtitle `"SoundCloud"`.
    func toPlaylistPage(tracks: [SCTrack]) -> PlaylistPage {
        PlaylistPage(
            id: SoundCloudID.system(permalink),
            title: title,
            subtitle: "SoundCloud",
            thumbnailURL: resolvedThumbnailURL,
            tracks: tracks.map { $0.toTrack() }
        )
    }
}

extension SCUser {
    /// Artist browse card (mirrors Go `userCard`).
    func toBrowseItem() -> BrowseItem {
        BrowseItem(
            id: SoundCloudID.user(id),
            kind: .artist,
            title: username,
            subtitle: nil,
            thumbnailURL: SoundCloudID.artworkURL(avatarURL),
            provider: .soundcloud
        )
    }
}
