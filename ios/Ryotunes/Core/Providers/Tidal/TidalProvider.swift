import Foundation

/// TIDAL provider.
///
/// Implements the pass-4 TIDAL surface over the v1 API: track search with a
/// continuation token, track/album/playlist/mix/artist pages, track radio,
/// BTS FLAC stream resolution, favorites/playlists library, rating and the
/// signed-in home shelves. Sign-in state comes from `TidalAuthController`
/// through the `auth`/`onAuthRejected`/`onPersist` closures; every catalogue
/// call requires a reusable auth (signed out → `.signInRequired`), `home()`
/// returns `[]` when signed out, and DASH playback is rejected as
/// `.unavailable` in pass 4.
///
/// Mirrors Go `internal/provider/tidal/{tidal.go,stream.go}`.
final class TidalProvider: MusicProvider, Sendable {

    let id: ProviderID = .tidal
    let supportedSearchKinds: [SearchKind] = [.tracks, .albums, .artists, .playlists]
    private let client: TidalClient
    /// Resolves the current TIDAL auth (nil when signed out). When nil, the
    /// client's own auth closure enforces sign-in on every request.
    private let auth: (@Sendable () async -> TidalAuth?)?

    // MARK: - Init

    /// Injectable initializer for tests.
    init(client: TidalClient, auth: (@Sendable () async -> TidalAuth?)? = nil) {
        self.client = client
        self.auth = auth
    }

    /// Production initializer.
    ///
    /// - Parameters:
    ///   - settings: Backing settings for the persisted `tidal_auth` blob.
    ///     When `auth` is nil, the provider resolves its session from
    ///     `settings` (`TidalAuthController.loadAuth(from:)`) on every call,
    ///     so a provider built with only `settings:` is not permanently
    ///     signed out.
    ///   - session: Injectable `URLSession` (tests); defaults to an ephemeral
    ///     60 s session.
    ///   - auth: Resolves the current `TidalAuth`, e.g.
    ///     `TidalAuthController.currentAuth()`; takes priority over
    ///     `settings`.
    ///   - onAuthRejected: Called when TIDAL rejects the refresh token
    ///     (`invalid_grant`/`access_denied`), e.g. `handleRejected()`.
    ///   - onPersist: Called with the rotated auth after a refresh, e.g.
    ///     `persist(_:)`.
    convenience init(
        settings: SettingsStore? = nil,
        session: URLSession? = nil,
        auth: (@Sendable () async -> TidalAuth?)? = nil,
        onAuthRejected: (@Sendable () async -> Void)? = nil,
        onPersist: (@Sendable (TidalAuth) async -> Void)? = nil
    ) {
        let resolveAuth: @Sendable () async -> TidalAuth?
        if let auth {
            resolveAuth = auth
        } else if let settings {
            resolveAuth = { TidalAuthController.loadAuth(from: settings) }
        } else {
            resolveAuth = { nil }
        }
        let rejectedHandler: @Sendable () async -> Void
        if let onAuthRejected {
            rejectedHandler = onAuthRejected
        } else {
            rejectedHandler = {}
        }
        let persistHandler: @Sendable (TidalAuth) async -> Void
        if let onPersist {
            persistHandler = onPersist
        } else {
            persistHandler = { _ in }
        }
        let client = TidalClient(
            auth: resolveAuth,
            onAuthRejected: rejectedHandler,
            onPersist: persistHandler,
            session: session
        )
        self.init(client: client, auth: auth)
    }

    // MARK: - Home

    /// Signed out → `[]`. Signed in → shelves built from `library()` ("Your
    /// playlists", "Your tracks" as `.song` cards, "Your albums") plus "Mixes
    /// for you" from `/pages/home?deviceType=BROWSER`.
    func home() async throws -> [Shelf] {
        guard await isSignedIn() else { return [] }
        let library = try await library()
        var shelves: [Shelf] = []
        if !library.playlists.isEmpty {
            shelves.append(Shelf(id: "tidal:home:playlists", title: "Your playlists", items: library.playlists))
        }
        if !library.likedTracks.isEmpty {
            shelves.append(Shelf(
                id: "tidal:home:tracks",
                title: "Your tracks",
                items: library.likedTracks.map { $0.toSongBrowseItem() }
            ))
        }
        if !library.albums.isEmpty {
            shelves.append(Shelf(id: "tidal:home:albums", title: "Your albums", items: library.albums))
        }
        let mixes = try await homeMixes()
        if !mixes.isEmpty {
            shelves.append(Shelf(id: "tidal:home:mixes", title: "Mixes for you", items: mixes))
        }
        return shelves
    }

    private func isSignedIn() async -> Bool {
        if let auth {
            guard let current = await auth() else { return false }
            return current.isReusable
        }
        return await client.hasReusableAuth()
    }

    /// Walks the `/pages/home` JSON for mix entries (`mixId` or `id` +
    /// `title`, with `subTitle`/`image`), deduplicated by id (Go `homeMixes`).
    private func homeMixes() async throws -> [BrowseItem] {
        let root = try await client.getJSON("/pages/home", query: ["deviceType": "BROWSER"])
        var seen = Set<String>()
        var items: [BrowseItem] = []

        func walk(_ value: TidalJSONValue) {
            switch value {
            case .array(let children):
                for child in children {
                    walk(child)
                }
            case .object(let node):
                var id = node["id"]?.stringValue ?? ""
                let mixID = node["mixId"]?.stringValue ?? ""
                if !mixID.isEmpty {
                    id = mixID
                }
                let title = node["title"]?.stringValue ?? ""
                let type = (node["type"]?.stringValue ?? "").lowercased()
                let looksLikeMix = !mixID.isEmpty
                    || type.contains("mix")
                    || id.lowercased().contains("mix")
                if !id.isEmpty, !title.isEmpty, looksLikeMix, !seen.contains(id) {
                    seen.insert(id)
                    items.append(BrowseItem(
                        id: TidalID.mix(id),
                        kind: .playlist,
                        title: title,
                        subtitle: node["subTitle"]?.stringValue,
                        thumbnailURL: TidalID.coverURL(node["image"]?.stringValue, size: 320),
                        provider: .tidal
                    ))
                }
                // Object keys are walked in sorted order for deterministic output.
                for key in node.keys.sorted() {
                    if let child = node[key] {
                        walk(child)
                    }
                }
            default:
                break
            }
        }

        walk(root)
        return items
    }

    // MARK: - Search

    /// TIDAL search: `GET /search?query=&limit=&offset=`.
    ///
    /// `.tracks` returns tracks with a continuation token; card kinds
    /// (`.albums`, `.artists`, `.playlists`) map the same response to
    /// `BrowseItem` cards and never emit a continuation (mixed search is one
    /// page). Every kind requires a reusable auth.
    func search(_ query: String, kind: SearchKind, offset: Int, limit: Int) async throws -> SearchPage {
        switch kind {
        case .tracks:
            return try await searchTracks(query: query, offset: max(0, offset), limit: max(1, limit))
        case .albums, .artists, .playlists:
            return try await searchCards(query: query, kind: kind, offset: max(0, offset), limit: max(1, limit))
        }
    }

    /// Continues a track search from an opaque `SearchPage.next` token.
    func searchMore(_ token: String) async throws -> SearchPage {
        guard let decoded = TidalSearchToken.decodeToken(token), decoded.offset >= 0 else {
            throw ProviderError.decoding("Invalid TIDAL search continuation")
        }
        return try await searchTracks(query: decoded.query, offset: decoded.offset, limit: 20)
    }

    private func searchTracks(query: String, offset: Int, limit: Int) async throws -> SearchPage {
        let result: TidalSearchResults = try await client.get("/search", query: [
            "query": query,
            "limit": String(limit),
            "offset": String(offset)
        ])
        let tracks = (result.tracks?.items ?? []).map { $0.toTrack() }
        var next: String?
        if let total = result.tracks?.totalNumberOfItems, offset + tracks.count < total {
            next = TidalSearchToken.encodeToken(TidalSearchToken(query: query, offset: offset + tracks.count))
        }
        return SearchPage(tracks: tracks, next: next)
    }

    /// Card search for albums, artists or playlists from the same `/search`
    /// response (one page, no continuation).
    private func searchCards(query: String, kind: SearchKind, offset: Int, limit: Int) async throws -> SearchPage {
        let result: TidalSearchResults = try await client.get("/search", query: [
            "query": query,
            "limit": String(limit),
            "offset": String(offset)
        ])
        let items: [BrowseItem]
        switch kind {
        case .albums:
            items = (result.albums?.items ?? []).map { $0.toBrowseItem() }
        case .artists:
            items = (result.artists?.items ?? []).map { $0.toBrowseItem() }
        case .playlists:
            items = (result.playlists?.items ?? []).map { $0.toBrowseItem() }
        case .tracks:
            items = []
        }
        return SearchPage(items: items)
    }

    // MARK: - Entities

    /// `GET /tracks/{n}` → `Track`.
    func track(id: String) async throws -> Track {
        let n = try TidalID.parseNumeric(id, prefix: TidalID.trackPrefix)
        let raw: TidalTrack = try await client.get("/tracks/\(n)")
        return raw.toTrack()
    }

    /// Dispatches provider-qualified ids:
    /// - `tidal:album:<n>` → `/albums/{n}` + `/albums/{n}/tracks` (all pages)
    /// - `tidal:playlist:<uuid>` → `/playlists/{uuid}` + `/playlists/{uuid}/tracks`
    /// - `tidal:mix:<id>` → `/mixes/{id}` + `/mixes/{id}/items`
    func playlist(id: String) async throws -> PlaylistPage {
        if id.hasPrefix(TidalID.mixPrefix) {
            let mixID = try TidalID.parseString(id, prefix: TidalID.mixPrefix)
            return try await mixPage(mixID)
        }
        if id.hasPrefix(TidalID.albumPrefix) {
            let n = try TidalID.parseNumeric(id, prefix: TidalID.albumPrefix)
            return try await albumPage(n)
        }
        let uuid = try TidalID.parseString(id, prefix: TidalID.playlistPrefix)
        return try await playlistPage(uuid)
    }

    private func albumPage(_ n: UInt64) async throws -> PlaylistPage {
        let album: TidalAlbum = try await client.get("/albums/\(n)")
        let rawTracks = try await allTracks("/albums/\(n)/tracks")
        var subtitle = "Album"
        if let releaseDate = album.releaseDate, releaseDate.count >= 4 {
            subtitle += " · " + String(releaseDate.prefix(4))
        }
        let artistName = TidalArtist.line(album.artists ?? [])
        if !artistName.isEmpty {
            subtitle = artistName + " · " + subtitle
        }
        return PlaylistPage(
            id: TidalID.album(n),
            title: album.title,
            subtitle: subtitle,
            thumbnailURL: TidalID.coverURL(album.cover, size: 1280),
            tracks: rawTracks.map { $0.toTrack() }
        )
    }

    private func playlistPage(_ uuid: String) async throws -> PlaylistPage {
        // Percent-encode the uuid as one path segment (Go `url.PathEscape`).
        let segment = TidalURL.percentEncode(uuid)
        let list: TidalPlaylist = try await client.get("/playlists/\(segment)")
        let rawTracks = try await allTracks("/playlists/\(segment)/tracks")
        return PlaylistPage(
            id: TidalID.playlist(uuid),
            title: list.title,
            subtitle: list.numberOfTracks.map { TidalID.trackCount($0) },
            thumbnailURL: TidalID.coverURL(list.squareImage ?? list.image, size: 1280),
            tracks: rawTracks.map { $0.toTrack() }
        )
    }

    private func mixPage(_ id: String) async throws -> PlaylistPage {
        // Percent-encode the mix id as one path segment (Go `url.PathEscape`).
        let segment = TidalURL.percentEncode(id)
        let metadata: TidalMix = try await client.get("/mixes/\(segment)")
        let rawTracks = try await allTracks("/mixes/\(segment)/items")
        return PlaylistPage(
            id: TidalID.mix(id),
            title: metadata.title,
            subtitle: metadata.subTitle,
            thumbnailURL: TidalID.coverURL(metadata.image, size: 1280),
            tracks: rawTracks.map { $0.toTrack() }
        )
    }

    /// Follows a `{items, totalNumberOfItems}` track list in batches of 100
    /// until a short page or the reported total (Go `allTracks`).
    private func allTracks(_ path: String) async throws -> [TidalTrack] {
        let batch = 100
        var out: [TidalTrack] = []
        var offset = 0
        while true {
            let page: TidalPage<TidalTrack> = try await client.get(
                path,
                query: ["limit": String(batch), "offset": String(offset)]
            )
            out.append(contentsOf: page.items)
            offset += batch
            if page.items.count < batch || (page.totalNumberOfItems.map { out.count >= $0 } ?? false) {
                break
            }
        }
        return out
    }

    /// Artist page: `/artists/{n}`, `/artists/{n}/toptracks?limit=20` and
    /// `/artists/{n}/albums?limit=50` (albums as `.album` cards, playlists []).
    func artist(id: String) async throws -> ArtistPage {
        let n = try TidalID.parseNumeric(id, prefix: TidalID.artistPrefix)
        let raw: TidalArtist = try await client.get("/artists/\(n)")
        let top: TidalPage<TidalTrack> = try await client.get("/artists/\(n)/toptracks", query: ["limit": "20"])
        let albums: TidalPage<TidalAlbum> = try await client.get("/artists/\(n)/albums", query: ["limit": "50"])
        return ArtistPage(
            id: TidalID.artist(n),
            name: raw.name,
            thumbnailURL: TidalID.coverURL(raw.picture, size: 1280),
            topTracks: top.items.map { $0.toTrack() },
            albums: albums.items.map { $0.toBrowseItem() },
            playlists: []
        )
    }

    /// Track radio from `GET /tracks/{n}/radio?limit=20`, with the seed track
    /// removed.
    func related(trackID: String) async throws -> [Track] {
        let n = try TidalID.parseNumeric(trackID, prefix: TidalID.trackPrefix)
        let page: TidalPage<TidalTrack> = try await client.get("/tracks/\(n)/radio", query: ["limit": "20"])
        let seed = TidalID.track(n)
        return page.items.map { $0.toTrack() }.filter { $0.id != seed }
    }

    // MARK: - Playback

    /// Resolves a TIDAL track to a BTS (FLAC) stream. DASH manifests are
    /// `.unavailable` in pass 4 (see `TidalPlaybackInfo.streamInfo()`).
    func resolveStream(_ track: Track) async throws -> StreamInfo {
        let n = try TidalID.parseNumeric(track.id, prefix: TidalID.trackPrefix)
        let info = try await client.playbackInfo(trackID: n)
        return try info.streamInfo()
    }

    // MARK: - Library and rating

    /// Favorites and playlists; requires a reusable auth (`.signInRequired`
    /// when signed out).
    func library() async throws -> LibrarySnapshot {
        try await requireSignedIn()
        return try await client.library()
    }

    /// `.liked` favorites the track, `.none` removes it, `.disliked` is
    /// unsupported. Requires a reusable auth.
    func rate(trackID: String, rating: Rating) async throws {
        try await requireSignedIn()
        let n = try TidalID.parseNumeric(trackID, prefix: TidalID.trackPrefix)
        try await client.rate(trackID: String(n), rating: rating)
    }

    /// When an auth resolver is attached, reject signed-out sessions before
    /// any network work; without one, the client enforces sign-in itself.
    private func requireSignedIn() async throws {
        guard let auth else { return }
        guard let current = await auth(), current.isReusable else {
            throw ProviderError.signInRequired
        }
    }
}
