import Foundation

/// Guest (signed-out) YouTube Music provider.
///
/// Implements the pass-3 catalogue surface over InnerTube WEB_REMIX: home
/// shelves, track search with continuation, track/playlist/album/artist pages,
/// related (radio) tracks and stream resolution through the player client
/// chain with JavaScriptCore cipher solving. Account features (`library`,
/// `rate`) require sign-in (deferred to pass 4) and throw `.signInRequired`.
///
/// Mirrors Go `internal/provider/youtube/{browse,parser,stream}.go`.
final class YouTubeProvider: MusicProvider, Sendable {

    let id: ProviderID = .youtube

    /// Blank playlist responses are retried at ~400 ms · attempt (Go
    /// `Playlist`: 4 attempts total, `attempt * 400ms` backoff).
    static let defaultPlaylistRetryDelays: [TimeInterval] = [0.4, 0.8, 1.2]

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
    convenience init(settings: SettingsStore? = nil, session: URLSession? = nil) {
        let client = YouTubeClient(settings: settings, session: session)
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
        return YouTubeParser.searchPage(from: root)
    }

    /// Continues a search from `SearchPage.next`
    /// (`search?ctoken=<token>&continuation=<token>&type=next`, mirroring Go
    /// `searchMore`).
    func searchMore(_ token: String) async throws -> SearchPage {
        let encoded = YTStreamURL.percentEncode(token)
        let endpoint = "search?ctoken=\(encoded)&continuation=\(encoded)&type=next"
        let root = try await client.post(endpoint, body: [:], client: .webRemix)
        return YouTubeParser.searchPage(from: root)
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

    // MARK: - Account (pass 4)

    /// Guests have no library; sign-in is deferred to pass 4.
    func library() async throws -> LibrarySnapshot {
        throw ProviderError.signInRequired
    }

    /// Rating requires a signed-in account.
    func rate(trackID: String, rating: Rating) async throws {
        throw ProviderError.signInRequired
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

        if let selected = YTFormatSelector.chooseAudioFormat(formats) {
            do {
                let url = try await resolveFormatURL(selected)
                return makeStreamInfo(url: url, config: config)
            } catch {
                if let hlsURL {
                    return makeStreamInfo(url: hlsURL, config: config)
                }
                throw error
            }
        }
        if let hlsURL {
            return makeStreamInfo(url: hlsURL, config: config)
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

    private func makeStreamInfo(url: URL, config: YTClientConfig) -> StreamInfo {
        StreamInfo(
            url: url,
            headers: [
                "Origin": YouTubeClient.musicOrigin,
                "Referer": YouTubeClient.musicReferer,
                "User-Agent": config.userAgent
            ],
            codec: "aac",
            expiresAt: YTStreamURL.expiry(from: url)
        )
    }
}
