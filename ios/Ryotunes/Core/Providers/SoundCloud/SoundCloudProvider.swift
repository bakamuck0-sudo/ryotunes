import Foundation

/// Continuation token for SoundCloud track search, encoded as base64url JSON
/// `{ "kind": "tracks", "query": ..., "offset": ... }` (mirrors Go
/// `searchToken` in `internal/provider/soundcloud/soundcloud.go`).
struct SoundCloudSearchToken: Codable, Equatable, Sendable {
    let kind: String
    let query: String
    let offset: Int
}

/// Guest (signed-out) SoundCloud provider.
///
/// Implements the pass-2 catalogue surface: home shelves, track search with
/// continuation, track/playlist/system-playlist/artist pages, related tracks
/// and fresh HLS stream resolution. Account features (`library`, `rate`)
/// require sign-in and are deferred to pass 3; `library()` returns
/// `LibrarySnapshot.empty` and `rate` throws `.signInRequired`.
///
/// Mirrors Go `internal/provider/soundcloud/soundcloud.go`.
final class SoundCloudProvider: MusicProvider, Sendable {

    let id: ProviderID = .soundcloud
    private let client: SoundCloudClient

    // MARK: - Init

    /// Injectable initializer for tests.
    init(client: SoundCloudClient) {
        self.client = client
    }

    /// Production initializer.
    ///
    /// - Parameters:
    ///   - settings: When provided, the discovered `client_id` is persisted
    ///     under `soundcloud_client_id` and reused across launches. When nil,
    ///     the id is cached in memory only.
    ///   - session: Injectable `URLSession` (tests); defaults to ephemeral
    ///     sessions with a 60 s timeout.
    convenience init(settings: SettingsStore? = nil, session: URLSession? = nil) {
        let clientID = SoundCloudClientID(settings: settings, session: session)
        let client = SoundCloudClient(clientID: clientID, session: session)
        self.init(client: client)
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
    /// - `albums`/`playlists`: `GET /search/playlists` (results are not
    ///   representable in `SearchPage` in pass 2; the call still validates
    ///   connectivity and provider errors).
    /// - `artists`: `GET /search/users` (same pass-2 limitation).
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
            var next: String?
            if page.nextHref != nil, !tracks.isEmpty {
                let token = SoundCloudSearchToken(
                    kind: SearchKind.tracks.rawValue,
                    query: query,
                    offset: safeOffset + tracks.count
                )
                next = Self.encodeSearchToken(token)
            }
            return SearchPage(tracks: tracks, next: next)

        case .albums, .playlists:
            let _: SCCollection<SCPlaylist> = try await client.get("/search/playlists", query: params)
            return SearchPage(tracks: [], next: nil)

        case .artists:
            let _: SCCollection<SCUser> = try await client.get("/search/users", query: params)
            return SearchPage(tracks: [], next: nil)
        }
    }

    /// Continues a track search from an opaque `SearchPage.next` token.
    func searchMore(_ token: String) async throws -> SearchPage {
        guard let decoded = Self.decodeSearchToken(token), decoded.kind == SearchKind.tracks.rawValue else {
            throw ProviderError.decoding("Invalid SoundCloud search continuation")
        }
        return try await search(decoded.query, kind: .tracks, offset: decoded.offset, limit: 20)
    }

    // MARK: - Entities

    /// `GET /tracks/{id}` → `Track`.
    func track(id: String) async throws -> Track {
        let n = try SoundCloudID.parseNumeric(id, prefix: SoundCloudID.trackPrefix)
        let raw: SCTrack = try await client.get("/tracks/\(n)")
        return raw.toTrack()
    }

    /// Playlist (`sc:playlist:<n>`) or system playlist
    /// (`sc:system:<permalink>`, fetched from
    /// `/system-playlists/soundcloud%3Asystem-playlists%3A<permalink>`).
    /// Embedded track stubs without a `user` are hydrated via `/tracks?ids=`
    /// in chunks of 50.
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
        let n = try SoundCloudID.parseNumeric(id, prefix: SoundCloudID.playlistPrefix)
        let raw: SCPlaylist = try await client.get("/playlists/\(n)")
        let tracks = try await hydrate(raw.tracks)
        return raw.toPlaylistPage(tracks: tracks)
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

    /// Guests have no library; pass 3 sign-in will return likes, playlists,
    /// albums and followed artists here.
    func library() async throws -> LibrarySnapshot {
        .empty
    }

    /// Rating requires a signed-in account (pass 3).
    func rate(trackID: String, rating: Rating) async throws {
        throw ProviderError.signInRequired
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
