# Ryotunes

Ryotunes is Ryoku's music player for YouTube Music, Spotify, SoundCloud, Tidal, internet radio and local files. Playback is audio only. The interface comes in the four Ryoku styles ([Lithic](https://github.com/ryoku-dev/ryoku/tree/main/docs/lithic), Material, Adwaita and Fluent) and follows the Style page of Ryoku Settings, so its style, colours, light or dark, contrast and motion change with the rest of the desktop.

Ryotunes 2.0 is a rewrite in Go of the 1.x Rust and Quickshell app; settings, library data and sign-ins carry over.

## The experience

| Surface | What it provides |
|---|---|
| Home | Continue listening, recent music, shortcuts, provider shelves and your last two weeks of listening |
| Search | Songs, albums, artists and playlists across the selected provider |
| Library | Liked music, account playlists, device playlists and local music |
| Radio | Searchable internet radio stations with live audio playback |
| Now playing | Artwork, track details, playback controls and access to the queue and lyrics |
| Lyrics | Synced and plain lyrics, click-to-seek and optional romanization |
| Queue | Manual ordering, continuation, shuffle, repeat and stop after current |
| Downloads | Audio downloads with bounded workers, progress and persistent history |
| Mini player | A compact second window backed by the same playback state |
| Integrations | MPRIS, media keys, tray, Last.fm, Discord and Listen Together |

Ryotunes does not play music videos.

## iPhone app

Ryotunes also comes as a native SwiftUI app for iPhone (iOS 17+): YouTube Music, SoundCloud, TIDAL, internet radio and local files, with the Lithic look, share cards, synced lyrics, a twenty-band equalizer, diagnostics and a remote for the desktop player — all on the phone, no daemon needed. The app is sideloaded as an unsigned IPA; build and install notes live in [ios/README.md](ios/README.md).

Captured on an iPhone XR running the pass 10 build with tracks by the cabs and Sundae May Club:

<table>
  <tr>
    <td><img src="docs/screenshots/01-home.png" width="220" alt="Home"></td>
    <td><img src="docs/screenshots/03-search-the-cabs.png" width="220" alt="Search: the cabs"></td>
    <td><img src="docs/screenshots/04-search-sundae-may-club.png" width="220" alt="Search: Sundae May Club"></td>
    <td><img src="docs/screenshots/06-artist-sundae-may-club.png" width="220" alt="Artist: Sundae May Club"></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/07-now-playing.png" width="220" alt="Now Playing"></td>
    <td><img src="docs/screenshots/08-queue.png" width="220" alt="Queue"></td>
    <td><img src="docs/screenshots/09-lyrics.png" width="220" alt="Lyrics"></td>
    <td><img src="docs/screenshots/10-share-card-holo.png" width="220" alt="Share card"></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/13-library.png" width="220" alt="Library"></td>
    <td><img src="docs/screenshots/15-radio.png" width="220" alt="Radio"></td>
    <td><img src="docs/screenshots/17-settings-equalizer.png" width="220" alt="Equalizer"></td>
    <td><img src="docs/screenshots/21-diagnostics.png" width="220" alt="Diagnostics"></td>
  </tr>
</table>

More screens — provider shelves, share-card looks and shapes, library playlists, accounts, data controls and logs — are in the [screenshot gallery](docs/screenshots/README.md).

## Lifecycle

| Action | Result |
|---|---|
| Close the window | The client closes while playback and active downloads continue in `ryotunesd` |
| Leave the daemon idle | With no client, playback, download or Listen Together room, the daemon exits after five minutes |
| Open Ryotunes again | The client reconnects to daemon-owned playback and queue state |
| Choose Quit | Playback stops, MPRIS unregisters, integrations close and the daemon exits |

## Install

Ryotunes 2.0 is a prerelease, [v2.0.0](https://github.com/Ryoku-dev/ryotunes/releases/tag/v2.0.0). GitHub's latest release is still the 1.x line.

### Ryoku

Ryoku Hyperion installs Ryotunes 2 for you. Install or update it from Ryostore › Ryoku apps, or run:

```sh
ryoku update
```

### Arch Linux and CachyOS

Download the pacman package and matching checksum from the [v2.0.0 prerelease](https://github.com/Ryoku-dev/ryotunes/releases/tag/v2.0.0), then verify and install them:

```sh
sha256sum -c ryotunes-2.0.0-1-x86_64.pkg.tar.zst.sha256
sudo pacman -U ./ryotunes-2.0.0-1-x86_64.pkg.tar.zst
```

The package has pacman epoch `1`, although the release filename does not include it. See [the Arch install guide](docs/INSTALL-ARCH.md) for source builds and service details.

### Void Linux

From a clone or release source archive, run:

```sh
./release/void/install.sh
```

The installer verifies the release package, repacks it as an xbps package and installs it with the dependencies in `release/void/depends`. See [the Void install guide](docs/INSTALL-VOID.md).

## Architecture

```mermaid
flowchart LR
    C["ryotunes client"] <-->|"Unix socket requests and events"| D["ryotunesd daemon"]
    D --> P["Providers: YouTube Music, Spotify, SoundCloud, Tidal, radio, local"]
    D --> M["mpv: audio playback"]
    D --> I["Integrations: MPRIS, tray, Last.fm, Discord, Listen Together"]
    K["ryotunes-cli"] --> D
    S["ryotunes-sync"] <--> I
```

The daemon owns playback, providers, storage and integrations. The client owns windows and presentation. See [the architecture guide](docs/ARCHITECTURE.md) and [persistence reference](docs/PERSISTENCE.md).

## Repository map

```text
cmd/
  ryotunes/          Gio desktop client
  ryotunesd/         playback daemon
  ryotunes-cli/      one request or event stream per invocation
  ryotunes-sync/     optional Listen Together relay
internal/
  client/            Lithic kit, connection, state, artwork and UI
  daemon/            protocol handlers and lifecycle wiring
  provider/          YouTube, Spotify, SoundCloud, Tidal, radio and local sources
  player/            mpv playback
  queue/             queue order, continuation and restore
  store/             SQLite and private files
  downloads/         download queue and workers
  lyrics/            lyric sources, parsing and romanization
  integrations/      MPRIS, tray, Last.fm, Discord and Listen Together
  protocol/          shared socket methods, events and wire types
release/             packages, user units, diagnostics and release gates
ios/                 native SwiftUI iPhone app (iOS 17+) and its tests
docs/                architecture, persistence, design, install, support and screenshots
```

## Development

Build and test the Go tree:

```sh
go build ./...
go test ./...
```

Run a daemon without touching the installed socket or library:

```sh
root=$(mktemp -d)
mkdir -p "$root/run" "$root/data" "$root/cache" "$root/config" "$root/state"
XDG_RUNTIME_DIR="$root/run" \
XDG_DATA_HOME="$root/data" \
XDG_CACHE_HOME="$root/cache" \
XDG_CONFIG_HOME="$root/config" \
XDG_STATE_HOME="$root/state" \
go run ./cmd/ryotunesd
```

Render a demo frame without a display:

```sh
ryotunes --demo --png out.png
```

Contributors should read [CONTRIBUTING.md](CONTRIBUTING.md) and run `./release/check.sh` before sending a change.

## License and credits

Copyright (C) 2026 Ryoku-dev and contributors.

Ryotunes' own source code is distributed under [GPL-3.0-or-later](LICENSE). The client and daemon binaries include GPL-3.0-only components and are distributed under GPLv3 only. The project copyright, trademark term, Lithic credit and retained upstream work are recorded in [NOTICE](NOTICE). Licenses for linked Go modules, fonts and icons are in [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES), and the full project history is in [UPSTREAM.md](UPSTREAM.md).
