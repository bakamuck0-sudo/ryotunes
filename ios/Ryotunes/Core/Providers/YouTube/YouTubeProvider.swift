import Foundation

/// YouTube Music provider.
///
/// Implements the catalogue surface over InnerTube WEB_REMIX: home shelves,
/// track search with continuation, track/playlist/album/artist pages, related
/// (radio) tracks and stream resolution through the player client chain with
/// JavaScriptCore cipher solving. When a signed-in session exists the
/// WEB_REMIX catalogue requests attach `Cookie` + `SAPISIDHASH` headers
/// (personal home, personal library); the player stream chain never carries
/// session headers. `library()` and `rate()` require sign-in and throw
/// `.signInRequired` when signed out.
///
/// Mirrors Go `internal/provider/youtube/{browse,parser,stream,write}.go`.
final class YouTubeProvider: MusicProvider, Sendable {

    let id: ProviderID = .youtube
    let supportedSearchKinds: [SearchKind] = [.tracks, .albums, .artists, .playlists]

    /// Blank playlist responses are retried at ~400 ms · attempt (Go
    /// `Playlist`: 4 attempts total, `attempt * 400ms` backoff).
    static let defaultPlaylistRetryDelays: [TimeInterval] = [0.4, 0.8, 1.2]

    /// Maximum continuation pages followed per library shelf (`VLLM` liked
    /// tracks and each account grid, mirroring Go `libraryGrid`).
    static let libraryPageCap = 20

    private let client: YouTubeClient
    private let cipher: YouTubeCipherSolver
    private let playlistRetryDelays: [TimeInterval]

    // MARK: - Init

    /// Injectable initializer for tests.
    ///
    /// - Parameters:
    ///   - client: InnerTube client (may be backed by a stub session).
    ///   - cipher: Player cipher solver; defaults to a production solver.
    ///   - playlistRetryDelays: Backoff before playlist retries 1…3.
    init(
        client: YouTubeClient,
        cipher: YouTubeCipherSolver? = nil,
        playlistRetryDelays: [TimeInterval] = YouTubeProvider.defaultPlaylistRetryDelays
    ) {
        self.client = client
        self.cipher = cipher ?? YouTubeCipherSolver()
        self.playlistRetryDelays = playlistRetryDelays
    }

    /// Production initializer.
    ///
    /// - Parameters:
    ///   - settings: When provided, `visitorData` is persisted under
    ///     `youtube_visitor_data` and reused across launches.
    ///   - session: Injectable `URLSession` (tests), shared by the InnerTube
    ///     client and the cipher solver; defaults to ephemeral 30 s sessions.
    ///   - auth: Resolves the current YouTube session (nil when signed out).
    ///   - onAuthRejected: Called when YouTube answers 401 to a request that
    ///     carried the session.
    convenience init(
        settings: SettingsStore? = nil,
        session: URLSession? = nil,
        auth: (@Sendable () async -> YouTubeAuth?)? = nil,
        onAuthRejected: (@Sendable () async -> Void)? = nil
    ) {
        let client = YouTubeClient(
            settings: settings,
            session: session,
            auth: auth,
            onAuthRejected: onAuthRejected
        )
        let cipher = YouTubeCipherSolver(session: session)
        self.init(client: client, cipher: cipher)
    }

    // MARK: - Home

    /// `browse {browseId: "FEmusic_home"}` → shelves with video rows removed.
    func home() async throws -> [Shelf] {
        let root = try await client.post("browse", body: ["browseId": "FEmusic_home"], client: .webRemix)
        return YouTubeParser.homeShelves(from: root)
    }

    // MARK: - Search

    /// `search {query, params}` with YouTube's exact filter params. Offset and
    /// limit are ignored (InnerTube paginates by continuation token).
    ///
    /// `.tracks` returns tracks; card kinds (`.albums`, `.artists`,
    /// `.playlists`) return `items` with the matching kind and a continuation
    /// token encoding that kind.
    func search(_ query: String, kind: SearchKind, offset: Int, limit: Int) async throws -> SearchPage {
        let params: String
        switch kind {
        case .tracks:
            params = YouTubeSearchFilter.songs
        case .albums:
            params = YouTubeSearchFilter.albums
        case .playlists:
            params = YouTubeSearchFilter.playlists
        case .artists:
            params = YouTubeSearchFilter.artists
        }
        let root = try await client.post(
            "search",
            body: ["query": query, "params": params],
            client: .webRemix
        )
        switch kind {
        case .tracks:
            return YouTubeParser.searchPage(from: root)
        case .albums, .artists, .playlists:
            return YouTubeParser.searchCardPage(from: root, kind: kind)
        }
    }

    /// Continues a search from `SearchPage.next`
    /// (`search?ctoken=<token>&continuation=<token>&type=next`, mirroring Go
    /// `searchMore`). The token carries the search kind for card searches;
    /// raw continuation strings continue a track search.
    func searchMore(_ token: String) async throws -> SearchPage {
        guard let decoded = YouTubeParser.decodeSearchToken(token) else {
            throw ProviderError.decoding("Invalid YouTube search continuation")
        }
        let encoded = YTStreamURL.percentEncode(decoded.continuation)
        let endpoint = "search?ctoken=\(encoded)&continuation=\(encoded)&type=next"
        let root = try await client.post(endpoint, body: [:], client: .webRemix)
        switch decoded.kind {
        case .tracks:
            return YouTubeParser.searchPage(from: root)
        case .albums, .artists, .playlists:
            return YouTubeParser.searchCardPage(from: root, kind: decoded.kind)
        }
    }

    // MARK: - Entities

    /// `player {videoId}` → `videoDetails` (title, author, lengthSeconds,
    /// thumbnail).
    func track(id: String) async throws -> Track {
        let videoID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !videoID.isEmpty else { throw ProviderError.notFound }
        let root = try await client.post(
            "player",
            body: ["videoId": videoID, "contentCheckOk": true, "racyCheckOk": true],
            client: .webRemix
        )
        if let track = YouTubeParser.playerTrack(from: root, fallbackID: videoID) {
            return track
        }
        let status = YouTubeParser.playabilityStatus(from: root).status
        if status == "ERROR" {
            throw ProviderError.notFound
        }
        throw ProviderError.unavailable
    }

    /// Playlist or album page. Prepends `VL` to playlist ids when missing
    /// (`MPRE…` album ids are browsed as-is), drops recommendation rows
    /// (`setVideoId == "to_be_updated_by_client"`) and retries a blank page
    /// up to 4 attempts (~400 ms · attempt) while the session settles.
    func playlist(id: String) async throws -> PlaylistPage {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProviderError.notFound }
        let normalized = YouTubeParser.normalizePlaylistID(trimmed)
        for attempt in 0..<4 {
            if attempt > 0, attempt - 1 < playlistRetryDelays.count {
                let delay = playlistRetryDelays[attempt - 1]
                if delay > 0 {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    } catch {
                        throw CancellationError()
                    }
                }
            }
            let root = try await client.post("browse", body: ["browseId": normalized], client: .webRemix)
            if let page = YouTubeParser.playlistPage(from: root, id: normalized) {
                return page
            }
        }
        throw ProviderError.unavailable
    }

    /// `browse {browseId: id}` → top tracks (video rows filtered) plus
    /// albums/playlists from the page shelves.
    func artist(id: String) async throws -> ArtistPage {
        let channelID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !channelID.isEmpty else { throw ProviderError.notFound }
        let root = try await client.post("browse", body: ["browseId": channelID], client: .webRemix)
        return YouTubeParser.artistPage(from: root, id: channelID)
    }

    /// `next {videoId, playlistId: "RDAMVM"+id, isAudioOnly: true}` → audio
    /// rows, video rows and the seed track filtered out.
    func related(trackID: String) async throws -> [Track] {
        let videoID = trackID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !videoID.isEmpty else { throw ProviderError.notFound }
        let body: [String: Any] = [
            "videoId": videoID,
            "playlistId": "RDAMVM" + videoID,
            "isAudioOnly": true
        ]
        let root = try await client.post("next", body: body, client: .webRemix)
        return YouTubeParser.tracks(from: root).filter { $0.id != videoID }
    }

    // MARK: - Playback

    /// Resolves a playable AAC stream through the player client chain
    /// `[VISIONOS, ANDROID_VR_1_65_10, ANDROID_VR_1_43_32]`.
    ///
    /// - Bot gate (`LOGIN_REQUIRED` + reason mentioning "not a bot") on the
    ///   whole chain refreshes `visitorData` once (respecting the 5-minute
    ///   cooldown, like Go `RefreshVisitorData`) and retries the chain once.
    ///   If the bot gate persists, throws `.offline` (Go `ErrBotGated`: the
    ///   queue holds and retries rather than skipping the track).
    /// - A format with `url` is used directly; `signatureCipher` / `cipher`
    ///   is deciphered with `YouTubeCipherSolver` (append `signature`/`sp`,
    ///   then transform `n`).
    /// - Only `audio/mp4` `mp4a` formats are chosen (141 > 140 > 139); when
    ///   none exists the provider falls back to `streamingData.hlsManifestUrl`
    ///   and finally `.unavailable`.
    func resolveStream(_ track: Track) async throws -> StreamInfo {
        let videoID = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !videoID.isEmpty else { throw ProviderError.notFound }
        let signatureTimestamp = try? await cipher.signatureTimestamp()

        var sawBotGate = false
        var lastError: Error = ProviderError.unavailable
        var healed = false

        while true {
            var chainBotGated = false
            for config in YTClientConfig.streamClients {
                do {
                    return try await resolveWithClient(
                        videoID: videoID,
                        config: config,
                        signatureTimestamp: signatureTimestamp
                    )
                } catch is BotGate {
                    chainBotGated = true
                    sawBotGate = true
                } catch {
                    lastError = error
                }
            }
            if chainBotGated && !healed {
                healed = true
                if let fresh = await client.refreshVisitorData(), !fresh.isEmpty {
                    // A genuinely fresh identity was obtained: retry once.
                    sawBotGate = false
                    lastError = ProviderError.unavailable
                    continue
                }
            }
            break
        }
        if sawBotGate {
            throw ProviderError.offline
        }
        throw lastError
    }

    // MARK: - Account (pass 5)

    /// The signed-in account's library (Go `Library`): liked tracks from
    /// `browse VLLM` (first page plus continuations, up to `libraryPageCap`
    /// pages) and the three account grids `FEmusic_liked_playlists`,
    /// `FEmusic_liked_albums` and `FEmusic_library_corpus_track_artists`
    /// (each with continuations). Throws `.signInRequired` when signed out;
    /// a grid whose first page fails is tolerated and left empty instead of
    /// aborting the snapshot.
    func library() async throws -> LibrarySnapshot {
        let likedRoot = try await client.post(
            "browse",
            body: ["browseId": "VLLM"],
            client: .webRemix,
            authenticated: true
        )
        var likedTracks = YouTubeParser.tracks(from: likedRoot)
        var seenTrackIDs = Set(likedTracks.map { $0.id })
        var token = YouTubeParser.continuation(from: likedRoot)
        var seenTokens = Set<String>()
        for _ in 0..<Self.libraryPageCap {
            guard let current = token, !current.isEmpty, seenTokens.insert(current).inserted else { break }
            let page: [String: Any]
            do {
                page = try await client.browseMore(current)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                break
            }
            let more = YouTubeParser.tracks(from: page)
            if more.isEmpty { break }
            for track in more where seenTrackIDs.insert(track.id).inserted {
                likedTracks.append(track)
            }
            token = YouTubeParser.continuation(from: page)
        }

        let grids = try await libraryGrids()
        return LibrarySnapshot(
            likedTracks: likedTracks,
            playlists: grids.playlists,
            albums: grids.albums,
            artists: grids.artists
        )
    }

    /// Likes (`.liked` → `like/like`), dislikes (`.disliked` →
    /// `like/dislike`) or clears (`.none` → `like/removelike`) a track's
    /// rating. Body `{"target": {"videoId": "<videoId>"}}`; ids are raw
    /// videoIds (Go `Rate`). An empty id throws `.notFound` before any
    /// request; throws `.signInRequired` when signed out.
    func rate(trackID: String, rating: Rating) async throws {
        let videoID = trackID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !videoID.isEmpty else { throw ProviderError.notFound }
        let endpoint: String
        switch rating {
        case .liked:
            endpoint = "like/like"
        case .disliked:
            endpoint = "like/dislike"
        case .none:
            endpoint = "like/removelike"
        }
        _ = try await client.post(
            endpoint,
            body: ["target": ["videoId": videoID]],
            client: .webRemix,
            authenticated: true
        )
    }

    /// Loads the three account card grids. A grid whose first page fails is
    /// tolerated: its list stays empty and the remaining grids still load
    /// (`.signInRequired` from the likes call itself is thrown before this
    /// runs; cancellation still propagates).
    private func libraryGrids() async throws -> (playlists: [BrowseItem], albums: [BrowseItem], artists: [BrowseItem]) {
        var playlists: [BrowseItem] = []
        var albums: [BrowseItem] = []
        var artists: [BrowseItem] = []
        let targets = [
            "FEmusic_liked_playlists",
            "FEmusic_liked_albums",
            "FEmusic_library_corpus_track_artists"
        ]
        for (index, gridID) in targets.enumerated() {
            let items: [BrowseItem]
            do {
                items = try await libraryGrid(gridID)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
            switch index {
            case 0: playlists = items
            case 1: albums = items
            default: artists = items
            }
        }
        return (playlists, albums, artists)
    }

    /// One account grid: `browse {browseId}` plus continuation pages through
    /// `browseMore` (at most `libraryPageCap`, stopping on an empty page, a
    /// repeated token or a failed continuation).
    private func libraryGrid(_ id: String) async throws -> [BrowseItem] {
        let root = try await client.post(
            "browse",
            body: ["browseId": id],
            client: .webRemix,
            authenticated: true
        )
        var items = YouTubeParser.browseRows(in: root).filter { !$0.isVideo }.map { $0.item }
        var token = YouTubeParser.continuation(from: root)
        var seenTokens = Set<String>()
        for _ in 0..<Self.libraryPageCap {
            guard let current = token, !current.isEmpty, seenTokens.insert(current).inserted else { break }
            let page: [String: Any]
            do {
                page = try await client.browseMore(current)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                break
            }
            let more = YouTubeParser.browseRows(in: page).filter { !$0.isVideo }.map { $0.item }
            if more.isEmpty { break }
            items.append(contentsOf: more)
            token = YouTubeParser.continuation(from: page)
        }
        return items
    }

    // MARK: - Stream resolution helpers

    /// Thrown when a player response is YouTube's anonymous bot gate.
    private struct BotGate: Error {}

    private func resolveWithClient(
        videoID: String,
        config: YTClientConfig,
        signatureTimestamp: Int?
    ) async throws -> StreamInfo {
        var playbackContext: [String: Any] = ["html5Preference": "HTML5_PREF_WANTS"]
        if let signatureTimestamp {
            playbackContext["signatureTimestamp"] = signatureTimestamp
        }
        let body: [String: Any] = [
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "playbackContext": ["contentPlaybackContext": playbackContext]
        ]
        let root = try await client.post("player", body: body, client: config)
        let playability = YouTubeParser.playabilityStatus(from: root)
        if YouTubeParser.isBotGate(status: playability.status, reason: playability.reason) {
            throw BotGate()
        }
        guard playability.status == "OK" else {
            throw ProviderError.unavailable
        }

        let streaming = root["streamingData"] as? [String: Any] ?? [:]
        let hlsURL = YTJSON.nonEmptyString(streaming["hlsManifestUrl"]).flatMap { URL(string: $0) }
        let formats = YTPlayerFormat.formats(from: root)
        let loudnessDB = YouTubeParser.loudnessDB(from: root)

        if let selected = YTFormatSelector.chooseAudioFormat(formats) {
            do {
                let url = try await resolveFormatURL(selected)
                return makeStreamInfo(url: url, config: config, loudnessDB: loudnessDB)
            } catch {
                if let hlsURL {
                    return makeStreamInfo(url: hlsURL, config: config, loudnessDB: loudnessDB)
                }
                throw error
            }
        }
        if let hlsURL {
            return makeStreamInfo(url: hlsURL, config: config, loudnessDB: loudnessDB)
        }
        throw ProviderError.unavailable
    }

    /// Turns a selected format into a final stream URL: direct `url`, or
    /// `signatureCipher`/`cipher` (decipher `s`, append `signature`/`sp`),
    /// then best-effort `n` transform (failure keeps the URL, like Go
    /// `transformN`).
    private func resolveFormatURL(_ format: YTPlayerFormat) async throws -> URL {
        var rawURL: String
        if !format.url.isEmpty {
            rawURL = format.url
        } else {
            let cipherText = format.signatureCipher.isEmpty ? format.cipher : format.signatureCipher
            guard !cipherText.isEmpty else { throw ProviderError.unavailable }
            let params = YTStreamURL.parseQuery(cipherText)
            guard let encodedURL = params["url"], !encodedURL.isEmpty,
                  let signature = params["s"], !signature.isEmpty else {
                throw ProviderError.unavailable
            }
            let deciphered = try await cipher.solveSignature(signature)
            let sp = params["sp"] ?? ""
            let key = sp.isEmpty ? "signature" : sp
            guard let signed = YTStreamURL.setQueryValue(encodedURL, key: key, value: deciphered) else {
                throw ProviderError.unavailable
            }
            rawURL = signed
        }
        if let n = YTStreamURL.queryValue(rawURL, name: "n"), !n.isEmpty {
            if let transformed = try? await cipher.transformN(n), !transformed.isEmpty,
               let updated = YTStreamURL.setQueryValue(rawURL, key: "n", value: transformed) {
                rawURL = updated
            }
        }
        guard let url = URL(string: rawURL) else { throw ProviderError.unavailable }
        return url
    }

    private func makeStreamInfo(url: URL, config: YTClientConfig, loudnessDB: Double? = nil) -> StreamInfo {
        StreamInfo(
            url: url,
            headers: [
                "Origin": YouTubeClient.musicOrigin,
                "Referer": YouTubeClient.musicReferer,
                "User-Agent": config.userAgent
            ],
            codec: "aac",
            expiresAt: YTStreamURL.expiry(from: url),
            loudnessDB: loudnessDB
        )
    }
}

// MARK: - Playlist editing (pass 8)

extension YouTubeProvider: PlaylistEditor {

    /// Drops a leading `VL` after trimming (Go `strings.TrimPrefix(id, "VL")`).
    private func rawPlaylistID(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("VL") {
            return String(trimmed.dropFirst(2))
        }
        return trimmed
    }

    /// `playlist/create {title, privacyStatus: "PRIVATE"}` → raw playlist id.
    func createPlaylist(title: String) async throws -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = try await client.post(
            "playlist/create",
            body: ["title": trimmed, "privacyStatus": "PRIVATE"],
            client: .webRemix,
            authenticated: true
        )
        guard let playlistID = YouTubeParser.findString(root, keys: ["playlistId"]),
              !playlistID.isEmpty else {
            throw ProviderError.decoding("create_playlist: no playlistId in response")
        }
        return playlistID
    }

    /// `browse/edit_playlist` with one add action.
    func addToPlaylist(playlistID: String, trackID: String) async throws {
        let actions: [[String: Any]] = [[
            "action": "ACTION_ADD_VIDEO",
            "addedVideoId": trackID
        ]]
        try await editPlaylist(playlistID: playlistID, actions: actions)
    }

    /// `browse/edit_playlist` with one remove action.
    func removeFromPlaylist(playlistID: String, trackID: String, setVideoID: String) async throws {
        let actions: [[String: Any]] = [[
            "action": "ACTION_REMOVE_VIDEO",
            "setVideoId": setVideoID,
            "removedVideoId": trackID
        ]]
        try await editPlaylist(playlistID: playlistID, actions: actions)
    }

    /// Shared `browse/edit_playlist` call: maps `STATUS_FAILED` to
    /// `.duplicate` when `dedupeOption` is present, else `.unavailable`.
    private func editPlaylist(playlistID: String, actions: [[String: Any]]) async throws {
        let root = try await client.post(
            "browse/edit_playlist",
            body: ["playlistId": rawPlaylistID(playlistID), "actions": actions],
            client: .webRemix,
            authenticated: true
        )
        if YouTubeParser.findString(root, keys: ["status"]) == "STATUS_FAILED" {
            if YouTubeParser.findString(root, keys: ["dedupeOption"]) != nil {
                throw PlaylistEditError.duplicate
            }
            throw ProviderError.unavailable
        }
    }
}

// MARK: - Album saving (pass 8)

extension YouTubeProvider: AlbumSaver {

    /// Adds or removes an album playlist from the account library (Go
    /// `SetAlbumSaved`). `MPRE…` album browse ids are resolved to their
    /// `OLAK5uy_…` audio playlist first.
    func setAlbumSaved(albumID: String, saved: Bool) async throws {
        let trimmed = albumID.trimmingCharacters(in: .whitespacesAndNewlines)
        var targetID = trimmed.hasPrefix("VL") ? String(trimmed.dropFirst(2)) : trimmed
        if trimmed.hasPrefix("MPRE") {
            let root = try await client.post(
                "browse",
                body: ["browseId": trimmed],
                client: .webRemix,
                authenticated: true
            )
            var found: String?
            YTWalk.ordered(root) { map in
                guard found == nil else { return }
                if let candidate = YTJSON.nonEmptyString(map["playlistId"]),
                   candidate.hasPrefix("OLAK5uy_") {
                    found = candidate
                }
            }
            guard let playlistID = found else {
                throw ProviderError.notFound
            }
            targetID = playlistID
        }
        let endpoint = saved ? "like/like" : "like/removelike"
        _ = try await client.post(
            endpoint,
            body: ["target": ["playlistId": targetID]],
            client: .webRemix,
            authenticated: true
        )
    }
}

// MARK: - Radio (pass 8)

extension YouTubeProvider: RadioStarter {

    /// `next {videoId, isAudioOnly: true}` (guest ok) → rows with video rows
    /// filtered out, except the seed itself.
    func startRadio(trackID: String) async throws -> [Track] {
        let videoID = trackID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !videoID.isEmpty else { throw ProviderError.notFound }
        let root = try await client.post(
            "next",
            body: ["videoId": videoID, "isAudioOnly": true],
            client: .webRemix
        )
        return YouTubeParser.trackRows(in: root)
            .filter { !$0.isVideo || $0.track.id == videoID }
            .map { $0.track }
    }
}

// MARK: - Lyrics (pass 8)

extension YouTubeProvider: Lyricist {

    /// Timed lyrics via IOS_MUSIC, falling back to plain lyrics via WEB_REMIX
    /// (Go `Lyrics`). Returns nil when YouTube has no lyrics for the track.
    func lyrics(for track: Track) async throws -> Lyrics? {
        let videoID = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !videoID.isEmpty else { return nil }
        let nextRoot = try await client.post(
            "next",
            body: ["videoId": videoID, "isAudioOnly": true],
            client: .webRemix
        )
        var browseID = YouTubeParser.findString(nextRoot, keys: ["lyricsBrowseId"]) ?? ""
        if browseID.isEmpty {
            var found: String?
            YTWalk.ordered(nextRoot) { map in
                guard found == nil else { return }
                if let candidate = YTJSON.nonEmptyString(map["browseId"]),
                   candidate.hasPrefix("MPLY") {
                    found = candidate
                }
            }
            browseID = found ?? ""
        }
        guard !browseID.isEmpty else { return nil }

        do {
            let timedRoot = try await client.post(
                "browse",
                body: ["browseId": browseID],
                client: .iosMusic
            )
            let lines = YouTubeParser.timedLyrics(from: timedRoot)
            if !lines.isEmpty {
                return Lyrics(source: "YouTube Music", synced: true, lines: lines)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Timed browse failed: try the plain fallback.
        }

        let plainRoot = try await client.post(
            "browse",
            body: ["browseId": browseID],
            client: .webRemix
        )
        let lines = YouTubeParser.plainLyrics(from: plainRoot)
        guard !lines.isEmpty else { return nil }
        return Lyrics(source: "YouTube Music", synced: false, lines: lines)
    }
}

// MARK: - Search suggestions (pass 8)

extension YouTubeProvider: Suggesting {

    /// `music/get_search_suggestions {input}` with the guest client; the
    /// session still attaches when signed in (WEB_REMIX is loginSupported).
    func suggest(_ query: String) async throws -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let root = try await client.post(
            "music/get_search_suggestions",
            body: ["input": trimmed],
            client: .webRemix,
            authenticated: false
        )
        return YouTubeParser.suggestions(from: root)
    }
}
