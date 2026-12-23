# Ryotunes iOS — Persistence

This document describes the on-device persistence layer of the native iOS app
(pass 1). It complements `docs/PERSISTENCE.md`, which remains the reference for
the Go/Linux application. The iOS app does not read or migrate Go databases;
its schema is defined from scratch for Swift (`ios/Ryotunes/Core/Store/AppDatabase.swift`).

## Database location and connection

| Item | Value |
|---|---|
| Path | `Application Support/Ryotunes/ryotunes.sqlite` (`LocalPaths.databaseURL`) |
| WAL sidecars | `ryotunes.sqlite-wal`, `ryotunes.sqlite-shm` (SQLite-managed) |
| Driver | GRDB 7 `DatabaseQueue` (one serial connection) |
| Journal | WAL (`configuration.journalMode = .wal`) |
| Synchronous | `NORMAL` (`PRAGMA synchronous = NORMAL` in `prepareDatabase`) |
| Busy timeout | 5 seconds (`configuration.busyMode = .timeout(5)`) |
| Foreign keys | Enabled (`configuration.foreignKeysEnabled = true`) |
| Backup | `Application Support/Ryotunes` is marked `isExcludedFromBackup` |

`AppDatabase.openDefault()` creates the data directories, opens the database,
and applies pending migrations. `AppDatabase.open(path:)` does the same for an
arbitrary file path, and `AppDatabase.inMemory()` opens a migrated in-memory
database for tests. `migrate()` is idempotent and may be called again.

### Schema versioning

Schema changes are owned exclusively by GRDB's `DatabaseMigrator`. Applied
migration identifiers are recorded in GRDB's `grdb_migrations` table
(identifier `v1` for the initial schema). **`PRAGMA user_version` is never read
or written**; it is not binary-compatible with the Go schema's
`PRAGMA user_version=1`.

## Tables

All timestamps except `local_tracks.mtime` are Unix seconds (INTEGER).
`local_tracks.mtime` is a REAL Unix timestamp in seconds (fractional seconds
preserved from the filesystem).

### `settings`

Key/value store. Every value is a string, even when its logical type is
boolean, integer, JSON, or time.

| Column | Type | Constraints |
|---|---|---|
| `key` | TEXT | `PRIMARY KEY` |
| `value` | TEXT | `NOT NULL` |

### `local_tracks`

Imported local audio files and their complete `Track` metadata, so reloading a
`Track` is lossless. One row per file under `Music/`.

| Column | Type | Constraints / meaning |
|---|---|---|
| `id` | TEXT | `PRIMARY KEY`; `"LOCAL:<path>"` (`Track.localID(relativePath:)`) |
| `path` | TEXT | `NOT NULL UNIQUE`; POSIX path relative to `LocalPaths.musicRoot` (`Track.localPath`) |
| `title` | TEXT | `NOT NULL`; metadata title, else original basename, else `"Untitled"` |
| `artists_json` | TEXT | `NOT NULL`; JSON array of strings (`Track.artists`), fallback `["Unknown Artist"]` |
| `artist_id` | TEXT | nullable (`Track.artistID`; always NULL for imported local files in pass 1) |
| `album` | TEXT | `NOT NULL`; fallback `"Unknown Album"` |
| `album_id` | TEXT | nullable (`Track.albumID`; always NULL for imported local files in pass 1) |
| `duration` | REAL | `NOT NULL`; seconds (`Track.duration`, 0 when unknown) |
| `thumbnail_url` | TEXT | nullable; `file://` URL string of the extracted cover under `Covers/` (`Track.thumbnailURL`) |
| `rating` | TEXT | `NOT NULL DEFAULT 'none'`; `Rating.rawValue` (`none`, `liked`, `disliked`) |
| `track_no` | INTEGER | nullable (`Track.trackNumber`, best effort from tags) |
| `disc_no` | INTEGER | nullable (`Track.discNumber`, best effort from tags) |
| `mtime` | REAL | `NOT NULL`; final file modification time, Unix seconds |
| `file_size` | INTEGER | `NOT NULL DEFAULT 0`; final file size in bytes |

Index: `local_tracks_title` on `local_tracks (title COLLATE NOCASE)` (matches
the `ORDER BY title COLLATE NOCASE, id` used by `LibraryStore.reload()`).

### `plays`

Local play history. `track_id` is the `Track.id` (`LOCAL:<path>` for local
files; provider ids later). `song_json` is the JSON-encoded `Track`.

| Column | Type | Constraints / meaning |
|---|---|---|
| `id` | INTEGER | `PRIMARY KEY AUTOINCREMENT` |
| `track_id` | TEXT | `NOT NULL` |
| `played_at` | INTEGER | `NOT NULL`; Unix seconds |
| `song_json` | TEXT | `NOT NULL`; encoded `Track` |

Index: `plays_played_at` on `plays (played_at)`.

### `local_playlists`

Device playlists (no provider account required).

| Column | Type | Constraints / meaning |
|---|---|---|
| `id` | TEXT | `PRIMARY KEY` |
| `title` | TEXT | `NOT NULL` |
| `created_at` | INTEGER | `NOT NULL`; Unix seconds |
| `updated_at` | INTEGER | `NOT NULL`; Unix seconds |

### `local_playlist_tracks`

Ordered device-playlist members. `song_json` is the encoded `Track` snapshot.

| Column | Type | Constraints / meaning |
|---|---|---|
| `playlist_id` | TEXT | `NOT NULL`; part of `PRIMARY KEY (playlist_id, track_id)` |
| `track_id` | TEXT | `NOT NULL`; part of primary key |
| `position` | INTEGER | `NOT NULL`; 0-based ordering within the playlist |
| `song_json` | TEXT | `NOT NULL`; encoded `Track` |

Index: `local_playlist_tracks_position` on
`local_playlist_tracks (playlist_id, position)`.

## Settings keys

Values are always stored as strings. Integers use decimal strings; booleans use
`"true"` / `"false"` (readers also accept `"1"` / `"0"`). `SettingsStore`
returns `nil` for missing rows and unparseable values; `set(nil, for:)` deletes
the row.

| Key | Type / values | Default when absent | Consumer |
|---|---|---|---|
| `volume` | integer string `0..100` | `100` | Playback volume (`PlaybackController.volume`, 0...1 mapped to 0..100). |
| `queue_json` | JSON `{version:1, entries:[QueueEntry], currentIndex?, shuffle, shuffleOriginalIDs?, repeat, stopAfterCurrent}` | empty queue | Queue restore (`PlaybackController.restore()`). |
| `queue_index` | integer string; current queue index | no current entry | Queue restore; mirrors `currentIndex` in `queue_json` and is dropped/clamped when entries are removed. |
| `queue_position` | non-negative decimal seconds string | `0` | One-shot paused position restore; cleared after applying. |
| `provider` | `youtube`, `soundcloud`, `tidal`, `spotify`, `radio`, `local` | `youtube` | Active catalogue provider. |
| `appearance` | `system`, `light`, `dark` (reserved for the UI lane) | `system` | Interface appearance preference. |
| `soundcloud_client_id` | 32-character alphanumeric string (`^[A-Za-z0-9]{32}$`) | absent (discovered on demand) | SoundCloud guest `client_id` cache (`SoundCloudClientID`, pass 2). Cleared by `invalidate()` on 401/403; the public fallback id is never persisted. |
| `soundcloud_auth` | JSON object (`SoundCloudAuth`: `accessToken`, `clientID`, `expiresAt`, `username`, `userID`, `subject`) | absent | SoundCloud sign-in blob written by `SoundCloudAuthController` (pass 3); cleared on sign-out or a rejected token. |
| `youtube_visitor_data` | opaque string (`Cgt…` / `Cgs…`) | absent | YouTube Music InnerTube `visitorData` cache (`YouTubeClient`, pass 3); refreshed on a 5-minute cooldown or on bot-gate heal. |

Any additional key introduced by a later pass or another lane must be added to
this table. Keys from `docs/PERSISTENCE.md` that belong to Linux-only features
(proxy, tray, Discord RPC, autostart, browser cookie adoption, librespot,
equalizer, lyrics sources, Listen Together, Last.fm, etc.) are not used in
pass 1.

## Filesystem layout

Everything lives under the app sandbox's Application Support directory:

```
Application Support/Ryotunes/              dataRoot (excluded from backup)
├── ryotunes.sqlite                        database
├── ryotunes.sqlite-wal / -shm             SQLite sidecars
├── Music/                                 musicRoot (excluded from backup)
│   ├── <imported audio files>             flat, sanitized final names
│   └── .<uuid>.part                       transient staging copies
├── Covers/                                coversRoot
│   └── <sha256(trackID)>.jpg              extracted embedded artwork
└── CipherCache/                           YouTube player-JS cache (pass 3)
    ├── current_hash.txt                   player hash of the cached script
    └── player_<hash>.js                   cached base.js (6 h TTL)
```

- `LocalPaths.dataRoot` = `Application Support/Ryotunes`
- `LocalPaths.musicRoot` = `.../Ryotunes/Music`
- `LocalPaths.coversRoot` = `.../Ryotunes/Covers`
- `LocalPaths.databaseURL` = `.../Ryotunes/ryotunes.sqlite`
- `CipherCache/` is written by `YouTubeCipherSolver` (`Core/Providers/YouTube/YouTubeCipher.swift`):
  the YouTube player script used for signature / `n` deciphering, refreshed after 6 hours
  or when evaluation fails (cache invalidated + refetched once).
- `Music/`, the database directory, imported files, and cover files are marked
  `isExcludedFromBackup = true` (new files under an excluded directory do not
  reliably inherit the flag, so the importer marks each staged/final/cover file).

### Import pipeline

`LibraryStore.importURLs(_:)` handles files and folders picked through the
Files picker. Each URL is wrapped in
`startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()`
for the full lifetime of that URL's processing, including awaits. Copy, scan,
and database writes run off the main actor (`LocalImporter`); only
`LibraryStore.tracks` / `isImporting` are mutated on the main actor.

Per file:

1. Stage-copy the source to `Music/.<uuid>.part` (inside `musicRoot`).
2. Scan the staged file with AVFoundation (`AVURLAsset`): duration, title,
   artist, album, artwork, track/disc number. If the staged scan finds nothing
   (AVFoundation can be extension-driven and may not recognise `.part`), the
   scanner retries once against the original source while its security scope is
   still held. Fallbacks: title = original basename (else `"Untitled"`), artist
   `"Unknown Artist"`, album `"Unknown Album"`, duration `0`, no artwork, nil
   track/disc numbers.
3. Sanitize the final filename: NFC; last path component only; `/`, `:`, NUL,
   and control characters removed; leading/trailing spaces and dots trimmed
   from the base; empty base becomes `"Untitled"`; base capped at 120
   characters / 180 UTF-8 bytes; extension kept (alphanumeric, max 12 chars).
4. Rename to the final destination inside `musicRoot`. Existing files produce a
   deterministic suffix: `name (2).ext`, `name (3).ext`, ... Every candidate is
   checked to be contained in `musicRoot` (canonicalised, symlink-resolved,
   path-separator boundary, raw `..` rejected).
5. Embedded artwork, if any, is written best effort to
   `Covers/<sha256(trackID)>.jpg` and `thumbnail_url` is set to its `file://`
   URL string; otherwise `thumbnail_url` is NULL. (The bytes are stored as
   extracted, regardless of source format; the `.jpg` name is a stable key.)
6. Upsert the `local_tracks` row with `id = "LOCAL:<relativePath>"` and
   `path = <relativePath>` (POSIX separators), `mtime`, and `file_size`. On
   conflict on `path` every field is refreshed **except `rating`**, so
   re-importing the same path never resets a user's like/dislike. If the DB
   write fails, the final copy is deleted.
7. After the batch, `reload()` refreshes `LibraryStore.tracks`.

Per-file errors (missing file, unsupported extension, copy/scan/DB failure)
are collected as `"<filename>: <reason>"` strings in `ImportResult.failures`
and never abort the batch. A folder with no supported audio files reports a
single failure for the folder.

Folder imports are enumerated recursively: only files with extensions `mp3`,
`m4a`, `aac`, `flac`, `wav`, `aiff`, `aif`, `alac`, `mp4` (case-insensitive)
are considered; dotfiles/hidden directories are skipped; symlinks are not
followed; each discovered file must resolve inside the picked folder. A
single-file URL that is itself a symbolic link is rejected.

`LibraryStore.reload()` reads rows ordered by `title COLLATE NOCASE, id`,
decodes the full `Track`, and deletes rows whose file no longer exists (or no
longer resolves inside `musicRoot`). `LibraryStore.delete(_:)` removes the file
under `Music/`, its cover (if any), and the DB row; it is idempotent.

## Deviations from `docs/PERSISTENCE.md` (Go)

1. **Separate iOS schema.** No Go database is opened or migrated. Tables not
   used by pass 1 (`stream_url_cache`, `lyrics_cache`, `playlist_track`,
   `radio_station_cache`) are not created yet; later passes add them as
   additive GRDB migrations.
2. **No `PRAGMA user_version`.** Versioning is GRDB `DatabaseMigrator`
   (`grdb_migrations`, migration `v1`). Go's `user_version=1` is ignored.
3. **`local_tracks` is a full track store, not an mtime scan cache.** Go stores
   `path,title,artist,album,album_key,track_no,duration_secs,cover,mtime` keyed
   by absolute `path` and rescans metadata when mtime changes. iOS stores the
   complete `Track` with `id`, `path` (relative, unique), `artists_json`,
   `artist_id`, `album`, `album_id`, `duration` (REAL seconds), `thumbnail_url`,
   `rating`, `track_no`, `disc_no`, `mtime` (REAL), and `file_size`. There is no
   `album_key` or `cover` column; no rescan cache is needed because imported
   files are copied into `Music/` and indexed at import time.
4. **Relative paths and `LOCAL:<relPath>` ids.** Go uses absolute paths
   (`LOCAL:/abs/path`). iOS stores paths relative to `Music/` and builds
   `LOCAL:<relPath>`, which stays valid if the app container path changes
   between launches/updates.
5. **`plays` uses `track_id`.** Go's `plays` table uses `video_id`; iOS uses
   `track_id` holding the `Track.id`. `played_at` is Unix seconds in both.
6. **No startup cleanup of `LOCAL:%` history rows.** Go deletes obsolete local
   history rows at startup; iOS keeps play history intact.
7. **No ffprobe / external scanner.** Metadata, duration, artwork, and track/disc
   numbers come from AVFoundation (`AVURLAsset`), best effort. Go's sidecar
   `covers/` and `local_folders` / `local_scan_version` settings do not exist;
   files are copied into `Music/` on import instead of scanning arbitrary
   folders.
8. **Cover files.** iOS extracts embedded artwork to
   `Covers/<sha256(trackID)>.jpg` (not `covers/*` sidecars) and stores the file
   URL in `thumbnail_url`; deletion removes the cover file.
9. **No Linux-only files or settings.** `downloads.json`, `logs/`, `spotify/`,
   `tidal/`, `playlist_cover:*`, `equalizer*`, cookies/tokens, and the XDG
   cache/state/runtime directories are not present. No playback cache exists in
   pass 1; local playback reads `Music/` directly.
10. **No POSIX permission juggling.** The app sandbox already provides private
    storage; directories are created with default permissions, and backup
    exclusion uses `URLResourceValues.isExcludedFromBackup` rather than modes.
11. **Settings.** `volume`, `queue_json`, `queue_index`, `queue_position`,
    `provider`, and `appearance` are used in pass 1 (see table above). Go's
    `queue_index` stores a fingerprint/index JSON; iOS stores the integer index.
    Go's renderer-visible defaults are not synthesized into the table;
    `SettingsStore` returns `nil` for absent keys and callers apply defaults.
12. **Import naming.** Imported files are flattened into `Music/` with
    sanitized names and deterministic `name (2).ext` collision suffixes; Go's
    scanner indexes folders in place.

## SoundCloud settings keys (pass 2)

The SoundCloud guest provider (`Core/Providers/SoundCloud/`) stores its
discovered API client id in the `settings` table. Sign-in is deferred to pass 3.

| Key | Type / values | Written by | Notes |
|---|---|---|---|
| `soundcloud_client_id` | 32-character alphanumeric string (`^[A-Za-z0-9]{32}$`) | `SoundCloudClientID` (`SoundCloudClientID.swift`) | Cache of the public api-v2 `client_id` scraped from `soundcloud.com` / `a-v2.sndcdn.com` assets (or adopted from `soundcloud_auth` in pass 3). Only valid ids are persisted; a stored value that fails validation is ignored and rediscovered. `invalidate()` (on HTTP 401/403) deletes the row and the in-memory cache so the next request rediscovers. When scraping fails, `SoundCloudClientID` returns the built-in fallback id (`3uJIGBRwdofKn6QKzONvDxUM1Vs4bTv9`) **without** writing it here, so a later invalidate/relaunch retries discovery. When `SoundCloudClientID` is constructed without a `SettingsStore`, the id is cached in memory only. |
| `soundcloud_auth` | JSON object (`SoundCloudAuth` — see the pass 3 table below) | `SoundCloudAuthController` (pass 3) | Added in pass 3; see "Pass 3 settings keys". |

Pass 2 adds no new tables and no new GRDB migration; the keys live in the
existing `settings` key/value table.

## Pass 3 settings keys

| Key | Type / values | Written by | Notes |
|---|---|---|---|
| `soundcloud_auth` | JSON object `{"accessToken": String, "clientID": String, "expiresAt": Date, "username": String, "userID": String, "subject": String?}` (`SoundCloudAuth`; JSONEncoder default date encoding = seconds since 2001-01-01) | `SoundCloudAuthController` (`Core/Providers/SoundCloud/SoundCloudAuth.swift`) | Written after the WKWebView sign-in proves the `oauth_token` cookie via `GET /me`; read on launch; cleared by `signOut()` or `handleRejected()` (401/403 on a personal request). Mirrors Go's `soundcloud_auth` (`internal/provider/soundcloud/auth.go`) with camelCase keys. |
| `youtube_visitor_data` | opaque visitor string from `music.youtube.com/sw.js_data` | `YouTubeClient` (`Core/Providers/YouTube/YouTubeClient.swift`) | InnerTube `visitorData`; sent as `context.client.visitorData` and `X-Goog-Visitor-Id`. Refreshed at most every 5 minutes and healed once on a bot-gate response. |

Pass 3 adds no new tables and no new GRDB migration.

## Pass 4 settings keys

| Key | Type / values | Written by | Notes |
|---|---|---|---|
| `tidal_auth` | JSON object (snake_case, Go-compatible): `{"access_token": String, "refresh_token": String?, "expires_at": Int (unix s), "user_id": UInt64, "country_code": String, "entitlement": "standard"\|"hires", "username": String?, "profile_name": String?}` | `TidalAuthController` (`Core/Providers/Tidal/TidalAuth.swift`) | Written after the device-code sign-in completes and on every token refresh (rotated refresh token persisted before use); read on launch; cleared by `signOut()` or `handleRejected()` (`invalid_grant` / `access_denied`). A stored blob without a non-empty `refresh_token` is treated as signed out and deleted. Mirrors Go's `tidal_auth` (`internal/provider/tidal/auth.go`). |

Pass 4 adds no new tables and no new GRDB migration.

## Pass 5 settings keys

| Key | Type / values | Written by | Notes |
|---|---|---|---|
| `youtube_auth` | JSON object (`YouTubeAuth`): `{"cookies": [{"name","value","domain","path","expiresAt"?,"secure"}], "accountName"?, "email"?, "channelID"?, "updatedAt"}` | `YouTubeAuthController` (`Core/Providers/YouTube/YouTubeAuth.swift`) | Snapshot of youtube.com/google.com cookies from the WKWebView sign-in (needs `SAPISID` or `__Secure-3PAPISID` for `SAPISIDHASH`). Cleared by `signOut()` or `handleRejected()`. Not a GRDB table. |

Pass 5 adds no new tables and no new GRDB migration.

## Pass 6 — migration v2, lyrics cache, history, local playlists

Additive GRDB migration `"v2"` (after `"v1"`, idempotent):

```sql
CREATE TABLE lyrics_cache (
    track_id TEXT PRIMARY KEY,     -- "m2:" + Track.id (matcher version prefix)
    lyrics_json TEXT,              -- NULL = negative (not found) cache, 24 h TTL
    fetched_at INTEGER NOT NULL    -- unix seconds
);
```

- `lyrics_cache`: positive rows (`lyrics_json` = `Lyrics` JSON) never expire; rows
  with NULL `lyrics_json` expire after 24 h. Written by `LyricsService`
  (`Core/Lyrics/LyricsService.swift`); keys with other prefixes are ignored.
- `plays` (from v1): now written by `HistoryStore.record` when playback reaches
  `min(duration/2, 30)` s on a queue entry; rows older than 30 days are pruned.
  Smart playlist ids (not rows): `RYOTUNES_ON_REPEAT`, `RYOTUNES_RECENTLY_PLAYED`,
  `RYOTUNES_REDISCOVER`.
- `local_playlists` / `local_playlist_tracks` (from v1): now used by
  `PlaylistStore`; playlist ids `RYOTUNES_LOCAL_PLAYLIST:` + 24 hex chars;
  positions rewritten 0..n-1 on remove/reorder; `updated_at` touched on change.


## Pass 7 — migration v3, downloads, equalizer key

Additive GRDB migration `"v3"` (after `"v2"`, idempotent):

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

- `downloads`: completed offline downloads only (`DownloadStore`,
  `Core/Downloads/DownloadStore.swift`). Files live under
  `Application Support/Ryotunes/Downloads/` (`LocalPaths.downloadsRoot`,
  excluded from backup); in-flight staging files under `Downloads/.staging/` are
  removed at launch. Interrupted jobs are not resumed.
- Settings keys added in pass 7:

| Key | Type / values | Default when absent | Consumer |
|---|---|---|---|
| `equalizer_json` | JSON `{version:1, active: {enabled, preamp, preset?, bands:[{type, frequency, gain, q, enabled}]}}` (Go `model.Equalizer` shape) | bypassed five-band Flat curve | `EqualizerController` (`Core/Audio/EqualizerController.swift`). Corrupt/unknown version reads as `.flat` without overwriting until the next user edit. User presets live under `equalizer_presets_json` (pass 8). |

- Filesystem: `LocalPaths.downloadsRoot = dataRoot/Downloads`; created by
  `ensureDirectories()` and marked excluded from backup.

## Pass 8 — migration v4, listening time, presets, search recents

Additive GRDB migration `"v4"` (after `"v3"`, idempotent):

```sql
ALTER TABLE plays ADD COLUMN listened_ms INTEGER NOT NULL DEFAULT 0;
```

- `plays.listened_ms`: milliseconds actually heard for the newest play row of a
  track, accrued by `PlaybackController` every 5 s while playing
  (`onListenAccrued` → `HistoryStore.addListenMs(trackID:ms:)`). Existing rows
  default to 0; `weekRecap` falls back to the track's known duration when a row
  has 0. No new tables.

- Settings keys added in pass 8:

| Key | Type / values | Default when absent | Consumer |
|---|---|---|---|
| `autoplay` | `"true"` / `"false"` | `true` | `PlaybackController.autoplayEnabled`; when on, a queue near its tail / at its end extends itself with related tracks (origin `.autoplay`, up to 20 at a time) via the seed provider's `related(trackID:)`. |
| `lyrics_romanize` | `"true"` / `"false"` | `false` | `LyricsService` output (`LyricsRomanizer.apply`) and Settings "Romanized lyrics" toggle. |
| `lyrics_word_by_word` | `"true"` / `"false"` | `true` | NowPlaying lyrics view (`LyricsKaraoke` per-word highlight) and Settings "Word by word" toggle. |
| `search_recents` | JSON array of strings (max 8, newest first, whitespace-normalized, case-insensitive dedupe) | `[]` | `SearchRecents` / SearchView recent searches; corrupt JSON reads as empty. |
| `equalizer_presets_json` | JSON `{"version":1,"presets":[{name, builtin?, preamp, bands:[...]}]}` (Go `EQPreset` shape; `builtin` omitted/false for user presets) | no user presets | `EqualizerController` (`savePreset`, `deletePreset`, `importProfile`). Built-in names (case-insensitive) are rejected; a non-nil key with corrupt JSON/unknown version blocks preset writes ("Stored equalizer preset data is unsupported and was left untouched.") and is left untouched. |

## Pass 9 — phone remote pairing

No new tables and no new GRDB migration. Settings key added in pass 9:

| Key | Type / values | Default when absent | Consumer |
|---|---|---|---|
| `remote_pairing` | JSON `{"name": String, "host": String, "port": Int, "token": String}` | absent (unpaired) | `RemoteController` (`Core/Remote/RemoteController.swift`). Persists the paired computer's Bonjour service name (or manual host), port, display name and pairing token returned by the desktop `remote_pair`; cleared on `unauthorized` or `forget()`. Token is a 64-char hex secret from the desktop; never logged. |

The desktop Go app stores its own `remote_control`, `remote_port` (renderer-visible), `remote_code` and `remote_token` (daemon-only) in its `settings` table (see `docs/PERSISTENCE.md`).

## Pass 10 — loudness normalization, diagnostics log

No new tables and no new GRDB migration. Settings key added in pass 10:

| Key | Type / values | Default when absent | Consumer |
|---|---|---|---|
| `loudness_normalization` | `"true"` / `"false"` | `true` | `PlaybackController.loudnessNormalizationEnabled`: applies YouTube Music's stream loudness attenuation (`LoudnessNormalization.gainDB`, Go `loudnessGain`) to the player volume without changing the stored base volume. |

Filesystem: `LocalPaths.logsRoot = dataRoot/logs` (created by
`ensureDirectories()`, excluded from backup) holds the diagnostics log
`ryotunes.log` and its rotation `ryotunes.log.1` (2 MiB limit, ring of the last
2000 entries loaded at launch). `ShareCardSheet` renders PNGs to temporary
files for the system share sheet; nothing persistent is written for share cards.
