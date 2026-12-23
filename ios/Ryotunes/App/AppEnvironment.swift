import Foundation
import Observation

/// Root dependency container for the app: database, settings, library, local
/// history and playlists, lyrics, provider registry and playback. Created once
/// at launch by `RyotunesApp` and injected into the SwiftUI tree.
@MainActor
@Observable
final class AppEnvironment {
    let db: AppDatabase
    let settings: SettingsStore
    let library: LibraryStore
    let history: HistoryStore
    let playlists: PlaylistStore
    let lyrics: LyricsService
    let soundCloudAuth: SoundCloudAuthController
    /// Hidden `WKWebView` used for SoundCloud like/unlike writes (DataDome).
    let soundCloudWebAction: SoundCloudWebAction
    let tidalAuth: TidalAuthController
    let youtubeAuth: YouTubeAuthController
    let providers: ProviderRegistry
    let equalizer: EqualizerController
    let downloadStore: DownloadStore
    let downloads: DownloadManager
    /// Stream resolver wired into `PlaybackController`: local files first,
    /// then completed downloads, then the provider registry.
    let streamResolver: TrackStreamResolver
    let playback: PlaybackController
    /// Phone-remote controller (pass 9): discovers and controls Ryotunes on
    /// the computer over the local network. Audio stays on the computer.
    let remote: RemoteController
    /// Diagnostics log (pass 10), shared with every core component through
    /// `DiagLog.shared`; this is the configured instance.
    let diag: DiagLog
    /// Share-card sheet presenter (pass 10): any screen can ask for a poster
    /// of a track; RootView hosts the cover.
    let shareCards: ShareCardPresenter
    /// Roots this environment was built with (used by storage reporting).
    let musicRoot: URL
    let downloadsRoot: URL

    /// Builds the store graph, reloads the library from disk/SQLite and restores
    /// the persisted playback queue in a paused state.
    ///
    /// The playback controller gets a `TrackStreamResolver` backed by the
    /// provider registry: local tracks resolve straight from `musicRoot`
    /// (`TrackStreamResolver.localOnly`), completed offline downloads resolve
    /// to their file under `downloadsRoot`, and other remote tracks go through
    /// the matching provider (`registry.resolveStream(for:)`). A remote track
    /// counts as playable when it is downloaded or a provider is registered
    /// for its source.
    init(
        db: AppDatabase,
        musicRoot: URL = LocalPaths.musicRoot,
        downloadsRoot: URL = LocalPaths.downloadsRoot
    ) throws {
        self.db = db
        self.musicRoot = musicRoot
        self.downloadsRoot = downloadsRoot
        let diag = DiagLog.shared
        diag.configure(logsRoot: LocalPaths.logsRoot)
        self.diag = diag
        let settings = SettingsStore(db: db)
        self.settings = settings
        let library = LibraryStore(db: db, settings: settings, musicRoot: musicRoot)
        self.library = library

        let history = HistoryStore(db: db)
        self.history = history
        let playlists = PlaylistStore(db: db)
        self.playlists = playlists

        let authController = SoundCloudAuthController(settings: settings)
        self.soundCloudAuth = authController
        // Hidden WKWebView that runs like/unlike writes in the soundcloud.com
        // page context (DataDome rejects plain URLSession writes with 403).
        // Created here on the main actor; the `@Sendable` closure captures the
        // implicitly-Sendable `@MainActor` object and hops with `await`.
        let webAction = SoundCloudWebAction()
        self.soundCloudWebAction = webAction
        // Both closures capture the `@MainActor` controller (implicitly
        // Sendable) and hop to the main actor to read/clear its state.
        let soundCloud = SoundCloudProvider(
            settings: settings,
            auth: { await MainActor.run { authController.validAuth() } },
            onAuthRejected: { await MainActor.run { authController.handleRejected() } },
            webAction: { method, url, token in
                await webAction.fetch(method: method, url: url, token: token)
            }
        )
        let tidalController = TidalAuthController(settings: settings)
        self.tidalAuth = tidalController
        // TIDAL's closures capture the `@MainActor` auth controller and hop to
        // the main actor to read its state, report rejected refresh tokens and
        // persist rotated tokens.
        let tidal = TidalProvider(
            settings: settings,
            auth: { await MainActor.run { tidalController.currentAuth() } },
            onAuthRejected: { await MainActor.run { tidalController.handleRejected() } },
            onPersist: { newAuth in await MainActor.run { tidalController.persist(newAuth) } }
        )
        let youtubeAuthController = YouTubeAuthController(settings: settings)
        self.youtubeAuth = youtubeAuthController
        // The YouTube closures capture the `@MainActor` auth controller and
        // hop to the main actor to read its session or report a rejected one.
        let youtube = YouTubeProvider(
            settings: settings,
            auth: { await MainActor.run { youtubeAuthController.currentAuth() } },
            onAuthRejected: { await MainActor.run { youtubeAuthController.handleRejected() } }
        )
        // Lyrics: local files, cache, LRCLIB / lrc.red, and YouTube Music's
        // own lyrics when tier 1 has no timed result (pass 8). Romanization
        // is applied on output according to `lyrics_romanize`.
        let lyrics = LyricsService(
            db: db,
            settings: settings,
            youtubeLyrics: { track in try? await youtube.lyrics(for: track) }
        )
        self.lyrics = lyrics
        let registeredProviders: [any MusicProvider] = [
            soundCloud,
            youtube,
            tidal,
            RadioProvider(settings: settings)
        ]
        let registry = ProviderRegistry(providers: registeredProviders)
        self.providers = registry

        let equalizer = EqualizerController(settings: settings)
        self.equalizer = equalizer

        // Offline downloads: `DownloadStore` is Sendable so its
        // `localFileURL(for:)` can be captured in the resolver closures below.
        let downloadStore = DownloadStore(db: db, downloadsRoot: downloadsRoot)
        self.downloadStore = downloadStore
        let downloads = DownloadManager(
            store: downloadStore,
            resolve: { track in try await registry.resolveStream(for: track) },
            downloadsRoot: downloadsRoot
        )
        self.downloads = downloads

        // The resolver closures capture only Sendable values: the local-only
        // resolver (which captures the `musicRoot` URL), the Sendable download
        // store and the immutable registry.
        let localResolver = TrackStreamResolver.localOnly(musicRoot: musicRoot)
        let resolver = TrackStreamResolver(
            resolve: { track in
                if track.isLocal {
                    return try await localResolver.resolve(track)
                }
                if let localURL = downloadStore.localFileURL(for: track) {
                    return StreamInfo(url: localURL)
                }
                return try await registry.resolveStream(for: track)
            },
            canPlay: { track in
                if track.isLocal {
                    return localResolver.canPlay(track)
                }
                if downloadStore.localFileURL(for: track) != nil {
                    return true
                }
                return registry.provider(forTrack: track) != nil
            }
        )
        self.streamResolver = resolver
        let playback = PlaybackController(
            settings: settings,
            musicRoot: musicRoot,
            resolver: resolver,
            equalizer: equalizer
        )
        self.playback = playback
        // Phone remote (pass 9): audio plays on the computer, so a successful
        // connection pauses local playback to avoid double audio.
        let remote = RemoteController(settings: settings)
        remote.pauseLocal = { [playback] in
            if playback.isPlaying {
                playback.togglePlayPause()
            }
        }
        self.remote = remote
        let shareCards = ShareCardPresenter()
        self.shareCards = shareCards

        // Counted plays land in local history; HistoryStore is Sendable and
        // skips radio/empty ids itself.
        playback.onTrackPlayed = { [history] track in history.record(track) }
        // Heard milliseconds accrue onto the newest play row for the recap
        // and weekly insights (pass 8).
        playback.onListenAccrued = { [history] trackID, ms in
            history.addListenMs(trackID: trackID, ms: ms)
        }
        // Autoplay continuation: related tracks from the seed's provider,
        // excluding the seed and anything already in the queue. The
        // controller filters, caps at 20 and tags entries `.autoplay`.
        playback.autoplayNext = { [registry] seed, played in
            guard let provider = registry.provider(forTrack: seed) else { return [] }
            let related = (try? await provider.related(trackID: seed.id)) ?? []
            let blocked = Set(played)
            return related.filter { $0.id != seed.id && !blocked.contains($0.id) }
        }
        try library.reload()
        playback.restore()
        diag.info(source: "app", target: "launch", "Ryotunes launched")
    }

    // MARK: - Storage and data maintenance (pass 10)

    /// Current on-disk usage of music, downloads, covers, logs and database.
    func storageUsage() -> StorageUsage {
        StorageReport.usage(
            db: db,
            musicRoot: musicRoot,
            downloadsRoot: downloadsRoot,
            coversRoot: LocalPaths.coversRoot,
            logsRoot: LocalPaths.logsRoot
        )
    }

    /// Library and history row counts shown beside the storage facts.
    func storageCounts() -> StorageCounts {
        StorageReport.counts(db: db)
    }

    /// Empties the lyrics cache table. Local sidecar files are untouched.
    func clearLyricsCache() {
        lyrics.clearCache()
        diag.info(source: "settings", target: "lyrics cache", "Cleared lyrics cache")
    }

    /// Empties the play history ledger.
    func clearPlayHistory() {
        history.clear()
        diag.info(source: "settings", target: "play history", "Cleared play history")
    }

    /// Empties the saved search queries.
    func clearSearchRecents() {
        SearchRecents.clear(in: settings)
        diag.info(source: "settings", target: "search recents", "Cleared search recents")
    }

    /// Clears the diagnostics ring and its log files.
    func clearLogs() {
        diag.clear()
        diag.info(source: "settings", target: "logs", "Cleared logs")
    }

    /// Opens the default on-device database and builds the live environment.
    /// A failure here means the app cannot function, so we trap with a clear message.
    static func live() -> AppEnvironment {
        do {
            let db = try AppDatabase.openDefault()
            return try AppEnvironment(db: db)
        } catch {
            fatalError("Ryotunes failed to open its library database: \(error)")
        }
    }
}
