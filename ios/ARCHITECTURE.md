# Ryotunes iOS — architecture and pass contracts

Native iOS 17+ SwiftUI port of Ryotunes 2.13.4 (see `docs/ARCHITECTURE.md` and
`docs/PERSISTENCE.md` in the Go tree for the reference behaviour). Personal
sideload, no App Store constraints; providers run entirely on-device, no daemon.

## Decisions

- **No daemon.** Unix socket protocol, MPRIS, tray, systemd, Gio, yt-dlp, ffmpeg,
  mpv, go-librespot and Linux browser-cookie extraction are dropped. The app is a
  single process. Provider layer: InnerTube/JavaScriptCore (YouTube), SoundCloud
  api-v2, TIDAL device-code/BTS + DASH→HLS shim, local files. Spotify out of scope.
- **UI:** SwiftUI, `@Observable`, iOS 17.0. Visual language: full Lithic port
  (reference: Ryoku repo `docs/lithic/` and `tokens.json`; Ryotunes `internal/client/ui/look`).
  UI copy is English (matches upstream).
- **Toolchain:** XcodeGen (`ios/project.yml`), app target `Ryotunes`, test target
  `RyotunesTests`, bundle id `dev.ryoku.ryotunes.ios`, Swift 5 language mode
  (Swift 6 concurrency migration later), GRDB 7 for SQLite.
- **Build/verify:** GitHub Actions `macos-latest` builds the simulator app, runs
  unit tests, packages an unsigned IPA (`Payload/Ryotunes.app`) for AltStore/SideStore.
- **Persistence:** GRDB SQLite at `Application Support/Ryotunes/ryotunes.sqlite`,
  schema/settings keys from `docs/PERSISTENCE.md`. Every table/key added later is
  documented there.
- **Local files:** imported through Files picker, copied into
  `Application Support/Ryotunes/Music/`. Track id `LOCAL:<path relative to musicRoot>`
  (POSIX separators). Metadata via AVFoundation; no POSIX/ffprobe.
- **Playback:** AVFoundation (`AVPlayer` + AVPlayerItem preload; `AVAudioEngine`
  effects later). Background audio (`UIBackgroundModes: audio`), Now Playing info,
  remote commands, interruptions/route changes.

## Module layout (single app target, folders)

```
ios/Ryotunes/App/          RyotunesApp.swift, AppEnvironment.swift        (infra)
ios/Ryotunes/Design/       Lithic tokens, style, components               (designer)
ios/Ryotunes/UI/           RootView.swift, screens, sheets                (designer)
ios/Ryotunes/Core/Models/  Track, ProviderID, Rating, queue types         (core)
ios/Ryotunes/Core/Store/   AppDatabase, SettingsStore, LocalTrackStore    (core)
ios/Ryotunes/Core/Local/   LocalPaths, LocalScanner, LibraryStore (+ LocalImporter)   (core)
ios/Ryotunes/Core/Playback/ QueueEngine, PlaybackController, NowPlaying   (playback)
ios/Ryotunes/Info.plist    (explicit plist; INFOPLIST_FILE in project.yml)
ios/Ryotunes/Resources/    Assets.xcassets (AppIcon, AccentColor)
ios/RyotunesTests/         unit tests
```

## Shared contract (do not rename without updating this file)

```swift
// Core/Models
enum ProviderID: String, Codable, Sendable { case youtube, soundcloud, tidal, spotify, local, radio }
enum Rating: String, Codable, Sendable { case none, liked, disliked }
struct Track: Identifiable, Codable, Hashable, Sendable {
    let id: String                 // local: "LOCAL:<relPath>"
    var title: String
    var artists: [String]
    var artistID: String?
    var album: String
    var albumID: String?
    var duration: Double           // seconds
    var thumbnailURL: String?
    var rating: Rating
    var trackNumber: Int?
    var discNumber: Int?
    var source: ProviderID
    var localPath: String?         // relative path under musicRoot, local only
}

// Core/Store
final class AppDatabase {          // GRDB DatabaseQueue wrapper
    static func openDefault() throws -> AppDatabase
    static func open(path: String) throws -> AppDatabase   // tests
    let dbQueue: DatabaseQueue
    func migrate() throws
}
final class SettingsStore {        // schema key/value parity with docs/PERSISTENCE.md
    init(db: AppDatabase)
    func string(_ key: String) -> String?
    func set(_ value: String?, for key: String) throws
    func int(_ key: String) -> Int?
    func bool(_ key: String) -> Bool?
}

// Core/Local
enum LocalPaths {
    static var dataRoot: URL        // Application Support/Ryotunes
    static var musicRoot: URL       // .../Music
    static var databaseURL: URL
}
struct ImportResult: Sendable, Equatable { var imported: Int; var failures: [String] }
@MainActor @Observable final class LibraryStore {
    private(set) var tracks: [Track]
    private(set) var isImporting: Bool
    init(db: AppDatabase, settings: SettingsStore, musicRoot: URL = LocalPaths.musicRoot)
    func reload() throws
    @discardableResult func importURLs(_ urls: [URL]) async -> ImportResult  // copy + scan + upsert
    func delete(_ track: Track) throws
}

// Core/Playback
enum RepeatMode: String, Codable, Sendable { case off, all, one }
enum QueueOrigin: String, Codable, Sendable { case context, playNext, addToQueue, autoplay }
struct QueueEntry: Identifiable, Codable, Hashable, Sendable {
    let entryID: UUID
    var track: Track
    var origin: QueueOrigin
}
struct QueueEngine: Sendable {     // pure queue semantics, unit-tested
    // set tracks/context, next/prev index, shuffle/unshuffle, repeat,
    // stop-after-current, playNext/addToQueue insertion, move/remove, persist JSON
}
@MainActor @Observable final class PlaybackController {
    init(settings: SettingsStore)
    private(set) var queue: [QueueEntry]
    private(set) var currentIndex: Int?
    var current: Track? { get }
    private(set) var isPlaying: Bool
    private(set) var position: Double
    private(set) var duration: Double
    var volume: Double              // 0...1; persisted as setting "volume" 0..100
    var repeatMode: RepeatMode
    var shuffleEnabled: Bool
    var stopAfterCurrent: Bool
    func restore()
    func play(tracks: [Track], startingAt index: Int = 0)
    func togglePlayPause()
    func next()
    func previous()
    func seek(to seconds: Double)
    func playQueueEntry(at index: Int)
    func playNext(_ track: Track)
    func addToQueue(_ track: Track)
    func removeFromQueue(at index: Int)
    func moveInQueue(from: Int, to: Int)
    func toggleShuffle()
    func setRepeatMode(_ mode: RepeatMode)
    func toggleStopAfterCurrent()
}

// App
@MainActor @Observable final class AppEnvironment {
    let db: AppDatabase
    let settings: SettingsStore
    let library: LibraryStore
    let playback: PlaybackController
    init(db: AppDatabase, musicRoot: URL = LocalPaths.musicRoot) throws  // reloads library + restores playback (paused)
    static func live() -> AppEnvironment
}
// UI entry
struct RootView: View { @Environment(AppEnvironment.self) private var env }
// RyotunesApp: WindowGroup { RootView().environment(env) }
```

## Persistence rules (from pass-1 design review)

- GRDB `DatabaseMigrator` only; never hand-set `PRAGMA user_version` (Go's v1
  schema is not binary-compatible). iOS schema document: `ios/PERSISTENCE.md`.
- `local_tracks` must round-trip the whole `Track` (artists JSON, rating, disc_no,
  album/artist ids, thumbnail) so nothing silently drops on reload.
- Queue state in settings: `queue_json` = `{version:1, entries:[QueueEntry],
  shuffle, shuffleOriginalIDs?, repeat, stopAfterCurrent}`; `queue_index` = current
  index; `queue_position` = seconds. `restore()` drops local entries whose file is
  missing, clamps index, loads the track, seeks (clamped) and stays **paused**;
  clears `queue_position` after applying.
- Import: wrap security-scoped URLs in `start/stopAccessingSecurityScopedResource`;
  copy to `Music/.<uuid>.part`, scan, rename to sanitized final name (NFC, no path
  separators/control chars, deterministic collision suffix), then DB upsert; delete
  the copy on DB failure. Per-file errors collect into `ImportResult.failures` and
  never abort the batch. `Music/` and DB dir excluded from backup. Reject destinations
  outside `musicRoot`. Run copy+scan off the main actor.

## Pass 1 goal

Buildable app in CI + real end-to-end local music loop: import files from Files →
scan into SQLite → Library list → play/pause/next/prev/seek in a queue → Now Playing
sheet, lock-screen/Control Center metadata, background audio, persisted queue and
position. Lithic visual foundation and app shell (tabs/sidebar + Home/Search/Radio/
Settings placeholders) in place. Known issues carried forward: gapless, EQ/FX,
providers, lyrics, downloads, full page set.

## Pass 2 contract — provider layer + SoundCloud

Scope of pass 2: provider protocol/registry, SoundCloud guest provider
(client_id discovery, search/track/playlist/artist/related/home/resolve),
playback seam for remote streams, real Search UI over SoundCloud tracks.
Sign-in (WKWebView cookie) is deferred to pass 3; guest playback (sq ~128k AAC
HLS) is the pass-2 target. No `stream_url_cache` in pass 2: SoundCloud signed
HLS URLs are resolved fresh per play and re-resolved on item failure.

### Types (ios/Ryotunes/Core/Providers/MusicProvider.swift)

```swift
enum ProviderError: Error, Equatable, Sendable {
    case signInRequired, unavailable, notFound, unsupported, offline
    case http(Int)
    case decoding(String)
    var userMessage: String { get }   // short English copy for UI
}

struct StreamInfo: Sendable, Equatable {
    let url: URL
    let headers: [String: String]     // extra HTTP headers (usually empty)
    let codec: String?                // "aac", "mp3", "opus", "flac", ...
    let expiresAt: Date?
    init(url: URL, headers: [String: String] = [:], codec: String? = nil, expiresAt: Date? = nil)
}

enum SearchKind: String, Sendable, CaseIterable, Identifiable {
    case tracks, albums, playlists, artists
    var id: String { rawValue }
    var title: String { get }         // "Tracks", "Albums", "Playlists", "Artists"
}

struct SearchPage: Sendable, Equatable {
    let tracks: [Track]
    let next: String?                 // opaque continuation token for searchMore
    init(tracks: [Track], next: String? = nil)
}

enum BrowseItemKind: String, Codable, Sendable { case song, album, playlist, artist, station }

struct BrowseItem: Identifiable, Hashable, Codable, Sendable {
    let id: String                    // provider-qualified id
    let kind: BrowseItemKind
    let title: String
    let subtitle: String?             // "Artist", "12 tracks", ...
    let thumbnailURL: URL?
    let provider: ProviderID
}

struct Shelf: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let items: [BrowseItem]
}

struct PlaylistPage: Sendable, Equatable {
    let id: String
    let title: String
    let subtitle: String?
    let thumbnailURL: URL?
    let tracks: [Track]
}

struct ArtistPage: Sendable, Equatable {
    let id: String
    let name: String
    let thumbnailURL: URL?
    let topTracks: [Track]
    let albums: [BrowseItem]
    let playlists: [BrowseItem]
}

struct LibrarySnapshot: Sendable, Equatable {
    let likedTracks: [Track]
    let playlists: [BrowseItem]
    let albums: [BrowseItem]
    let artists: [BrowseItem]
    static let empty: LibrarySnapshot
}

protocol MusicProvider: Sendable {
    var id: ProviderID { get }
    func home() async throws -> [Shelf]
    func search(_ query: String, kind: SearchKind, offset: Int, limit: Int) async throws -> SearchPage
    func searchMore(_ token: String) async throws -> SearchPage
    func track(id: String) async throws -> Track
    func playlist(id: String) async throws -> PlaylistPage
    func artist(id: String) async throws -> ArtistPage
    func related(trackID: String) async throws -> [Track]
    func resolveStream(_ track: Track) async throws -> StreamInfo
    func library() async throws -> LibrarySnapshot
    func rate(trackID: String, rating: Rating) async throws
}
// extension MusicProvider: convenience `search(_:kind:)` (offset 0, limit 20),
// `library()` default `.empty`? No — providers implement it (guest: throws .signInRequired
// or returns empty; SoundCloud guest returns .empty).
```

### Registry (same file)

```swift
final class ProviderRegistry: Sendable {
    let providers: [ProviderID: any MusicProvider]   // immutable after init
    init(providers: [any MusicProvider])
    func provider(for id: ProviderID) -> (any MusicProvider)?
    func provider(forTrack track: Track) -> (any MusicProvider)?  // providers[track.source]
    func resolveStream(for track: Track) async throws -> StreamInfo
    var available: [any MusicProvider] { get }       // stable order: soundcloud, youtube, tidal
}
```
`AppEnvironment` gets `let providers: ProviderRegistry` (built in init from the
providers registered in pass 2: SoundCloud only).

### SoundCloud (ios/Ryotunes/Core/Providers/SoundCloud/)

- `SoundCloudModels.swift`: Decodable structs mirroring Go `models.go`
  (SCTrack, SCUser, SCPlaylist, SCSystemPlaylist, SCTranscoding, SCFormat,
  SCCollection<Item>, SCHomeSelection, SCLibraryLikes). IDs: `sc:track:<n>`,
  `sc:user:<n>`, `sc:playlist:<n>`, `sc:system:<permalink>`; `Track.source = .soundcloud`,
  `artists = [user.username]`, `artistID = sc:user:<id>`, `album = ""`,
  `duration = ms / 1000`, thumbnail = artwork_url ?? user.avatar_url upgraded
  `-large.` → `-t500x500.`; `Track.id` stays provider-qualified.
- `SoundCloudClientID.swift`: actor; cached in settings key `soundcloud_client_id`;
  scrape `https://soundcloud.com/` with Chrome UA, regex script srcs
  `https://a-v2\.sndcdn\.com/assets/[^"]+\.js` (reverse order), fetch JS, regex
  `client_id\s*[:=]\s*"([A-Za-z0-9]{32})"`, validate `^[A-Za-z0-9]{32}$`, persist.
  Fallback public client id `3uJIGBRwdofKn6QKzONvDxUM1Vs4bTv9` if scraping fails;
  `invalidate()` forces re-discovery on 401/403.
- `SoundCloudClient.swift`: actor wrapping URLSession (Chrome UA, 60 s timeout,
  ephemeral). `get` adds `client_id`; on 401/403 public → invalidate + retry once;
  404 → .notFound; 429 → bounded backoff (1s, 2s, 4s) then throw; 5xx/URLError → .offline.
  `resolveStream`: `GET /tracks/{id}` → pick transcoding with `format.protocol == "hls"`
  and mime containing `mp4` (prefer quality "hq" then "sq") or `mpeg`; reject
  `cbc-encrypted-hls`/`ctr-encrypted-hls`/progressive; then `GET <transcoding.url>?client_id=&track_authorization=<track_authorization>` → `{url}` → StreamInfo(url, codec: "aac"|"mp3").
- `SoundCloudProvider.swift`: `MusicProvider` for `.soundcloud`; search tracks
  (`/search/tracks?q=&limit=20&offset=`), track (`/tracks/{id}`), playlist
  (`/playlists/{id}`, system playlists `/system-playlists/soundcloud%3Asystem-playlists%3A<permalink>`),
  artist (`/users/{id}` + `/tracks` + `/albums` + `/playlists_without_albums`), related
  (`/tracks/{id}/related`), home (`/mixed-selections?limit=20`), hydrate playlist stubs
  via `/tracks?ids=` chunks of 50. `library()` guest → `.empty`; `rate()` → throws `.signInRequired`.
  Settings keys: `soundcloud_client_id`; document in ios/PERSISTENCE.md.

### Playback seam (ios/Ryotunes/Core/Playback/)

```swift
struct TrackStreamResolver: Sendable {
    let resolve: @Sendable (Track) async throws -> StreamInfo
    let canPlay: @Sendable (Track) -> Bool
    static func localOnly(musicRoot: URL) -> TrackStreamResolver
}
```
- `PlaybackController.init(settings:musicRoot:resolver:)` — `resolver` defaults to
  `.localOnly(musicRoot: musicRoot)` (local: resolve file URL under `musicRoot`, missing → `.unavailable`;
  `canPlay` = local && file exists). `restore()` keeps entries where `resolver.canPlay(track)`.
- Loading a track: resolve stream asynchronously (Task with generation token), then
  build `AVPlayerItem` from `StreamInfo.url` (pass `AVURLAssetHTTPHeaderFieldsKey`
  only when headers are non-empty). Preload only when the next stream is local (or
  skip remote preload in pass 2). On `.AVPlayerItemFailedToPlayToEndTime` for a
  remote track, re-resolve once and retry before advancing/pausing.
- `AppEnvironment` builds the resolver from `ProviderRegistry` + local paths.

### UI (ios/Ryotunes/UI/SearchView.swift)

- Real search: Lithic search field (enabled), debounced (~300 ms) query, search
  SoundCloud tracks via `env.providers.provider(for: .soundcloud)`, results list in
  Lithic track rows (artwork, title, artist, duration), tap → play results as queue
  from index; context menu Play / Play next / Add to queue; loading seal, error state
  with retry, honest empty states ("Search SoundCloud", "No results for …"), cancel
  button. Pagination via `searchMore` on reaching the end (optional if simple).
- HomeView/RadioView stay honest placeholders in pass 2.

### Tests

- `ios/RyotunesTests/SoundCloudTests.swift`: decode fixture JSON for track/playlist/
  user/mixed-selections; artwork upgrade; transcoding choice (hls mp4 > mpeg, reject
  DRM/progressive); ID mapping; client_id regex extraction from sample HTML/JS;
  provider error mapping from HTTP status (with injectable URLProtocol or pure helpers).
- `PlaybackTests.swift`: restore keeps remote entries when `canPlay` true, drops when false.

### Pass 2 lanes (disjoint scopes)

- providers (@fixer): Core/Providers/**, RyotunesTests/SoundCloudTests.swift, ios/PERSISTENCE.md
- playback (@fixer): Core/Playback/**, App/AppEnvironment.swift, RyotunesTests/PlaybackTests.swift
- design (@designer): UI/SearchView.swift (+ UI copy polish), ios/DESIGN.md
