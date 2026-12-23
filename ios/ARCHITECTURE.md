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

## Pass 8 contract — provider actions, queue, home insights, lyrics, equalizer, search

Scope (approved): YouTube account playlist editing (create playlist, add/remove
track), save/remove album, start radio from a track, pasted YouTube/Spotify links
in Search; queue drag reorder, clear queue, save queue as playlist, autoplay
continuation; Home "Jump back in", "Picked for you", "Your listening" weekly
insights + Recap page; YouTube Music lyrics source, romanization (Korean,
Chinese, Cyrillic, Devanagari, Gurmukhi), word-by-word highlight on enhanced
LRC/TTML; equalizer user presets (save/delete), AutoEQ / Equalizer APO profile
paste, parametric band editor up to 20 bands; Search suggestions + recent
queries. Go references: `internal/provider/youtube/{write,browse,parser}.go`,
`internal/client/state/{playlist_link,spotify_link,recommendations,personal}.go`,
`internal/queue/{queue,resolve}.go`, `internal/store/plays.go`,
`internal/client/ui/pages/{home,recap,equalizer}`, `internal/lyrics/**`,
`internal/eq/text.go`, `internal/daemon/methods_equalizer.go`.

### Provider actions (Core/Providers/MusicProvider.swift + YouTube/**)

Capability protocols (same file, Go `provider.go` interfaces; providers opt in by
conformance, UI casts `as? any ...`):

```swift
enum PlaylistEditError: Error, Equatable, Sendable, LocalizedError {
    case duplicate       // "This track is already in the playlist."
    case failed          // "The playlist could not be changed."
}
protocol PlaylistEditor: Sendable {
    func createPlaylist(title: String) async throws -> String
    func addToPlaylist(playlistID: String, trackID: String) async throws
    func removeFromPlaylist(playlistID: String, trackID: String, setVideoID: String) async throws
}
protocol AlbumSaver: Sendable {
    func setAlbumSaved(albumID: String, saved: Bool) async throws
}
protocol RadioStarter: Sendable {
    func startRadio(trackID: String) async throws -> [Track]
}
protocol Lyricist: Sendable {
    func lyrics(for track: Track) async throws -> Lyrics?   // nil = none found
}
protocol Suggesting: Sendable {
    func suggest(_ query: String) async throws -> [String]
}
```

`Track` gains `var setVideoID: String? = nil` (last property, last init parameter,
optional Codable key `setVideoID`, omitted when nil; existing JSON decodes with
nil). `YouTubeParser.parseTrackRow` passes the row's `setVideoID` into the Track;
`YouTubeParser.tracks(from:)` / playlist rows keep it and drop the
`to_be_updated_by_client` sentinel (already dropped for playlist rows; ensure
sentinel never reaches Track.setVideoID).

`YouTubeProvider` conforms to `PlaylistEditor, AlbumSaver, RadioStarter,
Lyricist, Suggesting` (extensions), all writes use
`client.post(..., client: .webRemix, authenticated: true)` (signed-out →
`.signInRequired`):
- `createPlaylist(title:)`: trim title; POST `playlist/create`
  `["title": title, "privacyStatus": "PRIVATE"]`; read `playlistId` via
  `YouTubeParser.findString(root, keys: ["playlistId"])`; missing/empty →
  `.decoding("create_playlist: no playlistId in response")`; return raw id.
- `addToPlaylist(playlistID:trackID:)`: POST `browse/edit_playlist` with
  `["playlistId": trimmed (drop leading "VL"), "actions": [["action":
  "ACTION_ADD_VIDEO", "addedVideoId": trackID]]]`; if response `status` is
  `"STATUS_FAILED"` → `dedupeOption` present/non-empty → throw
  `PlaylistEditError.duplicate`, else `.unavailable`.
- `removeFromPlaylist(playlistID:trackID:setVideoID:)`: same endpoint, action
  `["action": "ACTION_REMOVE_VIDEO", "setVideoId": setVideoID,
  "removedVideoId": trackID]`, same status handling.
- `setAlbumSaved(albumID:saved:)`: drop leading `VL`; when id starts `MPRE`
  browse `WEB_REMIX` album (`browse {browseId: albumID}`) and take the first
  `playlistId` starting `OLAK5uy_` (walk maps); none → `.notFound`. POST
  `saved ? "like/like" : "like/removelike"` body
  `["target": ["playlistId": targetID]]`.
- `startRadio(trackID:)`: POST `next` body `["videoId": videoID,
  "isAudioOnly": true]` (WEB_REMIX, guest ok); parse rows, keep
  `!row.isVideo || row.track.id == videoID`; return tracks (seed excluded when
  it was a video row).
- `lyrics(for:)`: POST `next` `["videoId": videoID, "isAudioOnly": true]`; find
  `lyricsBrowseId` (or first walked `browseId` starting `MPLY`); none → nil.
  Add `YTClientConfig.iosMusic` (`key/name "IOS_MUSIC"`, version `"7.01.05"`,
  id `"26"`, userAgent `"com.google.ios.youtubemusic/7.01.05 (iPhone16,2; U;
  CPU iOS 18_2 like Mac OS X;)"`, osName `"iOS"`, osVersion `"18.2.22C152"`,
  deviceMake `"Apple"`, deviceModel `"iPhone16,2"`, friendlyName `"iOS Music"`,
  loginSupported false, signature false). Browse `browseId` with `.iosMusic` →
  `YouTubeParser.timedLyrics(from:)` (walk maps; map with non-empty first of
  `"text"`/`"lyricLine"` and a `"timeMs"` number or decimal string, 0 allowed →
  `LyricsLine(timeMS:, text:)`); non-empty → `Lyrics(source: "YouTube Music",
  synced: true, lines:)`. Else browse same id with `.webRemix` →
  `YouTubeParser.plainLyrics(from:)` (first map holding
  `musicDescriptionShelfRenderer` → `deepText(description)`, normalize `\r\n`
  → `\n`, split keeping empty parts; empty text → nil) → `Lyrics(source:
  "YouTube Music", synced: false, lines:)`. Network/parse errors return nil or
  throw; `LyricsService` treats any throw as none.
- `suggest(query:)`: trim; empty → `[]`; POST `music/get_search_suggestions`
  `["input": query]` with `authenticated: false` (session still attaches when
  signed in); `YouTubeParser.suggestions(from:)` walks maps collecting non-empty
  `"query"`/`"suggestion"` strings, deduped in order.

Link parsing (`Core/Providers/Links.swift`, new, pure/testable):
```swift
enum YouTubeLink: Equatable, Sendable {
    case playlist(id: String, rawID: String, watch: Bool)  // id == "VL" + rawID
    case track(videoID: String)
    case failure(reason: String, message: String)          // reason "not-link" = plain text
}
enum SpotifyLink: Equatable, Sendable {
    case item(kind: String, id: String)                    // id == "spotify:<kind>:<id>"
    case failure(reason: String, message: String)          // reason "not-link" = plain text
}
enum LinkParser {
    static func parseYouTube(_ input: String) -> YouTubeLink
    static func parseSpotify(_ input: String) -> SpotifyLink
}
```
Port Go `state.ParsePlaylistLink` (hosts youtube.com/www/m.youtube.com/
music.youtube.com/youtu.be; http/https only; ≤4096 chars; no userinfo; `list`
param with distinct-count check → playlist; `/browse/VL…` → playlist; MPRE/UC
failures with Go messages; raw id `^[A-Za-z0-9_-]+$`, ≤256; `watch` true for
`/watch` with `v` or youtu.be path) and extend: when there is no `list` and
path is `/watch` with `v` (or youtu.be path) → `.track(videoID:)` when the id
matches `^[A-Za-z0-9_-]{1,64}$`; otherwise `.failure("bad-id", …)`. Input that
does not look like a URL/known host (plain query text) → `.failure("not-link",
"")`. Port Go `state.ParseSpotifyLink` (`spotify:<kind>:<id>` or
`open.spotify.com/[intl-xx/][embed/]<kind>/<id>`, kinds track/album/playlist/
artist, id `^[A-Za-z0-9]{1,64}$`, Go failure messages; plain text → `"not-link"`).

### Queue (Core/Playback/**)

- `QueueEngine`: add `mutating func appendAutoplay(_ tracks: [Track]) -> Int` —
  appends up to 20 tracks not already present by `track.id`, origin `.autoplay`,
  returns added count; when `shuffleOriginalIDs` is non-nil also appends the new
  entryIDs so shuffle-off keeps them.
- `PlaybackController`:
  - `var autoplayEnabled: Bool { get set }` (settings key `autoplay`, absent =
    true; setter persists `"true"`/`"false"`).
  - `@ObservationIgnored var autoplayNext: (@Sendable (Track, [String]) async ->
    [Track])?` — given seed track and all queue track ids, returns candidate
    tracks (AppEnvironment filters provider results).
  - `@ObservationIgnored var onListenAccrued: ((String, Int) -> Void)?` — while
    playing, accumulate playback wall-time between periodic ticks; every 5 s
    emit the accrued milliseconds for the current track id and reset; reset
    accumulator/baseline on track change, pause, seek, clear/restore.
  - Autoplay extension: when `autoplayEnabled`, `repeatMode == .off`, queue
    non-empty, seed (last entry track) source is not `.local`/`.radio`, and
    `entries.count - (currentIndex ?? 0) <= 2` (or at natural end of the last
    entry), and not already fetching: asynchronously call `autoplayNext(seed,
    allQueueIDs)`; on non-empty result append via `appendAutoplay` under a
    generation guard, persist queue state, keep playback going, schedule
    lookahead. Trigger after `loadCurrentEntry`/`startTrack`, after natural
    advance, and on natural end at the queue tail: at the tail, instead of
    pausing, wait for the extension and start the first new entry playing; if
    the fetch returns nothing, pause as before. Fetch errors are swallowed
    (pause at tail). Never extend during shuffle-off/on transitions, manual
    next/prev, or when autoplay is disabled.
  - `func clearQueue()`: removes every entry, stops playback, clears current
    item/observers/lookahead (bump generation), resets position/duration/
    isPlaying/playedReported/retry state, persists an empty `QueueState`,
    clears Now Playing info. Safe when already empty.
- `Core/Playback/QueuePlaylistSaver.swift` (new):
```swift
enum QueuePlaylistError: Error, LocalizedError, Equatable, Sendable {
    case emptyQueue      // "There is nothing in the queue to save."
}
struct QueuePlaylistSaveResult: Equatable, Sendable {
    let title: String; let playlistID: String; let destination: String; let isDevicePlaylist: Bool
}
enum QueuePlaylistSaver {
    @MainActor
    static func save(tracks: [Track], title: String, provider: (any MusicProvider)?,
                     signedIn: Bool, playlists: PlaylistStore) async throws -> QueuePlaylistSaveResult
}
```
  Empty tracks → `.emptyQueue`. Title: trim; empty → `"Queue"`; truncate to 150
  characters. If `signedIn`, `provider as? any PlaylistEditor` exists, and every
  track has `source == .youtube`: `createPlaylist(title:)` then
  `addToPlaylist` for each (errors propagate); return id `"VL" + raw`,
  destination `"YouTube Music"`, `isDevicePlaylist: false`. Otherwise device
  playlist: `playlists.create(title:)` then `playlists.add(track, to:)` for each
  (`INSERT OR IGNORE` dedupes); return destination `"On this iPhone"`,
  `isDevicePlaylist: true`.

### History, insights, recommendations (Core/Store/HistoryStore.swift + new Core/Models/Insights.swift + Core/Store/HomeRecommendations.swift + Core/Store/SearchRecents.swift)

`AppDatabase` migration `"v4"`: `ALTER TABLE plays ADD COLUMN listened_ms
INTEGER NOT NULL DEFAULT 0` (orchestrator owns AppDatabase).

`Core/Models/Insights.swift` (Go `internal/model/library.go` shapes; Swift
camelCase):
```swift
struct DailyListening: Codable, Equatable, Sendable { let date: String; let plays: Int; let knownDurationSeconds: Int64 }
struct ListeningDays: Codable, Equatable, Sendable { let days: [DailyListening] }
struct ArtistPlayCount: Codable, Equatable, Sendable { let name: String; let plays: Int }
struct TrackPlayCount: Codable, Equatable, Sendable { let title: String; let artists: String; let plays: Int }
struct ListeningStats: Codable, Equatable, Sendable {
    let plays: Int; let knownDurationSeconds: Int64
    let topArtists: [ArtistPlayCount]; let topTracks: [TrackPlayCount]
}
struct RecapTrack: Codable, Equatable, Sendable { let track: Track; let ms: Int64; let plays: Int; let new: Bool }
struct RecapArtist: Codable, Equatable, Sendable { let name: String; let artistID: String?; let ms: Int64; let plays: Int; let songs: Int }
struct WeekRecap: Codable, Equatable, Sendable {
    let have: Bool; let firstDate: String; let lastDate: String
    let totalMs: Int64; let plays: Int; let days: [Int64]; let previousMs: Int64
    let songs: [RecapTrack]; let songCount: Int
    let artists: [RecapArtist]; let artistCount: Int; let newSongs: Int
    let hours: [Int64]; let peakHour: Int; let busiestDay: Int
}
```
`HistoryStore` additions (all non-throwing, local calendar/timezone via
`Calendar.current`; date strings `"yyyy-MM-dd"` with `en_US_POSIX` formatter;
track artists string = `track.artists.joined(separator: ", ")`; known duration
= `Int64(track.duration.rounded())` seconds; listen ms from `listened_ms`,
falling back to `Int64(track.duration * 1000)` when a row's `listened_ms == 0`):
- `func addListenMs(trackID: String, ms: Int)` — ignore `ms <= 0`, empty/radio
  ids; `UPDATE plays SET listened_ms = listened_ms + ? WHERE id = (SELECT id
  FROM plays WHERE track_id = ? ORDER BY played_at DESC, id DESC LIMIT 1)`.
- `func listeningDays(days: Int = 14, now: Date = Date()) -> ListeningDays` —
  clamp days 1...30; series of local calendar days ending today, oldest first,
  zero-filled; plays counted per day, `knownDurationSeconds` summed.
- `func listeningStats(now: Date = Date()) -> ListeningStats` — trailing 7×24 h
  window (`now - 7 days` ... `now`); plays, knownDurationSeconds, topArtists
  grouped by artists string (plays desc, name asc, max 8), topTracks grouped by
  track id (title/artists from latest row, plays desc, title asc, max 8).
- `func weekRecap(now: Date = Date()) -> WeekRecap` — port Go `WeekRecap`: 7
  local calendar days (weekStart = today-6d midnight .. today midnight),
  `previousMs` from prior 7 days (`-1` when no plays before weekStart; 0 when
  there are prior rows but none in the prior week? Go: `-1` until first prior
  play, then sums — implement exactly: previousMs starts -1, any row with
  played_at < weekStart sets it to 0 then adds ms), days[7], hours[24] (set to
  `[]` when totalMs < 20 min; peakHour = -1 unless totalMs >= 20 min, else
  hour with max ms, first on tie), songs (ms > 0 only; `new` true when ledger
  has rows before weekStart and the track's earliest play >= weekStart;
  sort ms desc then plays desc; cap 10; songCount counts all ms > 0 tracks
  before capping), artists grouped by artistID (or artists string), name =
  artists string, sort ms desc then name asc, cap 5, artistCount before cap,
  newSongs count; busiestDay = first max of days; have = totalMs >= 300_000.
- `record(_:)` keeps inserting without listened_ms (default 0).

`Core/Store/HomeRecommendations.swift`:
```swift
enum PickedForYou {
    static let maxItems = 12
    static func rank(items: [BrowseItem], recentTracks: [Track],
                     topArtists: [ArtistPlayCount], now: Date = Date()) -> [BrowseItem]
}
```
Port Go `state.PickedForYou` scoring (weights rank 0.45, artist 0.40, recency
0.20, pick 0.15, fatigue 0.70, missing-art 0.30; rankDecay 0.06; artist
half-life 14 d, fatigue half-life 3 d; pool = unique non-empty-title items of
kind song/album/playlist/artist, ≤300 in input order; artist affinity matches
`topArtists` name case-insensitively against first artist of `item.subtitle`
(split on `,` / `&` / `feat.`); recency decay from topArtists? use latest
`recentTracks` ids for fatigue only; `pick` term 0 (no picks store); MMR
lambda 0.72 with similarity 1 same artist, 0.28 same kind, else 0; output
≤12). Deterministic tie-break by pool index.

`Core/Store/SearchRecents.swift`:
```swift
enum SearchRecents {
    static let key = "search_recents"
    static let maxCount = 8
    static func load(from settings: SettingsStore) -> [String]
    static func record(_ query: String, in settings: SettingsStore) -> [String]
    static func clear(in settings: SettingsStore)
}
```
Whitespace-normalized (`split` on whitespace joined by single space); record
prepends, drops case-insensitive duplicates, caps 8, persists JSON array
string; corrupt JSON reads as `[]`.

### Lyrics (Core/Lyrics/**)

- `LyricsLine` gains `let romanized: String?` (optional, default nil in init;
  Codable key `romanized`; cached rows without it decode as nil).
- `LyricsService` init gains `settings: SettingsStore? = nil` and
  `youtubeLyrics: (@Sendable (Track) async -> Lyrics?)? = nil` (keep existing
  params/defaults so existing tests compile). Add YouTube tier: after tier-1
  (LRCLIB exact + lrc.red) yields no synced/instrumental result and before
  `lrclibSearch`, when `track.source == .youtube` and `youtubeLyrics != nil`,
  call it with a 5 s budget; synced or instrumental result wins immediately
  (cache as definitive); plain result is kept as fallback for after
  `lrclibSearch` (tier-1 plain preferred? Go keeps first plain from tier1;
  use tier1 plain first, then YouTube plain, then lrclibSearch). Cache raw
  lyrics only (never romanized). Apply romanization on output when
  `settings?.bool("lyrics_romanize") == true` using `LyricsRomanizer.apply`.
- `LyricsRomanizer` (new `Core/Lyrics/LyricsRomanizer.swift` + helper files in
  same folder): public
  ```swift
  enum LyricsRomanizer {
      static func needs(_ text: String) -> Bool
      static func romanize(_ text: String) -> String?   // nil when unchanged
      static func apply(to lyrics: Lyrics) -> Lyrics    // per-line romanized
  }
  ```
  Port Go `internal/lyrics/romanize`: script detection ranges and `needs`
  (Han 0x4E00–0x9FFF/0x3400–0x4DBF, kana 0x3040–0x30FF, Hangul syllables
  0xAC00–0xD7A3, Cyrillic 0x0400–0x04FF, Devanagari 0x0900–0x097F, Gurmukhi
  0x0A00–0x0A7F; Han only when `kana == 0 || kana*10 < han+kana`). Apply order
  Korean → Chinese (Han when not Japanese) → Cyrillic (language detection:
  Kyrgyz `ҢңӨөҮү`, Macedonian `ЃѓЅѕЌќЀѐЍѝ`, Serbian `ЂђЋћЈјЉљЊњЏџ`, Belarusian
  `Ўў`, Ukrainian `ҐґЄєІіЇї`, Bulgarian hard sign without Russian markers
  `ЫыЭэЁё`, else Russian) → Indic (Devanagari, Gurmukhi). Port the Go tables and
  algorithms for Korean, Cyrillic and Indic exactly (Korean resyllabification,
  Russian `-ого/-его → vo` with `keepsRussianG`, Ukrainian post-consonant
  `ю/я → iu/ia`, Devanagari schwa deletion, Gurmukhi addak/carriers, virama,
  punctuation spacing). **Chinese deviation**: use Foundation ICU
  transliteration (`text.applyingTransform(.toLatin, reverse: false)` then
  strip combining marks / `.stripDiacritics` via `folding(options:
  .diacriticInsensitive)` or `applyingTransform(.stripDiacritics, reverse:
  false)`); keep non-Han text unchanged; when ICU leaves no space between a
  Han syllable and an adjacent Han syllable, insert one (Go inserts spaces
  between pinyin syllables and around punctuation except opening/closing
  punctuation). Verify against Go test pairs in `RomanizeTests`: 안녕하세요→
  annyeonghaseyo, 국내 신라 좋아→gungnae silla joa, 너를 사랑해 baby→neoreul
  saranghae baby, 我爱你→wo ai ni, 「月亮代表我的心」→「yue liang dai biao wo
  de xin」, 爱你baby→ai ni baby, Я тебя люблю→Ya tebya lyublyu, Его нет, много
  дней→Yevo net, mnogo dney, कमल→kamal, मैं तुमसे प्यार करता हूँ→main tumse
  pyaar kartaa hoon, फ़िल्म→film, ਸਤ ਸ੍ਰੀ ਅਕਾਲ→sat sree akaal, ਪੱਕਾ→pakkaa,
  Japanese 君の名は / ありがとう unchanged (nil). `apply`: join line texts with
  `\n`, romanize once, split by `\n`, same line count required; set
  `romanized` only when trimmed non-empty and different ignoring whitespace/
  case (folded compare).
- `LyricsKaraoke` (new `Core/Lyrics/LyricsKaraoke.swift`): port Go
  `look/karaoke_timing.go` + `KaraokeFillProgress`:
  ```swift
  struct KaraokeWord: Equatable, Sendable { let text: String; let startMS: Int; let endMS: Int; let spaceBefore: Bool }
  struct KaraokeLine: Equatable, Sendable { let lineIndex: Int; let startMS: Int; let endMS: Int; let rtl: Bool; let words: [KaraokeWord] }
  enum LyricsKaraoke {
      static func prepare(lines: [LyricsLine]) -> [KaraokeLine]
      static func progress(word: KaraokeWord, positionMS: Int) -> Double
  }
  ```
  Constants: tail pause 120 ms, min span 500 ms, last-line cap 8000 ms,
  tolerance 50 ms, estimate target ≈ 87.5 ms per weight unit (`(875 *
  totalWeight + 5) / 10`), weight = rune count + 1. Source words validated
  (clamp to line bounds within tolerance, monotonic, non-empty text, derive
  `spaceBefore` from locating trimmed words in `line.Text`), otherwise
  estimate by splitting text (whitespace flushes, combining marks attach,
  closing punctuation attaches, Hangul Jamo grouped, CJK one rune per token
  with spaceBefore false, Thai/Lao/Khmer/Myanmar clusters). `progress`: 0 if
  `positionMS <= startMS` or `endMS <= startMS`; 1 if `positionMS >= endMS`;
  else `Double(positionMS - startMS) / Double(endMS - startMS)`. `rtl` first
  strong letter in Hebrew/Arabic/Syriac/Thaana/Nko/Samaritan/Mandaic/
  Manichaean/Adlam ranges. Tests in new `RyotunesTests/KaraokeTests.swift` /
  `RomanizeTests.swift`.

### Equalizer (Core/Audio/**)

- `EqualizerPreset` gains `let builtin: Bool` (default false in init; Codable
  with keys `name`, `builtin` (encode only when true), `preamp`, `bands`).
  Built-ins constructed with `builtin: true`. Add
  `var isBuiltin: Bool { builtin }`.
- `EqualizerStorage` adds `presetsKey = "equalizer_presets_json"`,
  `decodePresets(_ raw: String?) -> [EqualizerPreset]?`, `encodePresets(_:) ->
  String?` with envelope `{"version":1,"presets":[...]}` (unknown version/
  corrupt → nil). Add `enum EqualizerStorageError: Error, LocalizedError,
  Equatable, Sendable { case presetNameEmpty, builtinPreset, presetNotFound,
  presetsUnsupported, profileInvalid(String) }` with exact Go copy:
  `"Equalizer preset name cannot be empty."`, `"Equalizer preset “<name>” is
  built in and cannot be changed."`, `"Equalizer preset “<name>” was not
  found."`, `"Stored equalizer preset data is unsupported and was left
  untouched."`, profile error messages from parser.
- `EqualizerProfileParser` (new file): port Go `internal/eq/text.go`:
  ```swift
  struct ParsedEqualizerProfile: Equatable, Sendable { let preamp: Double; let bands: [EQBand]; let warnings: [String] }
  enum EqualizerProfileParser {
      static func parse(_ text: String) throws -> ParsedEqualizerProfile
      static func format(preamp: Double, bands: [EQBand]) -> String
  }
  ```
  Limits from `EqualizerSettings`. Strip BOM, per-line `#` comments/blank/`;`;
  preamp regex, filter regex `Filter [n]: ON|OFF <type> Fc <n> Hz [Gain <n> dB]
  [Q <n>]` (also `BW [Oct] <n>` converted to Q via Go `bandwidthQ` with
  `w0 = 2πf/48000`), channel handling (`all` ignored, first other imported,
  later different skipped with warning), type aliases PK/PEAK/PEQ/MODAL→peak,
  LS/LSC→lowshelf, HS/HSC→highshelf, LP/LPQ→lowpass, HP/HPQ→highpass,
  NO/NOTCH→notch, BP→bandpass, default Q 1 peak / 0.707 others, shelf slope
  `6 dB`/`12 dB` consumed with approximation warning, clamps with warnings,
  exact warning strings per Go `text.go`, >20 bands `selectBands` (enabled 2
  pts + no-gain 1 pt, then |gain| desc, keep 20, restore original order,
  warning `"The profile has %d filters; kept the 20 most significant
  filters."`), errors `"No supported Equalizer APO filters were found."` /
  `"The profile contains no filters."`. `format` exactly Go Format
  (`"# Ryotunes Parametric EQ export\n"`, `"Preamp: <n> dB\n"`, `"Filter %d:
  ON|OFF PK|LSC|HSC|LP|HP|NO|BP Fc <n> Hz[ Gain <n> dB] Q <n>\n"`, number
  formatted like `strconv.FormatFloat(v,'f',-1,64)` = shortest decimal
  without trailing zeros; in Swift use a helper trimming trailing zeros and
  dot).
- `EqualizerController` additions (MainActor/@Observable):
  - `private(set) var userPresets: [EqualizerPreset]` loaded from
    `equalizer_presets_json`; `var presets: [EqualizerPreset]` = built-ins +
    userPresets (insertion order). If the stored presets key is non-nil and
    fails to decode, keep empty in memory and set `presetsBlocked = true`;
    save/delete/import throw `presetsUnsupported` and leave the key untouched.
  - `applyPreset(_ name:)` matches built-in or user preset case-insensitively
    (canonical preset name stored in `settings.preset`), keeps `enabled`.
  - `func savePreset(named name: String) throws` — trim; empty →
    `presetNameEmpty`; built-in name (case-insensitive) → `builtinPreset`;
    upsert by case-insensitive name (replace in place, preserve position;
    new appended), `builtin: false`, preamp/bands copied from current
    normalized settings, set `settings.preset = trimmed name`, persist active
    and presets.
  - `func deletePreset(named name: String) throws` — missing →
    `presetNotFound`; remove; if active `settings.preset` matches
    case-insensitively clear it to `""` without touching preamp/bands/enabled;
    persist.
  - `func importProfile(_ text: String, name: String? = nil) throws ->
    ParsedEqualizerProfile` — parse; validate optional trimmed name (if
    non-empty: empty/builtin checks; upsert with parsed preamp/bands and
    `builtin: false`; set active preset = name); set active preamp/bands,
    `enabled = true`, persist; return parsed (warnings included).
  - `func exportProfile() -> String` — `EqualizerProfileParser.format(preamp:
    settings.preamp, bands: settings.bands)`.
  - Band editor: `func addBand()` (no-op at 20; insert `.peak` at geometric
    midpoint of the widest ratio gap among `[20] + band frequencies + [20000]`
    sorted, rounded to integer Hz, gain 0, Q 1, enabled true), `func
    removeBand(at:)`, `func setBandType(at:to:)`, `func setBandFrequency(at:
    to:)`, `func setBandQ(at:to:)`, `func setBandEnabled(at:_:)`; every edit
    clears `preset` to `""` and normalizes/persists. Existing `setBandGain`,
    `setPreamp`, `setEnabled`, `reset` keep clearing `preset` (except
    `setEnabled`/`reset`).
  - `func peakGainDB() -> Double`? UI computes from `EqualizerDSP` response
    curve (existing `EqualizerDSP.magnitude`/`curveHeadroom`); expose
    `func headroomWarning() -> (peak: Double, preamp: Double)?` if needed;
    designer may compute via existing `EqualizerDSP` API.

### UI (ios/Ryotunes/UI/**, Design/**, ios/DESIGN.md) — @designer

- **SearchView**: while query is empty show "Recent searches" (from
  `SearchRecents.load`, up to 8, tap runs search, clear/remove affordance);
  while typing (debounced ~200 ms, YouTube only) show up to 6 suggestion rows
  from `(provider as? any Suggesting)?.suggest(query)`; tapping searches.
  Submitting a link: `LinkParser.parseYouTube` success → `.playlist` pushes
  `BrowseRoute.playlist(provider: .youtube, id: link.id, title: "Playlist",
  thumbnailURL: nil, isAlbum: false)` (when `watch && rawID.hasPrefix("RD") &&
  !rawID.hasPrefix("RDCLAK")` search normally instead); `.track` resolves
  `provider.track(id:)` and plays it (or shows error); `LinkParser.parseSpotify`
  `.item` → inline message "Spotify isn't available on this iPhone."; normal
  queries recorded via `SearchRecents.record`. Keep existing results/paging.
- **NowPlayingView**: queue section gets drag reorder (`moveInQueue`), header
  "Clear queue" (confirm or immediate with toast; calls `clearQueue()`), and
  "Save queue as playlist" (prompt for title, default "Queue", calls
  `QueuePlaylistSaver.save(...)` with YouTube provider + `env.youtubeAuth.
  isSignedIn`, shows result/toast). Lyrics view: word-by-word highlight from
  `LyricsKaraoke.prepare`/`progress` when `settings bool "lyrics_word_by_word"`
  (default true) and line has words or is timed; romanized line shown under
  the main line as a caption when `line.romanized` non-nil; reduced motion
  shows active-word full highlight (no partial wipe). Add "Start radio" action
  for YouTube tracks (calls `(provider as? any RadioStarter)?.startRadio` and
  plays result as a new context queue).
- **HomeView**: add "Jump back in" shelf (from `env.history.recentUnique(since:
  now-14d, limit: 12)` as `.song` browse items; hide when empty), "Picked for
  you" shelf (`PickedForYou.rank` over loaded shelves' items + recent +
  `env.history.listeningStats().topArtists`; hide when empty), and "Your
  listening" section (datasheet facts Plays this week / Time listening / Top
  artist / Top song; 14-day plays + listening-time chart from
  `listeningDays`; quiet copy "Play something and your days draw here.";
  "Whole week" plaque pushes `.recap`). New `UI/RecapView.swift` +
  `BrowseRoute.recap` case: header "Recap" / "Your week in music, counted on
  this machine.", facts strip Minutes/Plays/Songs/Artists, "The week's shape"
  7-day bars + delta vs last week, "Play my week", "Songs that stayed" (top
  songs with duration/plays, new badge), "Your hands were on" (artists),
  "First heard this week", "When you listened" (24 h bars, "mostly HH:00"
  when peakHour >= 0), footnote "Everything here was counted on this machine,
  from what the player actually heard. Nothing was uploaded.", empty state
  "Not enough of a week yet" + "Five minutes of listening makes a story. The
  ledger counts what you actually heard, here on this machine; nothing is
  uploaded.".
- **Playlist/album/artist actions**: PlaylistDetailView: for YouTube playlists
  when signed in, track context menu "Remove from playlist" (requires
  `track.setVideoID`; calls `PlaylistEditor.removeFromPlaylist`; reload page
  on success, show error message on failure). Album page (`isAlbum` + YouTube
  + signed in): "Save album" / "Saved" plaque toggling `AlbumSaver.
  setAlbumSaved(albumID: playlistID, saved:)` (initial saved state from
  `provider.library()` albums best-effort). Track context menus/now playing:
  "Start radio" (YouTube), "Add to playlist" picker extended:
  `LithicAddToPlaylistPicker` lists device playlists and, when YouTube signed
  in, YouTube account playlists (from `provider.library()`; add via
  `PlaylistEditor.addToPlaylist`); "New playlist…" prompt creates via YouTube
  `createPlaylist` when signed in and track is YouTube (then adds track),
  otherwise creates device playlist (`PlaylistStore.create` + `add`); errors
  surfaced (including duplicate message).
- **Settings**: Playback section gains "Autoplay" toggle bound to
  `env.playback.autoplayEnabled` with detail "Keep playing similar songs when
  the queue ends". Lyrics section (new or under Playback): "Romanized lyrics"
  toggle (`lyrics_romanize`, default off) and "Word by word" toggle
  (`lyrics_word_by_word`, default on) with Go copy. Equalizer section
  expanded: preset chips include user presets; "Save as preset" prompt (label
  "Preset name", placeholder "My headphones", error "Name the preset first.",
  toast "Preset saved"); delete user preset confirm ("Remove saved preset?" /
  "“%s” leaves the preset list. The curve you hear now stays as it is." /
  "Remove"); "Import profile" sheet (multiline paste field placeholder "Paste
  an AutoEQ or Equalizer APO parametric profile", optional name "Save as
  (optional)" / "Imported profile", error "Paste a profile first.", result
  toast "Imported N band(s)." + " Skipped N line(s)." when warnings, warnings
  list); "Export profile" copies `exportProfile()` to pasteboard with toast
  "Copied the profile"; band editor: list of up to 20 bands with shape picker
  (Bell, Low shelf, High shelf, Low pass, High pass, Notch, Band pass),
  frequency, Q, gain slider (disabled when `!band.hasGain`), enable toggle,
  remove; "Add band" plaque disabled at 20 with tip "Twenty bands is the
  most"; preamp slider; headroom warning "May clip" / "Peaks reach %s dB, so
  loud passages may clip." / "Lower preamp" action. Keep section numbering
  consistent.
- Update `ios/DESIGN.md` with pass 8 components/copy.

### Pass 8 lanes (disjoint scopes)

- providers (@fixer): Core/Providers/MusicProvider.swift, Core/Providers/YouTube/{YouTubeProvider,YouTubeParser,YouTubeModels,YouTubeClient}.swift, Core/Models/Track.swift (setVideoID only), new Core/Providers/Links.swift, RyotunesTests/{YouTubeTests.swift,LinkParserTests.swift}
- lyrics (@fixer): Core/Lyrics/**, RyotunesTests/{LyricsTests.swift,RomanizeTests.swift,KaraokeTests.swift}
- equalizer (@fixer): Core/Audio/{EqualizerModels,EqualizerController,EqualizerProfileParser}.swift, RyotunesTests/EqualizerTests.swift
- playback (@fixer): Core/Playback/{PlaybackController,QueueEngine,QueueState}.swift, new Core/Playback/QueuePlaylistSaver.swift, RyotunesTests/PlaybackTests.swift
- history (@fixer): Core/Store/HistoryStore.swift, new Core/Models/Insights.swift, new Core/Store/HomeRecommendations.swift, new Core/Store/SearchRecents.swift, RyotunesTests/{HistoryTests.swift,InsightsTests.swift,HomeRecommendationsTests.swift,SearchRecentsTests.swift}
- design-home (@designer): UI/{HomeView,SearchView,NowPlayingView,PlaylistDetailView,ArtistDetailView,BrowseRoute,new RecapView}.swift, Design/**, ios/DESIGN.md
- design-settings (@designer): UI/SettingsView.swift (+ new UI files under UI/ for the equalizer editor if needed), no Design/** edits (report needed Design changes to orchestrator)
- orchestrator: Core/Store/AppDatabase.swift (migration v4), App/AppEnvironment.swift, ios/PERSISTENCE.md, ios/ARCHITECTURE.md, final validation.

## Pass 9 contract — phone remote (LAN control)

User decisions: control only (audio plays on the computer; the phone sends
commands and mirrors the computer's state) and discovery by Bonjour/mDNS with a
manual `host:port` + pairing-code fallback. The desktop is the Go app in this
repo (`ryotunesd`); the phone is the iOS app. Pass 8 must be green before this
pass starts.

### Desktop (Go)

**Settings keys** (`internal/model/settings.go`, `internal/store/settings.go`
renderer whitelist, `internal/client/ui/pages/settings/defaults.go`; document in
`docs/PERSISTENCE.md`):
- `remote_control` bool, default `"false"` — renderer-visible; enables the LAN
  listener when `"true"`.
- `remote_port` int string, default `"8765"`, valid 1024–65535 — renderer-visible.
- `remote_code` 8 characters from an unambiguous uppercase alphabet
  (`ABCDEFGHJKLMNPQRSTUVWXYZ23456789`), displayed grouped `XXXX-XXXX` — daemon-only
  (not in `rendererSettingKeys` / `SettingsSnapshot`); generated when remote is
  first enabled or reset.
- `remote_token` 64 lowercase hex characters — daemon-only; generated with the
  code, persists across restarts, rotated only by reset.
- Validation: `remote_control` true/false; `remote_port` 1024–65535 error
  `"Remote port must be between 1024 and 65535."`.

**Protocol** (`internal/protocol/{methods,types}.go`):
- Add `ErrorUnauthorized ErrorCode = "unauthorized"`.
- `remote_status` (`Null`) → `RemoteStatus{enabled bool, port int, code string,
  name string, addresses []string, clients int, protocol int}`. `name` =
  hostname; `addresses` = non-loopback IPv4 `ip:port` strings; `code` is empty
  when disabled and always empty when the request came over a remote connection
  (never leak code/token to the phone); `protocol` = 1.
- `remote_set_enabled` (`{enabled bool}`) → `RemoteStatus`; starts/stops the
  listener immediately; enabling without a code/token generates them.
- `remote_reset_pairing` (`Null`) → `RemoteStatus`; rotates code and token and
  disconnects every remote connection.
- `remote_pair` (`{code string, deviceName string}`) → `RemotePairResult{token
  string, protocol int, name string}`; unauthenticated on a remote connection;
  normalize the code (strip spaces/dashes, uppercase) and compare in constant
  time; mismatch → `ErrorUnauthorized` "That pairing code isn't right."; after
  5 failed attempts per connection (or 5/min per IP) close the connection.
- `remote_auth` (`{token string}`) → `RemoteHello{ok bool, protocol int, name
  string}`; unauthenticated on a remote connection; constant-time token compare;
  mismatch → `ErrorUnauthorized` "This phone isn't paired with this computer.".
- All existing methods stay unchanged.

**Remote server** (`internal/daemon/remote.go`, new; `App.Remote`; lifecycle in
`lifecycle.go`, `dispatch.go`, `snapshot.go`):
- `RemoteServer` owns a TCP listener on `0.0.0.0:<remote_port>` while
  `remote_control == "true"`; `Start`/`Stop` idempotent, called at daemon start
  and on `remote_set_enabled`; closed on daemon shutdown. Listener failure is
  logged and does not crash the daemon.
- Per connection: NDJSON with the existing `protocol.ReadLine`/`Encoder` framing
  (max 8 MB). Before authentication only `remote_pair`, `remote_auth` and
  `hello` are allowed; any other method → `unauthorized` and close. After
  authentication dispatch through `App.Dispatch` with an explicit allowlist:
  `subscribe`, `hello`, `get_playback`, `get_queue`, `get_provider`,
  `get_home`, `get_home_more`, `get_library`, `get_playlist`,
  `get_playlist_more`, `get_album`, `get_artist`, `get_lyrics`,
  `get_equalizer`, `list_equalizer_presets`, `listening_stats`,
  `listening_days`, `week_recap`, `search`, `search_page`, `search_page_more`,
  `search_all`, `search_all_more`, `search_cards`, `search_cards_page`,
  `search_cards_more`, `play`, `play_at`, `play_playlist`, `play_index`,
  `playlist_index`, `next_track`, `prev_track`, `toggle_pause`, `seek`,
  `set_volume`, `toggle_shuffle`, `set_repeat`, `set_stop_after_current`,
  `add_to_queue`, `play_next`, `move_in_queue`, `remove_from_queue`,
  `clear_queued`, `start_radio`, `play_radio_station`, `radio_stations`,
  `rate`, `create_playlist`, `add_to_playlist`, `remove_from_playlist`,
  `delete_playlist`, `edit_playlist_details`, `set_album_saved`,
  `set_artist_subscribed`, `set_provider`, `get_account`,
  `get_account_identities`, `remote_status` (code redacted). Anything else →
  `failed` "That action isn't available from the phone.".
- `subscribe` on a remote connection attaches to the same bus as a local
  connection, returns `App.Snapshot()` (renderer settings only; no code/token)
  and emits all events; remote subscribers count toward `Server.Clients()` and
  the 250 ms position cadence, and detach on close.
- Tests `internal/daemon/remote_test.go`: code/token generation and validation,
  pair/auth success and failures (constant-time path, attempt lockout), method
  allowlist and pre-auth rejection, NDJSON framing, subscribe snapshot + event
  emission, enable/disable start/stop, reset disconnects clients.

**Bonjour** (`internal/daemon/mdns.go`, new, stdlib only — no new go.mod
dependencies): minimal mDNS responder while remote is enabled: joins
`224.0.0.251:5353` on IPv4 interfaces, advertises service instance
`Ryotunes on <hostname>._ryotunes._tcp.local.` with SRV port, TXT
`proto=1`, `name=<hostname>`, `v=1`, and A records for the host's non-loopback
IPv4 addresses; answers PTR/SRV/TXT/A/ANY queries (unicast or multicast per QU
bit), announces on start and sends goodbye (TTL 0) on stop. Bind failure is
logged, not fatal (manual entry still works). Pure packet encode/decode and
query handling unit-tested (`internal/daemon/mdns_test.go`).

**Desktop UI** (`internal/client/ui/pages/settings/remote.go`, `page.go`,
`defaults.go`; `internal/client/state` if snapshot fields are added): a "Phone
remote" section with toggle "Phone remote" (`remote_control`), pairing code
shown grouped mono `XXXX-XXXX`, addresses `ip:port`, connected phones count,
"New code" button with confirmation calling `remote_reset_pairing`, caption
"Control playback on this computer from Ryotunes on your iPhone. Only devices
on your local network can connect." Section numbering updated; Go tests.

### iPhone (iOS)

**Info.plist**: add `NSLocalNetworkUsageDescription` ("Ryotunes uses your local
network to find and control Ryotunes running on your computer.") and
`NSBonjourServices` = `["_ryotunes._tcp"]`.

**Core/Remote/** (new):
- `RemoteWire.swift`: `JSONValue` (Codable null/bool/number/string/array/object
  with typed accessors), NDJSON request/response/event codecs matching
  `protocol.Request/Response/Event`, line framing (bounded 8 MB), error mapping
  (`unauthorized` → `.unauthorized`, others carry code/message).
- `RemoteModels.swift`: Go wire decoders kept faithful to Go JSON tags (read
  `internal/model/{catalog,playback,library}.go`, `internal/protocol/types.go`):
  `RemoteTrack` (snake_case `video_id`, `title`, `artists` string, `artist_id`,
  `album`, `album_id`, `duration` "m:ss", `thumbnail`, `set_video_id`, `rating`;
  keep original JSON for sending back in RPC params), `RemotePlaybackSnapshot`,
  `RemotePlaybackTrack`, `RemoteQueueSnapshot`, `RemoteBrowseItem`, `RemoteShelf`,
  `RemoteFeed`, `RemotePlaylistPage`, `RemoteArtistPage`, `RemoteSearchResult`
  shapes as needed, and display mappers (`displayTitle`, `displayArtists`,
  `artworkURL`, duration seconds; source inferred from id prefix: `sc:` →
  soundcloud, `tidal:` → tidal, `spotify:` → spotify, `LOCAL` → local,
  `RYOTUNES_RADIO:` → radio, else youtube). Remote RPCs send Go wire tracks
  unchanged (`play {item}`, `add_to_queue {items}`, `play_next {items}`,
  `play_playlist {items, start?, sourceId?, sourceName?, shuffle?}`).
- `RemoteDiscovery.swift`: `NWBrowser` for `_ryotunes._tcp` (`NWBrowser.Descriptor
  .bonjour(type: "_ryotunes._tcp", domain: nil)`), `@MainActor @Observable`
  exposing discovered `[RemoteComputer]` (id, name, endpoint), `state`
  (searching/ready/failed/denied) and start/stop.
- `RemoteConnection.swift`: `NWConnection` TCP (Bonjour endpoint or
  `.hostPort(host, port)`), NDJSON framing, request/response correlation by
  incrementing id with timeouts, events `AsyncStream<RemoteEvent>`, handshake
  (`remote_pair` or `remote_auth`), close/reconnect with backoff, maps
  `unauthorized` distinctly. Injectable transport protocol for tests.
- `RemoteController.swift` (`@MainActor @Observable`, owned by
  `AppEnvironment` as `let remote: RemoteController`): wraps discovery +
  connection + pairing persistence. State: `connectionState` (idle, discovering,
  connecting, connected, unauthorized(String), failed(String)), `computers`,
  `computerName`, `isConnected`, `nowPlaying` (title/artist/album/artwork/
  duration), `isPlaying`, `position`, `duration`, `volume`, `shuffle`,
  `repeatMode` (off/all/one), `stopAfterCurrent`, `provider`, `queue` (items +
  currentIndex + sourceName), `searchResults`/`homeFeed`/pages fetched on demand.
  Settings key `remote_pairing` (JSON `{name, host, port, token}`; documented in
  PERSISTENCE) persists the paired computer and token; `connectSaved()`
  reconnects on launch/Remote place appear; `unauthorized` clears the saved
  token and returns to pairing. On successful connect, pause local playback
  (`env.playback` pause) so audio doesn't play twice; local tabs stay local.
  Actions (typed RPC wrappers): `pair(code:computer:)`,
  `connectManual(host:port:code:)`, `connectSaved()`, `disconnect()`,
  `forget()`, `refreshSnapshot()`, `play(track:)`,
  `playQueue(tracks:startIndex:sourceName:)`, `togglePause()`, `next()`,
  `previous()`, `seek(to:)`, `setVolume(_:)`, `toggleShuffle()`,
  `setRepeat(_:)`, `toggleStopAfterCurrent()`, `playQueueEntry(at:)`,
  `removeFromQueue(at:)`, `moveInQueue(from:to:)`, `clearUpcoming()`,
  `addToQueue(_:)`, `playNext(_:)`, `search(_:kind:)`, `home()`,
  `playlist(id:)`, `album(id:)`, `artist(id:)`, `lyrics(for:)`,
  `startRadio(track:)`, `rate(track:rating:)`, `createPlaylist(title:)`,
  `addToPlaylist(playlistID:track:)`,
  `removeFromPlaylist(playlistID:track:setVideoID:)`,
  `setAlbumSaved(albumID:saved:)`, `setProvider(_:)`. Apply snapshot and events
  (`position`, `duration`, `playback-state`, `now-playing`, `queue-changed`,
  `queue-index`, `volume`, `stop-after-current`, `provider-changed`,
  `library-changed`) to the observable state.
- Tests: wire codec (fragmented lines, large line limit, malformed), Go-shaped
  fixture decoding for snapshot/track/queue/event, pairing persistence and
  unauthorized clear, controller actions against a stub transport, discovery
  state mapping (pure), allowlist/error mapping.

**UI** (ios/Ryotunes/UI/**, Design/**, ios/DESIGN.md — @designer):
- Add a sixth place `LithicPlace.remote` (title "Computer", ordinal "03", gloss
  接続, symbols `desktopcomputer` / `desktopcomputer`; bottom bar fits six tiles
  with minimum scale) and `RootView` content `.remote: RemoteView()`.
- New `UI/RemoteView.swift` (+ new remote detail/search views as needed):
  - Unpaired: discovered computers list (Bonjour, tap to pair), manual form
    (host, port default 8765, pairing code), copy "Open Ryotunes on your
    computer, turn on Phone remote in Settings, then enter the code shown
    there.", searching/empty/permission-denied states, error slabs.
  - Connecting / unauthorized / failed states with retry; Disconnect and
    Forget actions.
  - Connected: head "Computer" with computer name and "Playing on <name>";
    Now Playing slab (artwork, title, artist, album, seek slider, transport
    prev/play-pause/next, shuffle, repeat cycle, stop-after toggle, volume
    slider); "Up next" queue (current highlight, tap to play entry, remove,
    drag reorder → `moveInQueue`, "Clear" upcoming); remote Browse section with
    desktop Home shelves and a Search field + kind chips (tracks/albums/
    artists/playlists) showing results that play on the computer (`play` /
    `playQueue`) or push remote playlist/album/artist detail pages (Play all +
    tracks that play on the computer). Reuse Lithic components/copy/accessibility
    and reduce-motion rules; English copy.

### Pass 9 lanes (disjoint scopes)

- go-remote (@fixer): internal/protocol/**, internal/daemon/{remote,mdns,dispatch,lifecycle,snapshot,methods_*}.go, internal/model/settings.go, internal/store/settings.go, internal/daemon/remote_test.go, internal/daemon/mdns_test.go, internal/protocol tests
- go-ui (@fixer): internal/client/ui/pages/settings/** (new remote.go + page wiring/defaults), internal/client/state/** if needed, Go tests
- ios-remote-core (@fixer): new ios/Ryotunes/Core/Remote/**, ios/Ryotunes/Info.plist, ios/RyotunesTests/Remote*Tests.swift
- ios-remote-ui (@designer): ios/Ryotunes/UI/{RootView,RemoteView,new remote views}.swift, ios/Ryotunes/Design/**, ios/DESIGN.md
- orchestrator: contracts, docs/PERSISTENCE.md + docs/ARCHITECTURE.md, ios/PERSISTENCE.md, AppEnvironment wiring, Go tests, Codemagic, IPA archive `ipas/pass9/`.

## Pass 10 contract — share cards, diagnostics & storage, loudness normalization

Scope (approved by user: "бери след пасс"): picture share cards (PNG) from the
playing song or any track menu; in-app diagnostics log with a Diagnostics page
and Data & diagnostics settings (storage usage, clear actions); YouTube Music
loudness normalization. Deferred to a later pass: Last.fm (the desktop client
takes API credentials via build-time `-ldflags` and this repo/build does not
configure them), Listen Together, downloads history/settings and HLS downloads.
Go references: `internal/client/ui/{share/render.go,look/card.go,widgets/share.go}`,
`internal/diag/diag.go`, `internal/daemon/methods_misc.go`,
`internal/client/ui/pages/diagnostics/*`, `internal/client/ui/pages/settings/{data.go,integrations.go}`,
`internal/provider/youtube/stream.go` (loudness), `internal/player/audio.go` (`loudnessGain`).

### Share cards (Core/Share/** + UI)

```swift
enum ShareCardStyle: String, CaseIterable, Identifiable, Sendable {
    case holo, lyrics
    var title: String   // "Holo card", "Lyrics"
}
enum ShareCardFormat: String, CaseIterable, Identifiable, Sendable {
    case story, post, square, wide
    var title: String      // "Story", "Post", "Square", "Wide"
    var hint: String       // "Reels, TikTok, Shorts, Stories" / "X, Instagram, Threads, Bluesky" / "Discord, Telegram, WhatsApp" / "X, Mastodon, YouTube posts"
    var pixelSize: CGSize  // 1080x1920, 1080x1350, 1080x1080, 1600x900
    var safeInsets: (left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat)
    // story 120/160/120/200, post 100/84/100/84, square 96/80/96/80, wide 110/96/110/96
}
enum ShareCardRarity: String, CaseIterable, Sendable {
    case common, rare, epic, legendary, mythic
    var title: String      // "Common", "Rare", "Epic", "Legendary", "Mythic"
    static func forPlays(_ plays: Int) -> ShareCardRarity   // 0,3,6,12,25 plays in 30 days
}
struct ShareCardModel: Equatable, Sendable {
    let title: String; let artists: String; let album: String?
    let duration: Double; let position: Double
    let style: ShareCardStyle; let format: ShareCardFormat
    let serial: Int; let rarity: ShareCardRarity
    let lyricLine: String?; let lyricNextLine: String?
    let artworkURL: URL?
    let brandName: String   // "Ryotunes"
    let site: String        // "ryoku.dev"
}
enum ShareCardBuilder {
    static func build(track: Track, position: Double, style: ShareCardStyle,
                      format: ShareCardFormat, lyrics: Lyrics?, plays30d: Int,
                      serial: Int? = nil) -> ShareCardModel
}
```
Builder rules: split featured credit out of the title (`(feat. X)`, `(ft. X)`,
`feat. X`, `ft. X`, case-insensitive) and append to artists; title fallback
"Unknown title", artists fallback "Unknown artist"; album trimmed or nil;
duration = `track.duration`; position clamped 0...duration; serial random
1...9999 when nil; rarity from `plays30d` (history top plays last 30 days for
this track id); for synced `lyrics`, `lyricLine` = last timed line whose
`timeMS <= position*1000` (or first line), `lyricNextLine` = next non-empty
line; plain/absent lyrics → both nil (Lyrics style falls back to the title).
No `Codable` requirement beyond what tests use.

```swift
struct ShareCardRequest: Identifiable, Equatable, Sendable { let id: UUID; let track: Track }
@MainActor @Observable final class ShareCardPresenter {
    var request: ShareCardRequest?
    func present(_ track: Track)
    func dismiss()
}
```
`AppEnvironment` exposes `let shareCards: ShareCardPresenter`.

UI (designer): `UI/ShareCardCanvas.swift` draws the poster with fixed
`format.pixelSize` in SwiftUI (rendered through `ImageRenderer`, scale 1):
- Ground: cover artwork loaded to `UIImage` (fallback to a gradient from the
  Lithic palette) blurred/filled + dark vignette; grain optional.
- Holo card: artwork panel, title (hero), artists, clocks (position / duration,
  `TimeFormat.clock`), deterministic spectrum/signature bars seeded from the
  title and lit up to `position/duration`, rarity/serial line
  (`"No. 0042 · Common"`), brand row `"Ryotunes"` + `"ryoku.dev"`.
- Lyrics: large current lyric line (`lyricLine` or title) with the next line
  smaller, over the cover-colour ground, plus title/artists, clocks and brand.
- `UI/ShareCardSheet.swift` presented from `RootView` as
  `.fullScreenCover(item: $env.shareCards.request)` (or sheet) with Lithic top
  bar "Share card" + close, scaled preview, style chips (Holo card / Lyrics),
  format chips (Story / Post / Square / Wide) with the format hint caption,
  "Share" gold plaque → render PNG at exact pixel size → write to a temp file →
  `UIActivityViewController` (share sheet covers Save Image / Copy / send),
  "Copy image" quiet plaque → `UIPasteboard.general.image`, busy seal while
  rendering, honest error placard/dialog. Load artwork data before rendering
  (`URLSession`/`UIImage(data:)`) so `ImageRenderer` captures it.
- Entry points: Now Playing action row adds a "Share card" plaque
  (`square.and.arrow.up`) for the current track; `LithicTrackRow` context menu
  adds "Share card" calling `env.shareCards.present(track)`; RootView hosts the
  cover above all places. Update `ios/DESIGN.md` with the canvas/sheet/copy.
- Tests `ShareCardTests.swift`: format sizes/hints/insets, rarity thresholds,
  builder feature split, title/artist/album fallbacks, position clamp, serial
  range, lyric line/next selection, plain lyrics nil.

### Diagnostics & storage (Core/Diagnostics/** + UI)

`Core/Diagnostics/DiagLog.swift`:
```swift
enum DiagLevel: String, Codable, Sendable { case debug, info, warn, error }
struct DiagEntry: Codable, Equatable, Sendable {
    let timestamp: String   // UTC "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
    let level: String       // "debug" | "info" | "warn" | "error"
    let source: String      // app, playback, downloads, remote, auth, lyrics, providers, settings, share
    let target: String
    let message: String
}
struct LogsResult: Equatable, Sendable {
    let entries: [DiagEntry]; let total: Int; let errors: Int; let warnings: Int
    let path: String; let fileBytes: Int64
}
final class DiagLog: @unchecked Sendable {
    static let shared: DiagLog
    static let ringCapacity = 2000
    static let fileLimit = 2 << 20          // rotate to ryotunes.log.1
    static let fileName = "ryotunes.log"
    func configure(logsRoot: URL)            // creates dir, loads existing tail into ring
    func log(level: DiagLevel, source: String, target: String = "", message: String)
    func debug/info/warn/error(source: String, target: String = "", _ message: String)
    func query(level: String = "all", source: String = "all", query: String = "",
               limit: Int = 500) -> LogsResult
    func clear()                             // empties ring + truncates/removes log files
    func exportText() -> String              // query(level:"all", limit: ringCapacity) lines
}
```
Behaviour mirrors Go `internal/diag/diag.go`: single-line messages (newlines
replaced by spaces), message cap 2000 chars, target cap 120; line format
`TS [LEVEL] source target: message`; append to `logsRoot/ryotunes.log`
(rotate at 2 MiB to `ryotunes.log.1`); ring holds last 2000; `query` newest
first, level `"all"` / `"warn"` (exclude info/debug) / `"error"`, source
`"all"` or exact match, query case-insensitive substring in message or target,
limit clamped 1...2000; counts total/errors/warnings across the ring; missing
file/dir tolerated; safe from any thread (lock + serial file writes).
`exportText()` lines joined by `\n` in newest-first order.

`Core/Diagnostics/StorageReport.swift`:
```swift
struct StorageUsage: Equatable, Sendable {
    let musicBytes: Int64; let downloadsBytes: Int64; let coversBytes: Int64
    let logsBytes: Int64; let databaseBytes: Int64
    var totalBytes: Int64 { ... }
}
struct StorageCounts: Equatable, Sendable {
    let songs: Int; let downloads: Int; let plays: Int; let playlists: Int
}
enum StorageReport {
    static func usage(db: AppDatabase, musicRoot: URL, downloadsRoot: URL,
                      coversRoot: URL, logsRoot: URL) -> StorageUsage
    static func counts(db: AppDatabase) -> StorageCounts   // COUNT rows in local_tracks, downloads, plays, local_playlists
}
```
Byte walks skip missing paths, sum regular file sizes recursively (database
includes `-wal`/`-shm` siblings).

`LocalPaths`: add `logsRoot = dataRoot/logs`; `ensureDirectories()` creates it
and excludes it from backup (like the other rebuildable roots).

`LyricsService`: add `func clearCache()` (`DELETE FROM lyrics_cache`).

`AppEnvironment` additions (orchestrator): `let diag: DiagLog` (configured with
`LocalPaths.logsRoot`, `DiagLog.shared` configured too), `let shareCards:
ShareCardPresenter`; methods `func storageUsage() -> StorageUsage`, `func
storageCounts() -> StorageCounts`, `func clearLyricsCache()`, `func
clearPlayHistory()`, `func clearSearchRecents()`, `func clearLogs()`; log app
launch info. Integrations (owner files): PlaybackController logs load failures
(`error`/`warn`, source `playback`), DownloadManager logs failures/cancel? (source
`downloads`), RemoteController logs connect/action failures (source `remote`),
auth controllers log `handleRejected` (source `auth`), clear actions log info
(source `settings`), share card errors (source `share`).

UI (designer): Settings adds a "Data & diagnostics" section (after Library,
before About; renumber marks consistently): facts Storage used / Songs /
Downloads / Plays; plaques "Diagnostics" (opens `DiagnosticsView` cover),
"Clear lyrics cache", "Clear play history", "Clear search recents", "Remove
all downloads" (confirm dialogs + toasts, refresh storage afterwards). New
`UI/DiagnosticsView.swift` (full-screen Lithic cover with top bar
"Diagnostics" + close): header "Diagnostics" / "Recent evidence from this
iPhone."; runtime facts (App, iOS, Device, Database, Logs, Storage used,
Songs, Downloads, Plays, Playlists); storage breakdown (Music, Downloads,
Covers, Logs, Database); level chips All / Warnings / Errors; source chips
All / Playback / Downloads / Remote / Auth / App / Settings / Share / Providers;
search field "Search messages or targets"; log rows with timestamp, level
badge (Info / Warning / Error), source/target and message; footer "Showing N of
M · log X KB"; plaques "Copy all" (pasteboard + placard "Logs copied") and
"Clear logs" (confirm); empty state "No log entries" / "Try a broader level,
source, or search filter."; honest loading/refresh. Tests:
`RyotunesTests/DiagLogTests.swift` (ring cap, filters, search, counts, file
write/rotation/load tail, clear, export), `StorageReportTests.swift` (usage
sums, missing dirs, db siblings, counts).

### YouTube loudness normalization (Core/Playback + YouTube)

- `StreamInfo` gains `loudnessDB: Double? = nil` (last init parameter with
  default; existing call sites compile).
- `YouTubeProvider.resolveStream` reads `playerConfig.audioConfig.loudnessDb`
  (number; absent/0/non-finite → nil) and sets it on every returned `StreamInfo`
  (progressive and HLS fallback). Tests in YouTubeTests.
- `Core/Playback/LoudnessNormalization.swift`:
```swift
enum LoudnessNormalization {
    static func gainDB(for loudnessDB: Double?) -> Double?
    static func effectiveVolume(base: Double, gainDB: Double?) -> Double
}
```
Go `loudnessGain`: nil when loudness nil/NaN/Inf; `gain = -7 - (loudness - 14)`;
if `gain >= -0.05` → nil (never boost); clamp `gain >= -24`; return gain.
`effectiveVolume`: base clamped 0...1; gain nil → base; else `base * pow(10,
gain / 20)`, clamped 0...1.
- `PlaybackController`: `@ObservationIgnored private var currentLoudnessDB:
  Double?` set from `StreamInfo.loudnessDB` when installing a remote item
  (thread through `installRemoteItem`/`installLoadedItem`; nil for local) and
  cleared on load/reset/adopt as appropriate; `var loudnessNormalizationEnabled:
  Bool { get set }` persisted under setting `loudness_normalization` (absent =
  true); `applyEffectiveVolume()` sets `player.volume =
  Float(LoudnessNormalization.effectiveVolume(base: volumeStorage, gainDB:
  loudnessNormalizationEnabled ? LoudnessNormalization.gainDB(for:
  currentLoudnessDB) : nil))`; called from init, volume setter, loudness setter,
  install/adopt/reset. `volumeStorage`/`volume` keep the base volume (persisted
  percent unchanged). Tests `LoudnessTests.swift` (formula cases: nil, 0, 4,
  7, 7.05, 10, 100, NaN, Inf; effective volume clamp) + PlaybackTests for
  setting persistence and volume application.
- Settings UI: Playback section toggle "Loudness normalization" bound to
  `env.playback.loudnessNormalizationEnabled`, detail "Even out loudness across
  YouTube Music tracks."

### Persistence (pass 10)

- Settings key `loudness_normalization` boolean string (`"true"`/`"false"`,
  default `true`).
- No new tables/migrations. Filesystem: `LocalPaths.logsRoot =
  dataRoot/logs` created by `ensureDirectories()` and excluded from backup;
  contains `ryotunes.log` and rotated `ryotunes.log.1`. Share cards are rendered
  to temporary PNG files for the system share sheet; no persistent share-card
  folder on iOS.

### Pass 10 lanes (disjoint scopes)

- core-diag (@fixer): new Core/Diagnostics/{DiagLog,StorageReport}.swift, Core/Local/LocalPaths.swift, Core/Lyrics/LyricsService.swift (clearCache only), Core/Downloads/DownloadManager.swift (log failures), Core/Remote/RemoteController.swift (log failures), Core/Providers/{SoundCloud/SoundCloudAuth,Tidal/TidalAuth,YouTube/YouTubeAuth}.swift (handleRejected logs), RyotunesTests/{DiagLogTests,StorageReportTests}.swift
- loudness (@fixer): Core/Providers/MusicProvider.swift (StreamInfo field), Core/Providers/YouTube/{YouTubeProvider,YouTubeModels,YouTubeParser}.swift, new Core/Playback/LoudnessNormalization.swift, Core/Playback/PlaybackController.swift (loudness volume + playback DiagLog calls), RyotunesTests/{YouTubeTests,PlaybackTests,LoudnessTests}.swift
- share-core (@fixer): new Core/Share/{ShareCardModels,ShareCardBuilder,ShareCardPresenter}.swift, RyotunesTests/ShareCardTests.swift
- design-share (@designer): new UI/{ShareCardCanvas,ShareCardSheet}.swift, UI/{RootView,NowPlayingView}.swift, Design/LithicTrackRow.swift, Design/** as needed, ios/DESIGN.md
- design-settings (@designer): UI/SettingsView.swift, new UI/DiagnosticsView.swift, no Design/** edits, no DESIGN.md
- orchestrator: AppEnvironment (diag/shareCards/storage/clear methods, launch log), PERSISTENCE.md, final validation.
