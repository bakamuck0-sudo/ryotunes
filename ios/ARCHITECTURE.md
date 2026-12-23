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

## Pass 3 contract — SoundCloud sign-in + YouTube Music

Scope: SoundCloud account sign-in (WKWebView cookie → `soundcloud_auth`, personal
requests, likes/library, rate), YouTube Music guest provider (InnerTube WEB_REMIX,
visitorData, JS cipher via JavaScriptCore, audio/mp4 streams, search/home/playlist/
artist/related), and the UI surfaces those unlock (real Home shelves, playlist &
artist pages, Search provider switch, SoundCloud sign-in in Settings).

### SoundCloud auth (ios/Ryotunes/Core/Providers/SoundCloud/)

```swift
struct SoundCloudAuth: Codable, Equatable, Sendable {
    let accessToken: String
    let clientID: String
    let expiresAt: Date
    let username: String
    let userID: String
    let subject: String?
}
```
Stored as JSON in settings key `soundcloud_auth` (same shape as Go minus `source`).

```swift
@MainActor @Observable final class SoundCloudAuthController {
    private(set) var auth: SoundCloudAuth?
    var isSignedIn: Bool { auth != nil }
    var username: String? { auth?.username }
    init(settings: SettingsStore)                       // loads soundcloud_auth
    func validAuth() -> SoundCloudAuth?                 // nil when expired (30 s margin)
    func signIn() async throws                          // WKWebView sheet → cookie → prove → store
    func signOut()                                      // clears key + soundcloud.com cookies
    func handleRejected()                               // 401/403 from personal call → clear
    // test seam: init(settings:) + func adopt(_ auth: SoundCloudAuth)
}
```
`signIn()` presents a `UIViewController` hosting a `WKWebView` (WebKit, `WKWebsiteDataStore.default()`)
loading `https://soundcloud.com/signin`; polls `httpCookieStore.getAllCookies()` for
`oauth_token` (domain contains `soundcloud.com`), decodes JWT payload (base64url:
`exp`, `client_id`/`azp`, `sub`), proves with `GET /me?client_id=<cid>` +
`Authorization: OAuth <token>`, stores `SoundCloudAuth`, dismisses. User cancel /
dismiss → `CancellationError`. 5 min timeout → `ProviderError.offline`. Finds the
top-most presented view controller itself (no arguments).

`SoundCloudClient` changes:
- `init(clientID:session:auth:onAuthRejected:)` where `auth: @escaping @Sendable () async -> SoundCloudAuth?`
  and `onAuthRejected: @escaping @Sendable () async -> Void` (defaults: nil/{} so existing tests compile).
- `get(_:query:personal:)` — when `personal` or a valid (unexpired) auth exists, send
  `Authorization: OAuth <accessToken>`; expired token omitted from public requests.
  401/403: public (no token sent) → invalidate client_id + rediscover + retry once;
  with token (personal or attached) → `onAuthRejected()` + throw `.signInRequired`.
- `resolveStream`: send Authorization when valid auth exists (Go+ `hq` transcodings);
  keep hq > sq preference.
- `rate(trackID:rating:)`: `.liked` → PUT `/users/{me}/track_likes/{id}`, `.none` → DELETE,
  `.disliked` → throw `.unsupported`; `me` from auth userID.
- `library()`: requires valid auth (else `.signInRequired`): `/me` → userID,
  `/users/{me}/likes?limit=50` (follow `next_href`, cap 10 pages) → likedTracks,
  `/users/{me}/playlists?limit=50` → split by `is_album` into albums/playlists BrowseItems.
  `SoundCloudProvider.library()` throws `.signInRequired` when signed out (update the
  pass-2 test that expected `.empty`).
- `SoundCloudProvider` gains `init(settings: SettingsStore? = nil, session: URLSession? = nil,
  auth: (@Sendable () async -> SoundCloudAuth?)? = nil, onAuthRejected: (@Sendable () async -> Void)? = nil)`;
  existing `SoundCloudProvider(settings:session:)` and `init(client:)` keep working.

`AppEnvironment` gains `let soundCloudAuth: SoundCloudAuthController` and registers
`[SoundCloudProvider(settings: settings, auth: { [weak auth] in auth?.validAuth() }, onAuthRejected: { ... }),
YouTubeProvider(settings: settings)]`.

### YouTube Music (ios/Ryotunes/Core/Providers/YouTube/)

Guest only (sign-in deferred to pass 4): `library()` throws `.signInRequired`,
`rate()` throws `.signInRequired`. Go reference: `internal/provider/youtube/*`.

- `YouTubeClient.swift` (actor): `POST https://music.youtube.com/youtubei/v1/<endpoint>?prettyPrint=false`,
  WEB_REMIX client (`clientName: "WEB_REMIX"`, `clientVersion: "1.20260213.01.00"`,
  `gl: "US"`, `hl: "en"`, `visitorData`), headers `X-YouTube-Client-Name: 67`,
  `X-YouTube-Client-Version`, `X-Goog-Visitor-Id`, `Origin`/`Referer: https://music.youtube.com`,
  browser UA; `visitorData` from `GET https://music.youtube.com/sw.js_data` (strip `)]}'`,
  JSON `root[0][2]` first string starting `Cgt`/`Cgs`), cached in settings key
  `youtube_visitor_data` (5 min refresh cooldown, heal once on bot-gate);
  retries 3× on 5xx/429; error mapping like SoundCloud (`.offline`, `.notFound`, `.http`).
  No `key=` query parameter.
- `YouTubeCipher.swift`: fetch `https://www.youtube.com/iframe_api` → regex
  `player\\?/([0-9A-Za-z_-]+)` → `https://www.youtube.com/s/player/<hash>/player_ias.vflset/en_GB/base.js`;
  cache JS under `LocalPaths.dataRoot/CipherCache/` (6 h TTL, invalidate + retry once);
  extract `signatureTimestamp` (`signatureTimestamp|sts"?:=(\d{4,})`), sig function name
  and n function name (Go regexes in `cipher.go`), evaluate helpers + function in
  `JSContext` (JavaScriptCore), `sig(_:)` / `n(_:)` transforms; pure helpers testable.
- `YouTubeModels.swift` + parser: ordered JSON walk (`musicResponsiveListItemRenderer`,
  `playlistPanelVideoRenderer`, `musicTwoRowItemRenderer`, `musicCardShelfRenderer`,
  `musicCarouselShelfRenderer`, `musicShelfRenderer`, `chipCloudChipRenderer`).
  `Track.id` = raw videoId (no prefix, matching Go `ProviderOf` default), `source = .youtube`,
  artists from `UC…` runs (artistID first), album/albumID from `MPRE…`/`OLAK…` runs,
  duration parsed from `m:ss`/`h:mm:ss`, thumbnail = largest of the renderer's own
  thumbnails (yt3/googleusercontent upgraded to `=w544-h544-l90-rj` for covers),
  filter `IsVideo` rows out of search/home/artist/next.
- `YouTubeProvider.swift`: `final class YouTubeProvider: MusicProvider, Sendable`,
  `init(settings: SettingsStore? = nil, session: URLSession? = nil)` (+ injectable client for tests).
  - `home()`: `browse {browseId:"FEmusic_home"}` → shelves.
  - `search(_:kind:offset:limit:)`: `search {query, params}` with Go's encoded params
    (songs `EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D`, albums `EgWKAQIYAWoKEAkQChAFEAMQBA%3D%3D`,
    artists `EgWKAQIgAWoKEAkQChAFEAMQBA%3D%3D`, playlists `EgeKAQQoAEABagoQAxAEEAoQCRAF`);
    ignore offset/limit; `next` = first continuation token; `searchMore(token)`.
  - `track(id:)`: `player {videoId}` → videoDetails (title/author/lengthSeconds/thumbnail).
  - `playlist(id:)`: prepend `VL` if missing; drop rows with `setVideoId == "to_be_updated_by_client"`;
    retry blank page up to 4× (~400 ms·attempt); title/subtitle/thumbnail from header.
  - `artist(id:)`: `browse {browseId: id}` → topTracks (filtered) + albums/playlists from shelves.
  - `related(trackID:)`: `next {videoId, playlistId: "RDAMVM"+id, isAudioOnly: true}` filtered.
  - `resolveStream(_:)`: `player` endpoint with client chain `[VISIONOS, ANDROID_VR_1_65_10,
    ANDROID_VR_1_43_32]` (Go client table `clients.go`), body `{videoId, contentCheckOk: true,
    racyCheckOk: true, playbackContext:{contentPlaybackContext:{html5Preference:"HTML5_PREF_WANTS",
    signatureTimestamp: sts}}}`; `playabilityStatus` bot-gate (`LOGIN_REQUIRED` + reason contains
    "not a bot") → refresh visitorData once + retry; choose `audio/mp4` `mp4a` (141 > 140 > 139)
    before opus; `url` or `signatureCipher`/`cipher` (decipher sig, append `signature`/`sp`,
    transform `n`); fallback `streamingData.hlsManifestUrl`; `StreamInfo(url, headers: [Origin,
    Referer, User-Agent: clientUA], codec: "aac", expiresAt: parsed from URL `expire` param)`.
  - `library()` / `rate()` throw `.signInRequired`; `searchMore` etc. per contract.
- `YouTubeTests.swift`: inline JSON fixtures for search/playlist/artist/home/next parsing,
  duration/thumbnail helpers, format selection (mp4a preferred over opus), expiry parsing,
  `VL` normalization, cipher excerpt (copy `internal/provider/youtube/testdata/player_excerpt.js`
  into `ios/RyotunesTests/Fixtures/player_excerpt.js` if it fits, or inline a small JS snippet),
  bot-gate mapping, client error mapping with URLProtocol stub.

### UI (ios/Ryotunes/UI/, Design/)

- **Search**: provider switch (Lithic chips: SoundCloud / YouTube) driving
  `env.providers.provider(for:)`; copy and empty/error states follow the chosen provider.
- **Home**: real shelves: load `provider.home()` for SoundCloud and YouTube
  concurrently (`async let`), render horizontal Lithic shelves of `BrowseItem`s
  (artwork, title, subtitle); `song` items play; `playlist`/`album` items open
  `PlaylistDetailView`; `artist` items open `ArtistDetailView`. Loading seal, per-provider
  error state (don't hide the other provider's shelves), empty state when no providers.
- **PlaylistDetailView / ArtistDetailView** (new): push in a NavigationStack inside the
  Home/Search place (or full-screen cover — designer's call, must feel Lithic): header
  (artwork, title, subtitle), Play all plaque, track rows (`LithicTrackRow` reused:
  tap plays page tracks from index, context menu Play / Play next / Add to queue),
  `ArtistDetailView` shows top tracks + albums/playlists shelves that push further.
  Loading/error/empty states. Load via `provider.playlist(id:)` / `provider.artist(id:)`
  where provider = `env.providers.provider(forTrack:)` / `provider(for:)`.
- **Settings**: SoundCloud account row: signed out → "Sign in to SoundCloud" plaque
  calling `Task { try await env.soundCloudAuth.signIn() }` (show progress, error dialog on
  failure, placard on success); signed in → username + "Sign out" calling `signOut()`.
  Library stats unchanged. Update `ios/DESIGN.md`.

### Pass 3 lanes (disjoint scopes)

- soundcloud-auth (@fixer): Core/Providers/SoundCloud/**, RyotunesTests/SoundCloudTests.swift,
  App/AppEnvironment.swift
- youtube (@fixer): Core/Providers/YouTube/**, RyotunesTests/YouTubeTests.swift (+ Fixtures)
- design (@designer): UI/**, Design/**, ios/DESIGN.md
- PERSISTENCE.md: keys `soundcloud_auth`, `youtube_visitor_data` documented by the orchestrator.

## Pass 4 contract — TIDAL provider + library UI

Scope: TIDAL provider (device-code OAuth, search/browse, BTS FLAC playback,
library, rate, home), TIDAL sign-in UI in Settings, and provider library
sections in the Library place (SoundCloud likes/playlists, TIDAL favorites).
Go reference: `internal/provider/tidal/{auth.go,tidal.go,stream.go,models.go}`.

### Auth (ios/Ryotunes/Core/Providers/Tidal/TidalAuth.swift)

```swift
struct TidalAuth: Codable, Equatable, Sendable {
    // snake_case CodingKeys matching Go's tidal_auth JSON blob
    let accessToken: String        // access_token
    let refreshToken: String?      // refresh_token
    let expiresAt: Int64           // expires_at (unix seconds)
    let userID: UInt64             // user_id
    let countryCode: String        // country_code (default "US")
    let entitlement: String        // "standard" | "hires"
    let username: String?          // username
    let profileName: String?       // profile_name
    var isExpired: Bool { ... }    // expiresAt <= now + 60
}

struct TidalDeviceCode: Equatable, Sendable {
    let deviceCode: String
    let userCode: String
    let verificationURI: String          // "https://..." (prefixed if bare)
    let verificationURIComplete: String? // preferred link for the UI
    let expiresIn: Int                   // seconds (default 300)
    let interval: Int                    // polling interval (>= 1 s)
}
```
Stored as JSON in settings key `tidal_auth`. A stored auth without a non-empty
`refresh_token` is not signed in (drop it on load).

```swift
@MainActor @Observable final class TidalAuthController {
    private(set) var auth: TidalAuth?
    private(set) var pendingCode: TidalDeviceCode?
    private(set) var isSigningIn: Bool
    var isSignedIn: Bool { auth != nil }
    var displayName: String? { auth?.profileName ?? auth?.username }
    init(settings: SettingsStore, session: URLSession = .shared)
    func currentAuth() -> TidalAuth?          // stored auth (may be near expiry; client refreshes)
    func startSignIn() async throws           // POST device_authorization → sets pendingCode
    func pollForToken() async throws          // polls token endpoint every interval until expiresIn
    func cancelSignIn()                       // stops polling, clears pendingCode
    func signOut()                            // clears tidal_auth + state
    func handleRejected()                     // invalid_grant/access_denied → clear
    func persist(_ auth: TidalAuth)           // adopt/refresh write-through
    // test seam: adopt(_ auth: TidalAuth), pure token-response decoding helpers
}
```
Device flow (Go `auth.go:200-278`): device client `fX2JxdmntZWK0ixT` / secret
`1Nn9AfDAjxrgJFJbKNWLeAyKGVGmINuXPPLHVXAvxAg=`, scope `r_usr w_usr`,
`POST https://auth.tidal.com/v1/oauth2/device_authorization` (form client_id, scope)
→ deviceCode/userCode/verificationUri/verificationUriComplete/expiresIn/interval;
`POST https://auth.tidal.com/v1/oauth2/token` (form client_id, client_secret,
device_code, grant_type=urn:ietf:params:oauth:grant-type:device_code, scope) →
`authorization_pending` / `slow_down` keep polling (respect interval, add delay on
slow_down), `expired_token` → stop with error, success → `access_token`,
`refresh_token?`, `expires_in?` (default 3600), `user{userId,countryCode,username}`
→ `adopt` (expiresAt = now + expires_in, countryCode default "US", entitlement
"standard"), then GET `/users/{uid}?countryCode=` for `profileName`, persist.
Cancel → `CancellationError`; timeout → error. Polling must stop if `cancelSignIn()`
or `signOut()` is called.

### Client (ios/Ryotunes/Core/Providers/Tidal/TidalClient.swift)

Actor; base `https://api.tidal.com/v1`; every request: `Authorization: Bearer
<access_token>`, `User-Agent` (e.g. `Ryotunes/1.0.0 (iOS)`), query
`countryCode=<auth.countryCode>`; `get`, `postForm`, `delete`.
- Token refresh single-flight when `expiresAt <= now + 60` (or on 401): POST token
  form `grant_type=refresh_token`, `refresh_token`, `scope`, `client_id`,
  `client_secret`; persist rotated token before use; missing refresh_token in
  response keeps the old one; `invalid_grant`/`access_denied` → `onRejected()` +
  `.signInRequired`; `invalid_client`/`unauthorized_client` → keep token, `.http(status)`;
  transient 5xx/URLError → `.offline` (do not sign out).
- 401: parse body `subStatus`; refresh + retry once only for `11001, 11002, 11003,
  11101, 6001` or missing subStatus; second 401 → `.signInRequired` (if refresh
  failed) or `.http(401)`; other subStatus (e.g. 4005) → `.http(status)`/`.unavailable`.
- 404 → `.notFound`; 429 → bounded retry then `.http(429)`; 5xx/URLError → `.offline`.
- Signed out → catalogue calls throw `.signInRequired` (Go requires auth for search too).
- `init(clientID:auth:onAuthRejected:onPersist:session:apiBase:authBase:)` with
  `auth: @Sendable () async -> TidalAuth?`, `onAuthRejected: @Sendable () async -> Void`,
  `onPersist: @Sendable (TidalAuth) async -> Void` (defaults for tests).

### Provider (ios/Ryotunes/Core/Providers/Tidal/TidalProvider.swift)

`final class TidalProvider: MusicProvider, Sendable`, `id = .tidal`,
`init(settings:session:auth:onAuthRejected:onPersist:)` convenience + `init(client:)`
for tests. IDs: `tidal:track:<n>`, `tidal:artist:<n>`, `tidal:album:<n>`,
`tidal:playlist:<uuid>`, `tidal:mix:<id>`. Track mapping: artists = names,
artistID = `tidal:artist:<first.id>`, album/albumID from `album{id,title}`,
duration = seconds, thumbnail = cover 320, source `.tidal`; cover URL
`https://resources.tidal.com/images/<cover with "-"→"/">/<size>x<size>.jpg`
(320 cards/rows, 1280 page headers).
- `search(_:kind:offset:limit:)`: GET `/search?query=&limit=&offset=` → tracks;
  `next` token (e.g. base64url JSON `{query, offset}`) when `offset+count < total`;
  `searchMore(token)`; other kinds → empty SearchPage.
- `track(id:)`: GET `/tracks/{n}`.
- `playlist(id:)` dispatch: `tidal:album:<n>` → GET `/albums/{n}` + `/albums/{n}/tracks`
  (all pages, limit=100) → PlaylistPage (subtitle "Artist · Album · YYYY", cover 1280);
  `tidal:playlist:<uuid>` → `/playlists/{uuid}` + `/playlists/{uuid}/tracks`;
  `tidal:mix:<id>` → `/mixes/{id}` + `/mixes/{id}/items`.
- `artist(id:)`: `/artists/{n}` + `/artists/{n}/toptracks?limit=20` +
  `/artists/{n}/albums?limit=50` → ArtistPage (albums as `.album` BrowseItems).
- `related(trackID:)`: GET `/tracks/{n}/radio?limit=20` (exclude seed).
- `home()`: signed out → `[]`; signed in → shelves from `library()` ("Your playlists",
  "Your tracks" as `.song` cards, "Your albums") + "Mixes for you" from
  `/pages/home?deviceType=BROWSER` (walk JSON for mix entries).
- `resolveStream(_:)`: GET `/tracks/{n}/playbackinfopostpaywall?audioquality=LOSSLESS&
  playbackmode=STREAM&assetpresentation=FULL&immersiveaudio=false&countryCode=XX`;
  reject `assetPresentation` present and ≠ FULL; base64-decode `manifest`:
  - `application/vnd.tidal.bts`: JSON `{urls, codecs, encryptionType, keyId}`; reject
    `.unavailable` if encryptionType non-empty/≠"NONE" or keyId non-empty; return
    `StreamInfo(url: first non-empty url, headers: [:], codec: codecs ?? "flac", expiresAt: nil)`.
  - `application/dash+xml`: reject `.unavailable` in pass 4 (DASH→HLS custom-scheme
    shim deferred; document in code). Reject ContentProtection manifests.
  - missing/unknown mime or no url → `.unavailable`.
- `library()`: requires auth else `.signInRequired`: `/users/{uid}/favorites/tracks`,
  `/favorites/albums`, `/users/{uid}/favorites/artists`, `/users/{uid}/playlists`
  (all pages limit=100; favorites items are `{created, item}` envelopes).
- `rate(trackID:rating:)`: `.liked` → POST `/users/{uid}/favorites/tracks` form
  `trackIds=<n>`; `.none` → DELETE `/users/{uid}/favorites/tracks/<n>`; `.disliked` →
  `.unsupported`; signed out → `.signInRequired`.
- `AppEnvironment` gains `let tidalAuth: TidalAuthController` and registers
  `TidalProvider(settings:auth:onAuthRejected:onPersist:)` after SoundCloud and YouTube.

### UI (ios/Ryotunes/UI/, Design/)

- **Settings**: TIDAL account section (same Lithic pattern as SoundCloud):
  signed out → "Sign in to TIDAL" plaque → `startSignIn()`; while `pendingCode != nil`
  show the user code in large mono type, a link/plaque to open
  `verificationURIComplete ?? verificationURI` (`UIApplication.shared.open`), a lapis
  working seal + "Waiting for TIDAL…", and Cancel (`cancelSignIn`); `pollForToken()`
  in a Task; success → placard "Signed in as …", failure → dialog, CancellationError
  silent. Signed in → display name, country/quality label ("Lossless"), Sign out.
- **Library place**: keep "On this iPhone" (local tracks) and add provider library
  sections: when `env.soundCloudAuth.isSignedIn` → load `provider(.soundcloud).library()`
  and show "Liked on SoundCloud" (tracks via LithicTrackRow) + playlists/albums cards
  pushing PlaylistDetailView (reuse NavigationStack + BrowseRoute pattern from Home);
  when `env.tidalAuth.isSignedIn` → `provider(.tidal).library()` → "Liked on TIDAL" +
  albums/playlists; signed-out providers show a quiet "Sign in … in Settings" line
  (no fake data). Loading/error/empty states per section; pull-to-refresh reloads
  both local and provider libraries. Import/delete flows for local stay unchanged.
- **NowPlaying / rows (optional if cheap)**: like/rate plaque when the current track's
  provider is signed in, calling `provider.rate(trackID:rating:)` (liked ↔ none).
- Update `ios/DESIGN.md`.

### Tests (ios/RyotunesTests/TidalTests.swift)

Offline fixtures + URLProtocol stub (own stub class name): auth JSON decode/encode
snake_case, device_authorization decode, token polling pending→slow_down→success,
expired_token, adopt (expires_at, countryCode default), refresh on near-expiry
(rotated token persisted), invalid_grant → `.signInRequired` + rejected callback,
401 subStatus table (refresh+retry vs plain error), 404/429/5xx mapping, search
fixtures + next token, album/playlist/mix dispatch via `playlist(id:)`, artist,
related radio, library favorites envelopes + pagination, rate POST/DELETE/unsupported,
home shelves signed in/out, BTS manifest decode (direct FLAC URL, reject encryptionType/
keyId, reject non-FULL), DASH → `.unavailable`, ID/cover URL mapping, provider error
mapping.

### Pass 4 lanes (disjoint scopes)

- tidal (@fixer): Core/Providers/Tidal/**, RyotunesTests/TidalTests.swift,
  App/AppEnvironment.swift
- design (@designer): UI/**, Design/**, ios/DESIGN.md
- PERSISTENCE.md `tidal_auth` key + GRDB migration notes: orchestrator.

## Pass 5 contract — YouTube sign-in + Radio + like affordance

Scope: YouTube Music account sign-in (WKWebView cookies + SAPISIDHASH → library,
rate, personal home), Radio provider (radio-browser directory, live stream
resolve) + real RadioView, and a like toggle in Now Playing for signed-in
providers. Go references: `internal/provider/youtube/{auth.go,transport.go,browse.go,write.go}`,
`internal/provider/radio/radio.go`.

### YouTube auth (ios/Ryotunes/Core/Providers/YouTube/YouTubeAuth.swift)

```swift
struct YouTubeAuth: Codable, Equatable, Sendable {
    struct Cookie: Codable, Equatable, Sendable {
        let name: String
        let value: String
        let domain: String
        let path: String
        let expiresAt: Date?
        let secure: Bool
    }
    let cookies: [Cookie]        // youtube.com / google.com cookies from the WKWebView session
    let accountName: String?     // activeAccountHeaderRenderer.accountName / channelHandle
    let email: String?
    let channelID: String?       // browseId (UC…)
    let updatedAt: Date
    var sapisid: String? { ... } // SAPISID or __Secure-3PAPISID cookie value
    func cookieHeader() -> String // non-expired cookies for youtube.com/.music.youtube.com, sorted, most-specific host wins
}
```
Stored as JSON in settings key `youtube_auth`. `YouTubeAuthController`
(`@MainActor @Observable`, same pattern as SoundCloudAuthController):
- `private(set) var auth: YouTubeAuth?`, `isSignedIn`, `displayName` (`accountName ?? email`)
- `init(settings: SettingsStore, session: URLSession = .shared)`
- `func currentAuth() -> YouTubeAuth?` (nil if expired? cookies carry own expiry; return stored auth)
- `func signIn() async throws` — presents a `UIViewController` hosting a `WKWebView`
  (default data store) loading `https://music.youtube.com/` (if not signed in the page
  offers Sign in → accounts.google.com; alternatively load
  `https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F`);
  poll `WKWebsiteDataStore.default().httpCookieStore.getAllCookies()` every ~1 s and on
  navigation finish until cookies include `SAPISID` or `__Secure-3PAPISID` (domain
  contains `youtube.com` or `google.com`); also look for `SID`/`HSID`/`SSID`/`APISID`
  cookies; once found, snapshot all youtube.com/google.com cookies, call
  `account/account_menu` (via `YouTubeClient`/URLSession with SAPISIDHASH headers) to
  get `accountName`/`email`/`channelHandle`/`browseId`; adopt + persist; dismiss.
  User cancel / dismiss → `CancellationError`; 5 min timeout → `ProviderError.offline`;
  missing presenter → `.unavailable`. Clear stale youtube/google cookies before
  presenting (same fix as SoundCloud sign-in). Visible Cancel control.
- `func signOut()` — clears settings key + state and deletes youtube.com/google.com cookies
  from the WKWebsiteDataStore (async, chained task like SoundCloud).
- `func handleRejected()` — clears settings key + state (401/403 on an authenticated call).
- `func persist(_ auth: YouTubeAuth)` / `func adopt(_ auth: YouTubeAuth)` (test seam).
- Pure testable helpers: `static func cookieHeader(from cookies: [Cookie], now: Date) -> String`,
  `static func sapisidHash(sapisid: String, origin: String, now: Date) -> String`
  (epoch + "_" + hex(sha1("<epoch> <SAPISID> https://music.youtube.com")) — use CryptoKit),
  `static func auth(from cookies: [HTTPCookie], account: ...)`.

`YouTubeClient` changes:
- `init(settings:session:apiBase:retryDelays:visitorCooldown:now:auth:onAuthRejected:)` with
  `auth: (@Sendable () async -> YouTubeAuth?)? = nil`, `onAuthRejected: (@Sendable () async -> Void)? = nil`.
- Authenticated requests (when auth present with sapisid): add `Cookie: <cookieHeader>`,
  `Authorization: SAPISIDHASH <epoch>_<sha1hex>`, `X-Origin`/`Origin`/`Referer` as today;
  add `context.user.onBehalfOfUser` only if `dataSync` available (optional; skip if not parsed).
- `post(_:body:client:authenticated: Bool = false)`: when authenticated and no valid auth →
  throw `.signInRequired`; 401/403 with auth → try `onAuthRejected`? Only on definite auth
  rejection (e.g. 401); for 403 bot-gate keep existing mapping.
- `accountMenu()` helper: POST `account/account_menu` with authenticated WEB_REMIX client →
  parse `activeAccountHeaderRenderer.{accountName, email, channelHandle, browseId}`.
- `browse` continuation helper: `browseMore(token:)` (POST `browse?ctoken=<token>&continuation=<token>&type=next`
  with empty body — mirror Go `browseMore`).

`YouTubeProvider` changes:
- `init(settings:session:auth:onAuthRejected:)` convenience (defaults keep existing call sites).
- `library()`: requires auth else `.signInRequired`: `browse VLLM` → liked tracks (parseTracks,
  first page + continuation up to 20 pages via browseMore) → `LibrarySnapshot.likedTracks`;
  grids `FEmusic_liked_playlists`, `FEmusic_liked_albums`,
  `FEmusic_library_corpus_track_artists` (each with continuation up to 20 pages) →
  playlists/albums/artists BrowseItems.
- `rate(trackID:rating:)`: requires auth else `.signInRequired`: `.liked` → POST `like/like`,
  `.disliked` → POST `like/dislike`, `.none` → POST `like/removelike`, body
  `{"target": {"videoId": "<videoId>"}}` (strip any prefix; ids are raw videoIds), authenticated.
- `home()`: same `FEmusic_home` browse, now authenticated when signed in (personal shelves
  appear automatically).

`AppEnvironment`: add `let youtubeAuth: YouTubeAuthController`; construct
`YouTubeAuthController(settings: settings)`; build `YouTubeProvider(settings: settings,
auth: { await MainActor.run { youtubeAuth.currentAuth() } },
onAuthRejected: { await MainActor.run { youtubeAuth.handleRejected() } })`.

### Radio (ios/Ryotunes/Core/Providers/Radio/RadioProvider.swift)

Go reference `internal/provider/radio/radio.go`: Radio Browser API, servers
`https://de1.api.radio-browser.info`, `https://nl1.api.radio-browser.info`,
`https://at1.api.radio-browser.info` (fallback list; optional discovery via
`https://all.api.radio-browser.info/json/servers` — keep fallback list simple),
UA `Ryotunes/1.0.0 (iOS)`.
```swift
struct RadioStation: Codable, Equatable, Sendable {
    let uuid: String            // stationuuid
    let name: String
    let url: String             // url_resolved (preferred) or url, https preferred
    let favicon: String?
    let codec: String?
    let bitrate: Int
    let country: String?
    let tags: String?
    let votes: Int?
}
```
- `normalize`: require valid UUID (`8-4-4-4-12` hex), non-empty name, non-empty http(s)
  url (prefer `url_resolved`, fallback `url`); skip otherwise.
- Station → `Track`: `id = "RYOTUNES_RADIO:<uuid>"`, `title = name`,
  `artists = ["Live Radio"]`, `album = "Internet Radio"`,
  `thumbnailURL = favicon` (if non-empty), `source = .radio`, `duration = 0`.
- Station → `BrowseItem`: `id = "RYOTUNES_RADIO:<uuid>"`, `kind = .station`,
  `title = name`, `subtitle = [country, tags?, codec/bitrate].compact()` (short),
  `thumbnailURL = favicon`, `provider = .radio`.
- `final class RadioProvider: MusicProvider, Sendable`, `id = .radio`,
  `init(settings: SettingsStore? = nil, session: URLSession? = nil)` (+ injectable client/base URLs for tests).
  - `home()`: GET `/json/stations/topvote?limit=36&hidebroken=true` → one shelf
    `Shelf(id: "radio:top", title: "Top stations", items: …)`.
  - `search(_:kind:offset:limit:)`: query trimmed, max 128 chars (else `.unsupported` or
    `.decoding` — use `.unsupported`? throw `ProviderError.decoding("Radio search is limited to 128 characters.")`?
    Use `.unsupported` with message? keep `.unavailable`? — simplest: clamp/return empty;
    contract: query empty → top stations; non-empty → GET `/json/stations/search?name=<q>&order=votes&reverse=true&limit=<limit>&offset=<offset>&hidebroken=true`)
    → `SearchPage(tracks: stations.map(Track.init), next: nil)`; other kinds → empty page.
  - `searchMore(_:)` → throw `.unsupported`.
  - `track(id:)`: parse uuid from `RYOTUNES_RADIO:<uuid>` (invalid → `.notFound`); lookup:
    in-memory bounded cache → GET `/json/stations/byuuid/<uuid>` → first valid station
    with matching uuid → `Track`; none → `.notFound`.
  - `playlist/artist/related` → throw `.unsupported`; `library()` → `.empty`; `rate` → `.unsupported`.
  - `resolveStream(_:)`: uuid from track.id (invalid → `.notFound`); Station(uuid) →
    `StreamInfo(url: station.url, headers: [:], codec: station.codec, expiresAt: nil)`.
  - Server fallback: on transport error/5xx try the next base URL (de1 → nl1 → at1);
    404 → `.notFound`; other errors → `.offline`.
- `AppEnvironment`: register `RadioProvider(settings: settings)` after tidal
  (registry order soundcloud, youtube, tidal, radio).

### UI (ios/Ryotunes/UI/)

- **RadioView** (replace placeholder): Lithic page head (Radio, gloss 放送, ordinal 02);
  search field (reuse `LithicSearchField`, debounced ~300 ms, min 2 chars, clear button)
  + top stations list/shelf from `provider(.radio).home()` (shelf cards or list of
  station rows: favicon ArtworkView, name, country/tags subtitle, "LIVE" chip);
  search results replace the top list while the query is non-empty (stations as
  rows); tap station → play: `provider.track(id: item.id)` → `env.playback.play(tracks: [track], startingAt: 0)`
  (show working seal on the tapped card, Lithic dialog on failure); currently playing
  station highlighted (match `env.playback.current?.id`); context menu Play / Play next /
  Add to queue; loading seal ("Loading stations"), error slab with retry, empty states
  ("No stations found for “…”", "Radio directory is not available"). Pull-to-refresh.
- **NowPlayingView**: like toggle for the current track when its provider supports rating
  and is signed in (SoundCloud via `env.soundCloudAuth.isSignedIn`, TIDAL via
  `env.tidalAuth.isSignedIn`, YouTube via `env.youtubeAuth.isSignedIn`): a Lithic icon
  plaque (heart) next to the title/transport that calls
  `provider.rate(trackID: track.id, rating: liked ? .none : .liked)`; local `@State`
  liked set keyed by track id (initial: `track.rating == .liked`), optimistic toggle,
  revert + error dialog on failure, placard "Liked"/"Removed from liked"; disabled/hidden
  for local/radio/unsigned providers. (Keep it modest; no fake counts.)
- Update `ios/DESIGN.md`.

### Tests

- `YouTubeTests.swift` additions: SAPISIDHASH vector (fixed epoch + sapisid → expected
  hex via CryptoKit), cookieHeader filtering/sorting/expiry/host precedence, auth JSON
  round-trip, account_menu parse, library (VLLM tracks + grids with continuation pages
  cap), rate endpoints (like/like, like/dislike, like/removelike body target.videoId),
  authenticated request headers (Cookie + Authorization), signed-out library/rate →
  `.signInRequired`, 401 with auth → onAuthRejected + `.signInRequired`.
- `RadioTests.swift` (new, offline URLProtocol stub, own stub class name): station JSON
  decode/normalize (url_resolved preferred, invalid uuid/url skipped, favicon, codec,
  bitrate), Track/BrowseItem mapping, provider home shelves, search query/limit/offset,
  track by uuid (cache + byuuid endpoint), resolveStream returns station URL/codec,
  server fallback de1→nl1 on 5xx/transport error, 404 → `.notFound`, invalid ids →
  `.notFound`, unsupported methods.
- `AppEnvironment` test not needed.

### Pass 5 lanes (disjoint scopes)

- youtube-auth (@fixer): Core/Providers/YouTube/** (add YouTubeAuth.swift), App/AppEnvironment.swift,
  RyotunesTests/YouTubeTests.swift
- radio (@fixer): Core/Providers/Radio/**, RyotunesTests/RadioTests.swift
- design (@designer): UI/RadioView.swift, UI/NowPlayingView.swift, Design/** (if needed), ios/DESIGN.md
- PERSISTENCE.md `youtube_auth` key: orchestrator.

## Pass 6 contract — Lyrics + history + local playlists

Scope: lyrics service (LRCLIB + lrc.red, LRC/TTML/plain parsing, matching, GRDB v2
lyrics cache) with a Now Playing lyrics panel; play history (plays table) with
"Recently played" / smart playlists; local playlists (local_playlists /
local_playlist_tracks) with CRUD + reorder + add-to-playlist UI.
Go references: `internal/lyrics/{service,providers,lrcred,parse,match,clean}.go`,
`internal/store/{plays,local,playlists}.go`, `internal/queue/events.go`.

### GRDB migration v2 (Core/Store/AppDatabase.swift)

Additive migration `"v2"` (idempotent, runs after `"v1"`):
```sql
CREATE TABLE lyrics_cache (
    track_id TEXT PRIMARY KEY,     -- "m2:" + Track.id (matcher version prefix)
    lyrics_json TEXT,              -- NULL = negative (not found) cache
    fetched_at INTEGER NOT NULL    -- unix seconds
);
```
Positive rows never expire; negative rows expire after 24 h. Document in
`ios/PERSISTENCE.md` (v2 migration section). Existing `plays`,
`local_playlists`, `local_playlist_tracks` tables from v1 are now used.

### Lyrics (ios/Ryotunes/Core/Lyrics/)

```swift
struct LyricsWord: Codable, Equatable, Sendable { let text: String; let startMS: Int?; let endMS: Int? }
struct LyricsLine: Codable, Equatable, Sendable {
    let timeMS: Int?; let endTimeMS: Int?; let text: String; let words: [LyricsWord]
}
struct Lyrics: Codable, Equatable, Sendable {
    let source: String            // "LRCLIB", "lrc.red", "Local file"
    let synced: Bool
    let instrumental: Bool
    let lines: [LyricsLine]
}
```
- `LyricsParser` (enum, pure static):
  - `parseLRC(_:)` — `[mm:ss]`, `[mm:ss.x]`, `[mm:ss.xx]`, `[mm:ss.xxx]`
    (fraction digits 1→×100, 2→×10, 3→ms), multiple stamps per line, `[offset:±ms]`
    global shift, metadata tags `[ar:…]` skipped, empty-text cues kept, stable sort
    by time; enhanced LRC `<mm:ss.xx>` word boundaries → `words`;
  - `parseTTML(_:)` — XML scan: `<p begin end>` line, `<span begin end>` word,
    `<br>` newline, `<body dur>` duration; times as `ms`, seconds, `hh:mm:ss(.f)`
    or LRC `mm:ss.xx`;
  - `parsePlain(_:)` — split lines, trim right, `synced=false`;
  - `parseInstrumental()` helper if needed; `synced` = any line has timeMS.
- `LyricsMatcher` (enum, pure static): `normalize(_:)` (lowercase → NFKD
  (`decomposedStringWithCompatibilityMapping`) → drop combining marks → keep
  letters/digits, collapse others to single space); `cleanTitle(_:)` (strip
  ` - Topic`/`VEVO`, bracketed decoration `()[]【】`, trailing ` - `/` | ` decoration,
  `feat.`/`ft.` tails, tempo words slowed/reverb/nightcore/daycore/8d/sped up →
  variant); `artistsOverlap(_:_:)`; `durationTolerance = 5` s; `variantRatio`
  0.6…1.5 (retime lines/words by ratio or drop timing if out of range);
  `diceSimilarity(_:_:)` for lrc.red titles (≥ 0.72).
- `LyricsService` (actor): `init(db: AppDatabase, session: URLSession = .shared, now: @escaping @Sendable () -> Date = { Date() })`;
  `func lyrics(for track: Track) async -> Lyrics?`:
  1. Local track (`.local`): read `<base>.lrc` then `<base>.txt` beside the audio
     file under `LocalPaths.musicRoot` (size cap 512 KiB); parse (LRC if it has
     timestamps, else plain); source "Local file".
  2. Cache: `lyrics_cache` key `"m2:" + track.id`; positive → decode; negative
     within 24 h → nil.
  3. Remote tier 1 (4 s budget, concurrent race via task group): LRCLIB
     `GET https://lrclib.net/api/get?track_name=<title>&artist_name=<first artist>[&album_name=<album>][&duration=<int>]`
     (404 = no result; JSON `{instrumental, plainLyrics, syncedLyrics}`; UA
     `Ryotunes/1.0.0 (iOS)`; honor 429 `Retry-After` via shared backoff date) and
     lrc.red `GET https://lrc.red/search.json?q=<title firstArtist>` →
     `{hits:[{isrc,title,artist,album,duration}]}` → pick best (ISRC `^[A-Z0-9]{12}$`,
     artist overlap, variant-word match, dice ≥ 0.72, duration slack 4 s, prefer
     exact title / non-byModel / album match) → top 2 → `GET /s/{isrc}.ttml` else
     `/s/{isrc}.lrc`; first synced or instrumental result wins and cancels peers;
     plain results kept as fallback.
  4. Tier 2: LRCLIB `GET /api/search?track_name&artist_name` fuzzy (synced
     candidates first, then plain).
  5. Store definitive results in `lyrics_cache` (positive; negative only when every
     source definitively found nothing). Overall budget ~12 s; network errors → nil.
  - No Boidu (401 in 2026), no NetEase/QQ/Kugou, no YouTube lyrics in pass 6.
- Tests `LyricsTests.swift` (offline URLProtocol stub, own stub class name):
  parsers (LRC variants/multi-stamp/offset/metadata/sort/enhanced words, TTML
  p/span/br/dur/time formats, plain), matcher (normalize/clean/variant/dice/
  overlap/duration), service (LRCLIB hit parsed+cached; 404 + lrc.red TTML hit;
  race with LRCLIB synced wins over slow lrc.red plain; fuzzy search fallback;
  local .lrc beside track; cache hit avoids network; negative cache 24 h TTL;
  no result → nil; 429 backoff respected).

### History (ios/Ryotunes/Core/Store/HistoryStore.swift)

```swift
final class HistoryStore: Sendable {
    init(db: AppDatabase)
    func record(_ track: Track)                       // INSERT plays(track_id, played_at, song_json); prune > 30 days
    func recentUnique(since: Date, limit: Int) -> [Track]     // newest first, dedup by track_id
    func topPlays(since: Date, limit: Int) -> [Track]         // count desc, latest play desc
    func rediscover(olderThan: Date, newerThan: Date, limit: Int) -> [Track] // latest play in window, oldest first
    func clear()
}
```
- `record` skips empty ids and radio tracks (`RYOTUNES_RADIO:` prefix / `.radio`).
- Smart playlist ids: `RYOTUNES_ON_REPEAT` (topPlays 30 d, 100),
  `RYOTUNES_RECENTLY_PLAYED` (recentUnique 7 d, 100), `RYOTUNES_REDISCOVER`
  (rediscover window 14 d…7 d ago, 100) — constants in `HistoryStore`.
- `PlaybackController`: add `var onTrackPlayed: ((Track) -> Void)?` (called on
  MainActor); fire **once per queue entry load** when playback position reaches
  `min(duration / 2, 30)` seconds (30 s when duration unknown) while playing;
  reset the per-entry flag in `loadCurrentEntry`; expose pure
  `nonisolated static func playedThreshold(duration: Double) -> Double` for tests.
- `AppEnvironment`: `let history: HistoryStore`; wire
  `playback.onTrackPlayed = { [history] track in history.record(track) }`.

### Local playlists (ios/Ryotunes/Core/Store/PlaylistStore.swift)

```swift
struct DevicePlaylist: Identifiable, Equatable, Sendable {
    let id: String; var title: String; let createdAt: Date; var updatedAt: Date; var trackCount: Int
}
final class PlaylistStore: Sendable {
    init(db: AppDatabase)
    func playlists() -> [DevicePlaylist]               // updated_at DESC, title NOCASE
    func create(title: String) throws -> DevicePlaylist   // id "RYOTUNES_LOCAL_PLAYLIST:" + 24 hex; title trimmed ≤ 150 chars, non-empty
    func rename(id: String, title: String) throws
    func delete(id: String) throws
    func tracks(in id: String) -> [Track]              // ORDER BY position, decode song_json
    func add(_ track: Track, to id: String) throws     // INSERT OR IGNORE, position = MAX+1, touch updated_at
    func remove(trackID: String, from id: String) throws  // compact positions
    func reorder(id: String, from: Int, to: Int) throws   // rewrite positions 0..n-1 in a tx, touch updated_at
}
```
- `AppEnvironment`: `let playlists: PlaylistStore`.
- Tests `HistoryTests.swift`: migration v2 creates `lyrics_cache` (and v1→v2 on
  existing DB); history record/prune/skip radio/recentUnique dedupe+order+limit/
  topPlays/rediscover/clear; playlist create/rename/delete/add dedupe/remove
  compaction/reorder/order/updated_at/trackCount; `playedThreshold` values.

### UI (ios/Ryotunes/UI/, Design/)

- **NowPlayingView lyrics panel**: a Lithic "Lyrics" plaque/icon button (near the
  like button / transport). Opens a lyrics sheet (full-screen cover or expandable
  panel, designer's call): loading seal ("Looking for lyrics…"); synced view —
  `ScrollViewReader` list of lines, active line = last with `timeMS <= position*1000`,
  active line highlighted in accent/ink, auto-scroll to active line when index
  changes (no animation under reduce motion), tap line → `env.playback.seek(to:)`;
  unsynced — centered plain text + caption "Not synced"; instrumental — "Instrumental";
  no result — "No lyrics found for “Title”"; source caption ("LRCLIB" / "lrc.red" /
  "Local file"); close control. Load via `env.lyrics.lyrics(for:)` on track change
  (`.task(id: track.id)`), cache result in @State; update highlight from
  `env.playback.position` without heavy work per tick.
- **LibraryView**: add sections above/below local music (keep existing local +
  provider library sections):
  * "Recently played" (from `env.history.recentUnique(since: now-7d, limit: 10)`):
    rows (LithicTrackRow) when non-empty, tap plays from index; hidden when empty.
  * "Playlists": device playlists as browse cards (→ `LocalPlaylistDetailView`),
    smart playlists cards ("On Repeat", "Recently Played", "Rediscover" →
    `SmartPlaylistView`), plus "New playlist" plaque (title dialog → create →
    open/refresh).
  * Local track context menu: add "Add to playlist…" → sheet/dialog listing device
    playlists + "New playlist…" → `playlists.add(track, to:)` → placard.
- **LocalPlaylistDetailView** (new, pushed via NavigationStack + BrowseRoute or its
  own route): header (title, count, "Play all"), LithicTrackRow list (tap plays
  from index; context menu Play next / Add to queue / Remove from playlist),
  Edit/reorder (`.onMove` → `reorder`), rename (dialog), delete (confirm dialog →
  delete + pop), empty state ("This playlist is empty — add songs from your library
  or Now Playing."). Loading not needed (local DB sync).
- **SmartPlaylistView** (new): loads tracks via `env.history` for the chosen smart id
  (topPlays / recentUnique / rediscover), same layout as playlist detail (no
  rename/delete/reorder).
- **NowPlayingView**: add "Add to playlist" affordance (e.g. in a menu/plaque near
  like/lyrics) for local tracks (or all tracks: device playlists can hold any Track
  — allow adding any current track).
- Update `ios/DESIGN.md`.

### Pass 6 lanes (disjoint scopes)

- lyrics (@fixer): Core/Lyrics/**, Core/Store/AppDatabase.swift (migration v2),
  RyotunesTests/LyricsTests.swift
- history (@fixer): Core/Store/HistoryStore.swift, Core/Store/PlaylistStore.swift,
  Core/Playback/PlaybackController.swift (onTrackPlayed hook + playedThreshold),
  App/AppEnvironment.swift, RyotunesTests/HistoryTests.swift
- design (@designer): UI/**, Design/** (if needed), ios/DESIGN.md
- PERSISTENCE.md v2 migration + tables: orchestrator.

## Pass 7 contract — Search filters + gapless + equalizer + downloads

Scope: kind-filtered search (tracks / albums / artists / playlists as each provider
allows, with browse cards opening existing playlist/album/artist pages), gapless
playback via `AVQueuePlayer`, a five-band parametric equalizer applied with
`MTAudioProcessingTap` to local/progressive streams (HLS plays flat on iOS 17), and
offline downloads of resolved progressive streams (YouTube Music m4a, TIDAL FLAC;
SoundCloud/Radio HLS is not downloadable this pass). Deferred: TIDAL DASH→HLS shim,
YouTube Music lyrics.
Go references: `internal/provider/{soundcloud,youtube,tidal}` search,
`internal/eq/{model,presets,response,filter}.go`, `internal/model/equalizer.go`,
`internal/queue/{resolve,events}.go` (gapless lookahead/adopt), `internal/downloads/**`
(yt-dlp replaced by native URLSession download of resolved progressive streams).

### Search (Core/Providers + UI/SearchView)

```swift
struct SearchPage: Sendable, Equatable {
    let tracks: [Track]         // .tracks results
    let items: [BrowseItem]     // .albums / .artists / .playlists results
    let next: String?           // opaque continuation
    init(tracks: [Track] = [], items: [BrowseItem] = [], next: String? = nil)
}
extension MusicProvider {
    var supportedSearchKinds: [SearchKind] { [.tracks] }   // display order
}
```
- `search(_:kind:offset:limit:)` returns `tracks` for `.tracks`, `items` for card
  kinds (tracks empty); unsupported kind returns an empty page. `searchMore(_:)`
  continues the same kind encoded inside the opaque `next` token (per provider).
- SoundCloud: `supportedSearchKinds = [.tracks, .playlists, .artists]`.
  `.tracks` unchanged. `.playlists` → `GET /search/playlists?q=&limit=&offset=` →
  `SCPlaylist.toBrowseItem()` (kind `.playlist`, id `sc:playlist:<n>`). `.artists` →
  `GET /search/users?q=&limit=&offset=` → `SCUser` → `BrowseItem(kind: .artist,
  id: sc:user:<n>, title: display name, subtitle: "Artist", thumbnail: avatar)`.
  Tokens carry kind + query + offset, paged while `next_href` exists. `.albums` empty.
- YouTube: `supportedSearchKinds = [.tracks, .albums, .artists, .playlists]`.
  Use existing `YouTubeSearchFilter` params on WEB_REMIX `search`; `.tracks` unchanged.
  Card kinds parse `musicShelfRenderer` / `musicResponsiveListItemRenderer` /
  grid entries into `BrowseItem(provider: .youtube)`; ids are the raw browse ids
  accepted by `YouTubeProvider.playlist(id:)` / `artist(id:)` (album `MPRE…`,
  playlist `VLPL…`, artist `UC…`). Continuation token encodes kind + continuation
  so `searchMore` parses the same card kind. Skip malformed/`IsVideo` rows.
- TIDAL: `supportedSearchKinds = [.tracks, .albums, .artists, .playlists]`.
  Track paging unchanged. Card kinds map the same `GET /search` response
  (artists/albums/playlists) to `BrowseItem` with ids `tidal:artist:<n>`,
  `tidal:album:<n>`, `tidal:playlist:<uuid>`; no continuation.
- Radio: unchanged (`[.tracks]`).
- Tests: per provider fixtures for each supported kind, ids/kinds/titles/subtitles/
  thumbnails, `searchMore` round-trip for SoundCloud + YouTube cards, unsupported kind
  returns empty, malformed entries skipped; existing tests stay green.

### Equalizer (Core/Audio — new files)

Persistence key `equalizer_json` stores Go-compatible versioned JSON
`{"version":1,"active":{...}}` where `active` is `EqualizerSettings`:
`enabled`, `preamp`, `preset`, `bands:[{type, frequency, gain, q, enabled}]`
(`type` raw values `peak|lowshelf|highshelf|lowpass|highpass|notch|bandpass`).
Any read problem (missing/corrupt/unknown version) → in-memory `.flat`; raw value is
only overwritten on the next user edit.

```swift
enum EQBandType: String, Codable, Sendable { case peak, lowShelf = "lowshelf", highShelf = "highshelf", lowPass = "lowpass", highPass = "highpass", notch, bandPass = "bandpass" }
struct EQBand: Codable, Sendable, Equatable {
    var type: EQBandType; var frequency: Double; var gain: Double; var q: Double; var enabled: Bool
}
struct EqualizerPreset: Sendable, Equatable { let name: String; let preamp: Double; let bands: [EQBand] }
struct EqualizerSettings: Codable, Sendable, Equatable {
    var enabled: Bool; var preamp: Double; var bands: [EQBand]; var preset: String
    static let flat: EqualizerSettings              // disabled, "Flat", 5 bands from Go eq.Default()
    static let builtInPresets: [EqualizerPreset]    // 10 Go presets, exact names/bands/preamps
    func normalized() -> EqualizerSettings          // Go eq.Normalize clamps/fallbacks, max 20 bands
    mutating func apply(_ preset: EqualizerPreset)
    mutating func applyPreset(named: String)
}

@MainActor @Observable final class EqualizerController {
    init(settings: SettingsStore)
    private(set) var settings: EqualizerSettings
    func setEnabled(_ enabled: Bool)
    func applyPreset(_ name: String)        // keep enabled flag; edits clear `preset` to ""
    func setBandGain(at index: Int, to gain: Double)
    func setPreamp(_ preamp: Double)
    func reset()                            // .flat, persisted, live
    /// Attach the processing tap to a progressive/local AVPlayerItem. No-op for
    /// HLS items (asset URL path extension "m3u8"). Safe to call whenever an item
    /// is created/enqueued/rebuilt; live setting changes need no reattach.
    func attach(to item: AVPlayerItem)
}
```
- Port `internal/eq/presets.go` (10 built-ins: Flat, Bass boost, Bass reducer,
  Treble boost, Vocal, Loudness, V-shape, Acoustic, Electronic, Speech), `model.go`
  normalization/clamps (20–20000 Hz, ±12 dB, Q 0.1–18, preamp -24…+12, default
  5 bands LS60/P250/P1000/P4000/HS12000, all `enabled: true`), and `response.go`
  (RBJ biquad magnitude + `curveHeadroom`). Preset preamps must match Go
  (computed by `curveHeadroom`, not rounded constants).
- DSP (`Core/Audio/EqualizerDSP.swift`): RBJ biquad coefficients for all seven
  band types + linear preamp gain; pure/testable `EqualizerDSP` functions
  (magnitude response, coefficients at a sample rate). `MTAudioProcessingTap`
  (`kMTAudioProcessingTapCreationFlag_PostEffects`) built in Swift: prepare reads
  the tap processing format; for Float32 PCM apply preamp × enabled-band biquads
  via Accel `vDSP_biquad` (≤20 sections, per-channel state) or a numerically
  equivalent fallback; unsupported formats pass through untouched. Coefficients
  live in a lock-protected state snapshot updated by `EqualizerController`, so
  toggling/gain edits take effect live. Always attach for eligible items (flat
  coefficients = passthrough when disabled).
- Tests `EqualizerTests.swift`: normalization/clamps/NaN fallbacks, JSON round-trip
  and corrupt/unknown-version read, built-in preset names/bands/preamp values vs Go
  reference, biquad magnitude checks (flat = unity, low shelf boosts lows, peak at
  centre, high shelf boosts highs, preamp scales), settings-store persistence
  (edit writes versioned JSON, preset edit clears name, reset), HLS item stays
  without `audioMix` while a local item gets one (if MTAudioProcessingTap works in
  simulator; otherwise mark device-verify in report).

### Gapless (Core/Playback/PlaybackController.swift)

- Switch the underlying player to `AVQueuePlayer` without changing the public
  `PlaybackController` API or observable properties (`queue`, `currentIndex`,
  `current`, `isPlaying`, `position`, `duration`, `volume`, `repeatMode`,
  `shuffleEnabled`, `stopAfterCurrent`, `lastError`, `onTrackPlayed`).
- Preload/lookahead: after loading the current entry, prepare the next entry
  (`upcomingIndex` semantics, respecting queue order/shuffle and wrapping for
  `repeatMode == .all`; skip when `stopAfterCurrent` or `.one`). Local next item is
  ready immediately; remote next resolves asynchronously and is enqueued when
  resolved. Enqueue as the second item of the queue player so natural item end
  advances without gap. On automatic advance reconcile `currentIndex`, position,
  duration, `playedReported` reset, `onTrackPlayed`, Now Playing info, persistence,
  and re-prime the following entry. If preload could not resolve in time, fall back
  to the existing end-of-item advance path (reload next with normal resolve).
- Invalidate/remove queued lookahead on manual next/prev/jump/seek-completion, queue
  edits (add/remove/move), shuffle/repeat/stop-after changes, failures, `reset()`,
  `restore()`; keep remote retry/skip/unavailable fallbacks and `discardFailedItem`
  semantics working. Media-services reset rebuilds the queue player, current item
  (existing generation/seek/position logic) and reattaches equalizer.
- Equalizer hook: `init(settings:musicRoot:resolver:equalizer: EqualizerController? = nil)`
  (defaulted so existing tests/call sites compile); call `equalizer?.attach(to:)`
  for every AVPlayerItem created (current, preloaded, rebuilt). Equalizer lives in
  Core/Audio; PlaybackController only calls `attach(to:)`.
- Tests (`PlaybackControllerTests.swift` / `PlaybackTests.swift`): keep all
  existing tests green; add coverage for lookahead index decisions (repeat/shuffle/
  stop-after/no next), that `onTrackPlayed` still fires once per entry (e.g.
  threshold tick or short local WAV), and gapless advance using two short local
  WAV files if reliably drivable in the simulator (else mark device-verify).

### Downloads (Core/Downloads — new files; Core/Local/LocalPaths.swift; AppDatabase v3; AppEnvironment)

GRDB migration `"v3"` (additive after `"v2"`, idempotent):
```sql
CREATE TABLE downloads (
    track_id TEXT PRIMARY KEY,
    track_json TEXT NOT NULL,        -- full Track JSON
    file_path TEXT NOT NULL,         -- relative to downloadsRoot
    file_size INTEGER NOT NULL DEFAULT 0,
    codec TEXT,
    created_at INTEGER NOT NULL      -- unix seconds
);
CREATE INDEX downloads_created_at ON downloads(created_at);
```
- `LocalPaths.downloadsRoot = dataRoot.appendingPathComponent("Downloads")`;
  `ensureDirectories()` creates it; exclude from backup.
- ```swift
  struct DownloadedTrack: Identifiable, Equatable, Sendable {
      let track: Track; let filePath: String; let fileSize: Int64; let codec: String?; let createdAt: Date
      var id: String { track.id }
  }
  final class DownloadStore: Sendable {
      init(db: AppDatabase, downloadsRoot: URL = LocalPaths.downloadsRoot)
      func all() -> [DownloadedTrack]                    // created_at DESC
      func record(for trackID: String) -> DownloadedTrack?
      func localFileURL(for track: Track) -> URL?        // LocalPaths.resolve + exists (nil for local/radio not needed)
      func save(track: Track, relativePath: String, fileSize: Int64, codec: String?, createdAt: Date = Date()) throws
      func delete(trackID: String) throws
      func deleteAll() throws
      func totalSize() -> Int64
  }
  enum DownloadState: Equatable, Sendable { case none, queued, downloading(progress: Double), downloaded, failed(String) }
  @MainActor @Observable final class DownloadManager {
      init(store: DownloadStore,
           resolve: @escaping @Sendable (Track) async throws -> StreamInfo,
           session: URLSession = .shared,
           downloadsRoot: URL = LocalPaths.downloadsRoot)
      private(set) var items: [DownloadedTrack]           // downloaded, newest first
      func state(for trackID: String) -> DownloadState
      func enqueue(_ track: Track)
      func cancel(_ trackID: String)
      func remove(_ trackID: String) throws
      func removeAll() throws
      static func isDownloadable(_ track: Track) -> Bool  // !isLocal, source != .radio, not "RYOTUNES_RADIO:"
  }
  ```
- Download: `enqueue` ignores local/radio/duplicates/already downloaded; `resolve`
  yields `StreamInfo`; if `url.pathExtension.lowercased() == "m3u8"` → state
  `.failed("This track streams as HLS and can't be downloaded.")` (SoundCloud/Radio
  fall here); otherwise URLSession download with `stream.headers`, progress →
  `.downloading(progress: 0...1)` (throttle UI updates), staging file under
  `downloadsRoot/.staging/`, move on success to `downloadsRoot/<uuid>.<ext>`
  (`ext` derived from `StreamInfo.codec`: flac/mp3/opus/m4a, URL extension
  fallback, else m4a), record in DB, state `.downloaded`, `items` refreshed;
  failure → `.failed(message)`; `cancel` cancels task + removes staging + `.none`;
  `remove` deletes file + row (`.none`); `removeAll` clears all files/rows.
  In-memory queue only (interrupted jobs are not resumed after relaunch; `.staging`
  cleaned at init). Cap concurrent downloads at 2.
- `AppEnvironment` wiring: add `let equalizer: EqualizerController` and
  `let downloads: DownloadManager`; init signature
  `init(db: AppDatabase, musicRoot: URL = LocalPaths.musicRoot, downloadsRoot: URL = LocalPaths.downloadsRoot)`.
  Create `let downloadStore = DownloadStore(db: db, downloadsRoot: downloadsRoot)`;
  `downloads = DownloadManager(store: downloadStore, resolve: { track in try await registry.resolveStream(for: track) }, downloadsRoot: downloadsRoot)`.
  Resolver closure: local → `localResolver`; else if `downloadStore.localFileURL(for: track)`
  → `StreamInfo(url: localURL)`; else provider resolve. `canPlay`: local as before;
  downloaded → true; else provider registered. Pass `equalizer:` to
  `PlaybackController(settings:musicRoot:resolver:equalizer:)`. Expose both as
  environment properties.
- Tests `DownloadTests.swift` (own URLProtocol stub class): migration v3 fresh and
  v2→v3; DownloadStore save/all/record/localFileURL (path escape rejected)/delete/
  deleteAll/totalSize/track JSON round-trip; manager download success writes file +
  DB + state/downloaded/items + ignores duplicate enqueue; HLS stream → `.failed`;
  resolve failure → `.failed`; cancel removes staging and state `.none`; remove
  deletes file + row; AppEnvironment resolver prefers downloaded file (temp roots)
  and `isDownloadable` matrix.

### UI (ios/Ryotunes/UI/**, Design/**, ios/DESIGN.md)

- **SearchView**: kind chip row under the provider switch showing
  `provider.supportedSearchKinds` in order (Tracks / Albums / Artists / Playlists),
  selected chip in accent; changing kind or provider cancels pending tasks, resets
  paging/results and searches the current query immediately per kind (debounce
  only while typing). Track kind renders existing track rows; card kinds render
  browse cards (`LithicBrowseCard` grid/shelves, `BrowseRoute(item:)` →
  `BrowseDestinationView` in a `NavigationStack` owned by SearchView with the same
  destination pattern as Home/Library). Paging footer works for both kinds; empty
  copy names the kind (e.g. "No albums for “q” on YouTube Music"); errors/retry
  and invitation states keep Lithic style and accessibility.
- **Settings**: Equalizer section (toggle, 10 preset chips, five band sliders
  labelled 60 Hz / 250 Hz / 1 kHz / 4 kHz / 12 kHz range -12…+12 dB, preamp readout,
  Reset; caption that EQ applies to local/progressive streams while HLS streams
  play flat). Library section: downloads count + total size + "Remove all
  downloads" with confirmation. Keep section numbering consistent.
- **LibraryView**: "Downloads" section (hidden when empty or shown with header;
  designed in Lithic style) listing `env.downloads.items` with tap-to-play (queue
  from index), remove context menu; downloaded tracks remain playable offline.
  Track rows context menu "Download" / "Cancel download" / "Remove download" as
  applicable (hide for local/radio/unsupported).
- **NowPlayingView**: download affordance in the action row tied to
  `env.downloads.state(for: track.id)`: none → download; downloading(p) → progress +
  tap cancel; downloaded → downloaded glyph; failed → retry with error placard.
  Works for the current track only; no layout regressions on small screens.
- Update `ios/DESIGN.md` with pass 7 components/copy.

### Pass 7 lanes (disjoint scopes)

- search-core (@fixer): Core/Providers/MusicProvider.swift, Core/Providers/SoundCloud/{SoundCloudProvider,SoundCloudModels,SoundCloudClient}.swift, Core/Providers/YouTube/{YouTubeProvider,YouTubeParser,YouTubeModels}.swift, Core/Providers/Tidal/{TidalProvider,TidalModels,TidalClient}.swift, RyotunesTests/{SoundCloudTests,YouTubeTests,TidalTests}.swift
- eq-audio (@fixer): new Core/Audio/**, RyotunesTests/EqualizerTests.swift
- playback-core (@fixer): Core/Playback/PlaybackController.swift (and new helper under Core/Playback/ if needed), RyotunesTests/{PlaybackTests,PlaybackControllerTests}.swift
- downloads-core (@fixer): new Core/Downloads/**, Core/Local/LocalPaths.swift, Core/Store/AppDatabase.swift (migration v3), App/AppEnvironment.swift, RyotunesTests/DownloadTests.swift
- design (@designer): UI/{SearchView,SettingsView,LibraryView,NowPlayingView}.swift, Design/**, ios/DESIGN.md
- PERSISTENCE.md v3 + settings keys: orchestrator.
