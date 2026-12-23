# Ryotunes iOS

Native iOS 17+ SwiftUI port of Ryotunes 2.13.4. Single on-device app, no daemon,
no App Store constraints (personal sideload). The contract for the port — decisions,
module layout, shared Swift API, persistence rules and pass 1 scope — lives in
[`ARCHITECTURE.md`](ARCHITECTURE.md). Read that first before changing anything here.

## Screenshots

Device captures from an iPhone XR (iOS 18.7.12, pass 10) covering Home, Search,
artist pages, Now Playing, Queue, Lyrics, share cards, Library, Radio, Settings,
Equalizer and Diagnostics: [`docs/screenshots/`](../docs/screenshots/).

![Now Playing](../docs/screenshots/07-now-playing.png)

## Pass 1 scope

Buildable app in CI plus a real end-to-end local music loop:

- import audio files through the Files picker (copied into the app's Music folder)
- scan metadata into SQLite (GRDB) and list the library
- play / pause / next / previous / seek through a queue
- Now Playing sheet, lock-screen / Control Center metadata, background audio
- persisted queue and position restored on launch (paused)
- Lithic visual foundation and app shell (tabs/sidebar, Home/Search/Radio/Settings
  placeholders)

Out of scope for pass 1 (carried forward): streaming providers (YouTube,
SoundCloud, TIDAL), Spotify, gapless playback, EQ/FX, lyrics, downloads, the full
page set.

## Project layout

```
ios/
  project.yml                  XcodeGen spec (app + tests, GRDB 7.12.1 via SPM)
  ARCHITECTURE.md              pass contract (do not edit without coordination)
  Ryotunes/
    App/                       RyotunesApp.swift, AppEnvironment.swift
    Design/                    Lithic tokens, style, components
    UI/                        RootView.swift, screens, sheets
    Core/Models/               Track, ProviderID, Rating, queue types
    Core/Store/                AppDatabase, SettingsStore, LocalTrackStore
    Core/Local/                LocalPaths, LocalImporter, LocalScanner
    Core/Playback/             QueueEngine, PlaybackController, NowPlaying
    Info.plist                 bundle config (UIBackgroundModes: audio, etc.)
    Resources/Assets.xcassets  AccentColor (Ryoku orange), AppIcon
  RyotunesTests/               unit tests (run on the iOS simulator)
```

`Ryotunes.xcodeproj` is generated, not committed. `.gitignore` excludes it along
with `ios/build/`, `ios/build-device/`, `ios/Payload/`, `ios/*.ipa`,
`ios/screenshot*.png`, `ios/.build/` and `ios/SourcePackages/`.

## Continuous integration

[`.github/workflows/ios.yml`](../.github/workflows/ios.yml) runs on `macos-26-intel`
for pushes to the `ios` branch, pull requests touching `ios/**` or the workflow, and
manual `workflow_dispatch` (the arm64 hosted pool was capacity-starved in Dec 2026;
the Intel pool starts immediately):

1. installs XcodeGen and generates `Ryotunes.xcodeproj`
2. resolves GRDB and runs `xcodebuild ... test` on the newest available iPhone
   simulator picked dynamically from `xcrun simctl`
3. builds a Release app for `generic/platform=iOS` unsigned
   (`CODE_SIGNING_ALLOWED=NO`)
4. checks the built `Info.plist` has `UIBackgroundModes` containing `audio`
5. packages `Payload/Ryotunes.app` into `Ryotunes-unsigned.ipa` and uploads it as
   the **`ryotunes-unsigned-ipa`** artifact (retention 14 days)
6. best-effort: boots the simulator, launches the app and uploads a screenshot as
   the `ryotunes-screenshot` artifact

Download the IPA from the workflow run's **Artifacts** section on GitHub (requires
being signed in to GitHub). The IPA is unsigned — it must be re-signed on-device
or by a sideloading tool before it will install.

### Codemagic (Apple Silicon, faster)

[`codemagic.yaml`](../codemagic.yaml) at the repo root mirrors the same steps on a
free Codemagic personal plan (`mac_mini_m2`, 250 macOS min/month, Xcode 16.4 with
iOS 17.5/18.5 simulators). To enable it: sign in to <https://codemagic.io> with
GitHub, install the **Codemagic CI/CD** GitHub App on the fork, add the
`ryotunes` application, pick the `codemagic.yaml` configuration and create the
webhook. Artifacts (`Ryotunes-unsigned.ipa`, `screenshot.png`) appear on the build
page; `cancel_previous_builds` stops superseded runs to save minutes.

## Local Mac build

Requirements: macOS with Xcode 16 or newer (iOS 17 SDK), Xcode command line tools,
and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
cd ios
xcodegen generate
open Ryotunes.xcodeproj
```

Select the `Ryotunes` scheme and an iPhone simulator, then Run. For a real device,
pick your own team under *Signing & Capabilities* (or set `DEVELOPMENT_TEAM` in
`project.yml`) and change the bundle id if `dev.ryoku.ryotunes.ios` is not yours to
sign. `CODE_SIGN_STYLE` is Automatic and `DEVELOPMENT_TEAM` is empty in the repo so
CI and contributors never share a team id.

Command line equivalents (run from the repo root):

```sh
cd ios && xcodegen generate && cd ..
xcodebuild -project ios/Ryotunes.xcodeproj -scheme Ryotunes \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -derivedDataPath ios/build test
xcodebuild -project ios/Ryotunes.xcodeproj -scheme Ryotunes \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ios/build-device \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
```

Re-run `xcodegen generate` after adding or removing source files or changing
`project.yml`; the `.xcodeproj` is a build artifact.

## Sideloading (AltStore / SideStore)

The CI artifact `Ryotunes-unsigned.ipa` is a plain zip with `Payload/Ryotunes.app`
and carries no signature, so it cannot be installed with `xcrun simctl` or
Xcode's device runner as-is. Use a sideloading tool that re-signs with your Apple
ID:

- **SideStore** (recommended for on-device installs): install SideStore and its
  pairing/loopback setup (WireGuard VPN profile + pairing file, e.g. via
  Jitterbugpair on a computer), then add `Ryotunes-unsigned.ipa` as a source or
  import it into SideStore. SideStore signs it on-device with your free Apple ID
  and refreshes the certificate in the background.
- **AltStore**: install AltServer on a Mac/PC, connect the iPhone, install AltStore,
  then drag `Ryotunes-unsigned.ipa` into AltStore (or use *My Apps → +*). AltServer
  must be reachable on the same network to refresh.
- **Xcode** alternative for development: build and run directly from Xcode with a
  team selected; no IPA is needed.

Free Apple ID limits apply to both tools: development provisioning profiles expire
after **7 days** (the app stops launching until refreshed), at most **3 sideloaded
apps** can be registered at once, and Apple caps new App IDs per week. Paid Apple
Developer Program accounts get 1-year profiles and more apps. Background audio
(`UIBackgroundModes: audio`) works normally with sideloaded builds; the app is
iPhone-only and requires iOS 17.0 or later.
