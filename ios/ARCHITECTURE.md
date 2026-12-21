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
ios/Ryotunes/Core/Local/   LocalPaths, LocalImporter, LocalScanner        (core)
ios/Ryotunes/Core/Playback/ QueueEngine, PlaybackController, NowPlaying   (playback)
ios/Ryotunes/Resources/    Assets.xcassets, Info.plist (build settings in project.yml)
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
