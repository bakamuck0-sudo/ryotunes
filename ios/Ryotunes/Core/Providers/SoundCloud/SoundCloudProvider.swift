import Foundation

/// Continuation token for SoundCloud search, encoded as base64url JSON
/// `{ "kind": "tracks"|"playlists"|"artists", "query": ..., "offset": ... }`
/// (mirrors Go `searchToken` in `internal/provider/soundcloud/soundcloud.go`).
struct SoundCloudSearchToken: Codable, Equatable, Sendable {
    let kind: String
    let query: String
    let offset: Int
}

/// SoundCloud provider.
///
/// Implements the catalogue surface (home shelves, kind-filtered search with
/// continuation, track/playlist/system-playlist/artist pages, related tracks
/// and fresh HLS stream resolution) plus the pass-3 account features:
/// `library()` (likes, playlists, albums) and `rate(trackID:rating:)` require
/// a valid `SoundCloudAuth` and throw `.signInRequired` when signed out.
///
/// Mirrors Go `internal/provider/soundcloud/soundcloud.go`.
final class SoundCloudProvider: MusicProvider, Sendable {

    let id: ProviderID = .soundcloud
    let supportedSearchKinds: [SearchKind] = [.tracks, .playlists, .artists]
    private let client: SoundCloudClient
    /// Resolves the current SoundCloud authorization; nil for guest-only
    /// providers (the client then enforces sign-in on personal calls).
    private let auth: (@Sendable () async -> SoundCloudAuth?)?

    // MARK: - Init

    /// Injectable initializer for tests.
    init(client: SoundCloudClient, auth: (@Sendable () async -> SoundCloudAuth?)? = nil) {
        self.client = client
        self.auth = auth
    }

    /// Production initializer.
    ///
    /// - Parameters:
    ///   - settings: When provided, the discovered `client_id` is persisted
    ///     under `soundcloud_client_id` and reused across launches. When nil,
    ///     the id is cached in memory only.
    ///   - session: Injectable `URLSession` (tests); defaults to ephemeral
    ///     sessions with a 60 s timeout.
    ///   - auth: Resolves the current `SoundCloudAuth` (e.g.
    ///     `SoundCloudAuthController.validAuth()`), nil when signed out.
    ///   - onAuthRejected: Called when SoundCloud refuses the stored token
    ///     (401/403 on a request that carried it), e.g.
    ///     `SoundCloudAuthController.handleRejected()`.
    ///   - webAction: Optional browser-context transport for `rate` writes
    ///     (hidden `WKWebView` fetch carrying the session/DataDome cookies);
    ///     passed through to `SoundCloudClient`.
    convenience init(
        settings: SettingsStore? = nil,
        session: URLSession? = nil,
        auth: (@Sendable () async -> SoundCloudAuth?)? = nil,
        onAuthRejected: (@Sendable () async -> Void)? = nil,
        webAction: (@Sendable (_ method: String, _ url: URL, _ token: String) async -> Int?)? = nil
    ) {
        let clientID = SoundCloudClientID(settings: settings, session: session)
        let client = SoundCloudClient(
            clientID: clientID,
            session: session,
            auth: auth,
            onAuthRejected: onAuthRejected,
            webAction: webAction
        )
        self.init(client: client, auth: auth)
    }

    // MARK: - Home

    /// SoundCloud discover shelves from `/mixed-selections?limit=20`.
    func home() async throws -> [Shelf] {
        let page: SCCollection<SCHomeSelection> = try await client.get("/mixed-selections", query: ["limit": "20"])
        var shelves: [Shelf] = []
        for (index, selection) in page.collection.enumerated() {
            var items: [BrowseItem] = []
            for item in selection.items {
                switch item.kind {
                case "playlist":
                    if let playlist = item.playlist {
                        items.append(playlist.toBrowseItem())
                    }
                case "system-playlist":
                    if let system = item.systemPlaylist, !system.permalink.isEmpty {
                        items.append(system.toBrowseItem())
                    }
                default:
                    break
                }
            }
            guard !items.isEmpty else { continue }
            let shelfID: String
            if !selection.urn.isEmpty {
                shelfID = selection.urn
            } else if !selection.title.isEmpty {
                shelfID = "selection:\(selection.title)"
            } else {
                shelfID = "selection:\(index)"
            }
            shelves.append(Shelf(id: shelfID, title: selection.title, items: items))
        }
        return shelves
    }

    // MARK: - Search

    /// Searches SoundCloud.
    ///
    /// - `tracks`: `GET /search/tracks` → mapped tracks, plus a continuation
    ///   token when the API reports `next_href`.
    /// - `playlists`: `GET /search/playlists` → playlist/album browse cards
    ///   (`SCPlaylist.toBrowseItem()`), paged while `next_href` exists.
    /// - `artists`: `GET /search/users` → artist browse cards
    ///   (`SCUser.toBrowseItem()`), paged while `next_href` exists.
    /// - `albums`: unsupported; returns an empty page without a request.
    func search(_ query: String, kind: SearchKind, offset: Int, limit: Int) async throws -> SearchPage {
        let safeOffset = max(0, offset)
        let safeLimit = max(1, limit)
        let params: [String: String] = [
            "q": query,
            "limit": String(safeLimit),
            "offset": String(safeOffset)
        ]

        switch kind {
        case .tracks:
            let page: SCCollection<SCTrack> = try await client.get("/search/tracks", query: params)
            let tracks = page.collection.map { $0.toTrack() }
            return SearchPage(
                tracks: tracks,
                next: searchToken(kind: .tracks, query: query, page: page.nextHref, count: tracks.count, offset: safeOffset)
            )

        case .playlists:
            let page: SCCollection<SCPlaylist> = try await client.get("/search/playlists", query: params)
            let items = page.collection
                .filter { $0.id > 0 && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map { $0.toBrowseItem() }
            return SearchPage(
                items: items,
                next: searchToken(kind: .playlists, query: query, page: page.nextHref, count: items.count, offset: safeOffset)
            )

        case .artists:
            let page: SCCollection<SCUser> = try await client.get("/search/users", query: params)
            let items = page.collection
                .filter { $0.id > 0 && !$0.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map { user -> BrowseItem in
                    let card = user.toBrowseItem()
                    return BrowseItem(
                        id: card.id,
                        kind: .artist,
                        title: card.title,
                        subtitle: "Artist",
                        thumbnailURL: card.thumbnailURL,
                        provider: .soundcloud
                    )
                }
            return SearchPage(
                items: items,
                next: searchToken(kind: .artists, query: query, page: page.nextHref, count: items.count, offset: safeOffset)
            )

        case .albums:
            return SearchPage()
        }
    }

    /// Continues a track, playlist or artist search from an opaque
    /// `SearchPage.next` token.
    func searchMore(_ token: String) async throws -> SearchPage {
        guard let decoded = Self.decodeSearchToken(token),
              let kind = SearchKind(rawValue: decoded.kind),
              kind == .tracks || kind == .playlists || kind == .artists else {
            throw ProviderError.decoding("Invalid SoundCloud search continuation")
        }
        return try await search(decoded.query, kind: kind, offset: decoded.offset, limit: 20)
    }

    /// Continuation token for a non-empty page whose response reported a
    /// next link; nil otherwise.
    private func searchToken(
        kind: SearchKind,
        query: String,
        page: String?,
        count: Int,
        offset: Int
    ) -> String? {
        guard page != nil, count > 0 else { return nil }
        let token = SoundCloudSearchToken(kind: kind.rawValue, query: query, offset: offset + count)
        return Self.encodeSearchToken(token)
    }

    // MARK: - Entities

    /// `GET /tracks/{id}` → `Track`.
    func track(id: String) async throws -> Track {
        let n = try SoundCloudID.parseNumeric(id, prefix: SoundCloudID.trackPrefix)
        let raw: SCTrack = try await client.get("/tracks/\(n)")
        return raw.toTrack()
    }

    /// Playlist (`sc:playlist:<n>` or `sc:playlist:<n>~<secret>`) or system
    /// playlist (`sc:system:<permalink>`, fetched from
    /// `/system-playlists/soundcloud%3Asystem-playlists%3A<permalink>`).
    /// Private/secret playlists carry a `secret_token` (`~<secret>` suffix)
    /// that is sent as the `secret_token` query parameter; without it the API
    /// answers 404. Embedded track stubs without a `user` are hydrated via
    /// `/tracks?ids=` in chunks of 50.
    func playlist(id: String) async throws -> PlaylistPage {
        if id.hasPrefix(SoundCloudID.systemPrefix) {
            let suffix = String(id.dropFirst(SoundCloudID.systemPrefix.count))
            guard !suffix.isEmpty,
                  !suffix.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }) else {
                throw ProviderError.notFound
            }
            // SoundCloud's system-playlist permalink is the short slug
            // (e.g. "top-50"); the API path wants the fully qualified form.
            // Accept an already-qualified id too so both shapes work.
            let fullPermalink: String
            if suffix.hasPrefix("soundcloud:system-playlists:") {
                fullPermalink = suffix
            } else {
                fullPermalink = "soundcloud:system-playlists:" + suffix
            }
            let encoded = SoundCloudClient.percentEncodeQuery(fullPermalink)
            let raw: SCSystemPlaylist = try await client.get("/system-playlists/" + encoded)
            let tracks = try await hydrate(raw.tracks)
            return raw.toPlaylistPage(tracks: tracks)
        }
        let parsed = try SoundCloudID.parsePlaylistID(id)
        var query: [String: String] = [:]
        if let secret = parsed.secret {
            query["secret_token"] = secret
        }
        let raw: SCPlaylist = try await client.get("/playlists/\(parsed.number)", query: query)
        let tracks = try await hydrate(raw.tracks)
        let page = raw.toPlaylistPage(tracks: tracks)
        // Keep the requested secret on the page id even when the response
        // omitted `secret_token`, so reopening the page from its own id keeps
        // working for private playlists.
        if raw.secretToken == nil, let secret = parsed.secret {
            return PlaylistPage(
                id: SoundCloudID.playlist(raw.id, secret: secret),
                title: page.title,
                subtitle: page.subtitle,
                thumbnailURL: page.thumbnailURL,
                tracks: page.tracks
            )
        }
        return page
    }

    /// Artist page: `/users/{id}` plus `/tracks`, `/albums` and
    /// `/playlists_without_albums`. Only the profile is required; the
    /// secondary lists degrade to empty when their requests fail.
    func artist(id: String) async throws -> ArtistPage {
        let n = try SoundCloudID.parseNumeric(id, prefix: SoundCloudID.userPrefix)
        let profile: SCUser = try await client.get("/users/\(n)")
        let tracksPage: SCCollection<SCTrack>? = try? await client.get(
            "/users/\(n)/tracks",
            query: ["limit": "20", "offset": "0"]
        )
        let albumsPage: SCCollection<SCPlaylist>? = try? await client.get(
            "/users/\(n)/albums",
            query: ["limit": "50"]
        )
        let playlistsPage: SCCollection<SCPlaylist>? = try? await client.get(
            "/users/\(n)/playlists_without_albums",
            query: ["limit": "50"]
        )
        return ArtistPage(
            id: SoundCloudID.user(n),
            name: profile.username,
            thumbnailURL: SoundCloudID.artworkURL(profile.avatarURL),
            topTracks: (tracksPage?.collection ?? []).map { $0.toTrack() },
            albums: (albumsPage?.collection ?? []).map { $0.toBrowseItem() },
            playlists: (playlistsPage?.collection ?? []).map { $0.toBrowseItem() }
        )
    }

    /// Related tracks from `/tracks/{id}/related?limit=20`.
    func related(trackID: String) async throws -> [Track] {
        let n = try SoundCloudID.parseNumeric(trackID, prefix: SoundCloudID.trackPrefix)
        let page: SCCollection<SCTrack> = try await client.get("/tracks/\(n)/related", query: ["limit": "20"])
        return page.collection.map { $0.toTrack() }
    }

    // MARK: - Playback

    /// Resolves a fresh guest HLS stream for a SoundCloud track.
    func resolveStream(_ track: Track) async throws -> StreamInfo {
        let n = try SoundCloudID.parseNumeric(track.id, prefix: SoundCloudID.trackPrefix)
        return try await client.resolveStream(trackID: n)
    }

    // MARK: - Account (pass 3)

    /// The signed-in user's likes, playlists and albums.
    ///
    /// Requires a valid SoundCloud authorization; signed-out callers get
    /// `.signInRequired`. When this provider holds an auth closure it is
    /// checked first; otherwise the client enforces sign-in on the personal
    /// requests it makes.
    func library() async throws -> LibrarySnapshot {
        try await ensureSignedIn()
        return try await client.library()
    }

    /// Likes (`.liked`) or unlikes (`.none`) a track; `.disliked` is
    /// unsupported (SoundCloud has no dislike API). Requires sign-in.
    func rate(trackID: String, rating: Rating) async throws {
        try await ensureSignedIn()
        let n = try SoundCloudID.parseNumeric(trackID, prefix: SoundCloudID.trackPrefix)
        try await client.rate(trackID: String(n), rating: rating)
    }

    /// When an auth resolver is attached, reject signed-out or expired
    /// sessions before any network work. Without one, the client's personal
    /// requests enforce sign-in themselves.
    private func ensureSignedIn() async throws {
        guard let auth else { return }
        guard let current = await auth(), current.isValid() else {
            throw ProviderError.signInRequired
        }
    }

    // MARK: - Playlist hydration

    /// Hydrates playlist track stubs that lack an embedded `user` by fetching
    /// `GET /tracks?ids=...` in chunks of 50, preserving playlist order and
    /// dropping tracks SoundCloud no longer returns (mirrors Go `hydrate`).
    private func hydrate(_ existing: [SCTrack]) async throws -> [SCTrack] {
        guard !existing.isEmpty else { return [] }

        var byID: [Int64: SCTrack] = [:]
        var order: [Int64] = []
        var missing: [Int64] = []
        var seenMissing = Set<Int64>()

        for track in existing {
            order.append(track.id)
            if track.user != nil {
                byID[track.id] = track
            } else if track.id > 0, seenMissing.insert(track.id).inserted {
                missing.append(track.id)
            }
        }

        var start = 0
        while start < missing.count {
            let end = min(start + 50, missing.count)
            let ids = missing[start..<end].map { String($0) }.joined(separator: ",")
            let rows: [SCNullable<SCTrack>] = try await client.get("/tracks", query: ["ids": ids])
            for row in rows {
                if let track = row.value {
                    byID[track.id] = track
                }
            }
            start = end
        }

        return order.compactMap { byID[$0] }
    }

    // MARK: - Search continuation token

    static func encodeSearchToken(_ token: SoundCloudSearchToken) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(token) else { return nil }
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeSearchToken(_ raw: String) -> SoundCloudSearchToken? {
        guard !raw.isEmpty else { return nil }
        var base64 = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return try? JSONDecoder().decode(SoundCloudSearchToken.self, from: data)
    }
}
