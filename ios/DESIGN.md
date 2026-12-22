# Ryotunes iOS: the Lithic design lane (pass 1)

This file records how the iPhone UI under `ios/Ryotunes/Design/` and
`ios/Ryotunes/UI/` was ported from Ryoku's Lithic language, which values are
taken verbatim from the references, and which are approximations for a phone.
The pass contract is `ios/ARCHITECTURE.md`; the reference material is
`docs/lithic/` and `tokens.json` in the Ryoku repository and Ryotunes'
`internal/client/ui/look/*.go` and `internal/client/ui/chrome/*.go`.

Pass 2 keeps this foundation and makes the Search place real over the
SoundCloud provider; section 4 ("Search over SoundCloud (pass 2)") records
what Search does now and what was extracted for it.

## 1. What was ported and from where

### Tokens (`Design/LithicTokens.swift`)

| Group | Source | Values |
|---|---|---|
| Cuts | `tokens.json` cut, `style.json` corner | token 3, toggleKnob 2, toggleTrack/tooltip 4, segment 5, small/mid/menu/overlay/placard/large 8, notch 12, pressed plaque 12, cover thumb 6 (`look.Shape{Cut: 6}` in `compactplayer.go`), badge 3, empty frame 21 (72 x 0.293) |
| Space | `tokens.json` space | s1 4, s2 8, s3 13, s4 21, s5 34, s6 55 |
| Alpha | `tokens.json` alpha, `palette/washes.go`, `kit/regsheet.go` | disabled .5, hover fill .10, press row .08, hatch .30, scrim .62/.45, selection wash .16/.14, line .08/.10, guide .16/.20, guide lit .36/.42, hover .06/.07, press .10/.12, registration inks .07/.13/.32 dark and .10/.16/.36 light |
| Plaques | `components.md` plaque geometry | 40 tall, inset 18, icon 19, gap 8; small 32 / 13 / 17 / 6; press cut +4, sink 1 |
| Compact player | `look/geometry.go` PlayerCompact, `compactplayer.go` | 64 tall strip, 44 cover cut 6, 13 inset, 2 pt progress blade |
| Bottom nav | `look/geometry.go` BottomNav, `chrome/bottomnav.go` | 56 tall bar, 4 inset, 48 tile, 19 glyph |
| Sheet | `layout.md` page head/sections, `kit/empty.go`, `kit/tickruler.go`, `kit/regsheet.go` | page inset 21, header gap 26, section title gap 13, slab inset 21, slab cut 8, facts label column 140 / row 44 / gap 21, empty frame 72 / icon 30 / body max 420, ruler pitch 8 / height 7 / short 4 / every 5th / marker 24 x 3, registration cell 24 / every 4th / plus arm 3 / cross arm 6 / margin 14 |
| Slider / seek | `tokens.json` size.slider* | track 6, handle 8 x 20 (cut 2), pressed handle +2, hit height 44 |
| Toggle | `components.md` Toggle | track 40 x 22 cut 4, knob 14 cut 2, inset 4 |
| Chips | `components.md` Filters | height 32, inset 13, cut 8, gap 4 |

### Colour (`Design/LithicTheme.swift`)

Every role is the `signature` table of `tokens.json`, unmodified:

- **Dark**: ground/stone1/stone2/slab `#000000`, stone3 `#161514`, stone4 `#1b1918`,
  field `#23211f`, vein `#46433f`, edge `#66625e`, fg `#cdc4ba`, fg2 `#b0a9a0`,
  fg3 `#958f87`, sel/gold `#ce5e32`, onSel/onGold `#000000`, onSel2 `#1a100a`,
  goldInk `#dc6a3e`, jasper `#eb596c`, scrim `#000000` at 0x9e/255,
  minerals jade `#7ab8a0`, lapis `#8aa2d6`, amber `#d8ad52`.
- **Light**: ground/stone1/stone2/slab `#e8e6e4`, stone3 `#f0eeec`, stone4 `#fbf9f7`,
  field `#f6f4f2`, vein `#cac7c3`, edge `#bcb9b5`, fg `#1e1a15`, fg2 `#56504a`,
  fg3 `#6b655f`, sel/gold `#ce5e32`, onSel/onGold `#000000`, onSel2 `#1a100a`,
  goldInk `#b04313`, jasper `#ba334a`, scrim `#000000` at 0x73/255,
  minerals jade `#25715c`, lapis `#3d5f99`, amber `#855d00`.

Derived roles follow `palette.md`: `container` and the selection wash are `sel`
at .16 (dark) / .14 (light); the washes are `fg` at the Hub's alphas;
`onDanger` is `inkOn(jasper)` (black in dark, white in light); `onSel2` is kept
for parity. `LithicColors` exposes the Lithic role names (`ground`, `fg2`,
`sel`, `vein`...) and job aliases (`background`, `panel`, `surface`, `raised`,
`ink`, `muted`, `faint`, `accent`, `onAccent`, `hairline`, `success`,
`danger`).

**Provider brand colours** are the literals from `look/brand.go`: YouTube
`#ff2d2d`, Spotify `#1db954`, SoundCloud `#ff5500`, TIDAL `#4fc3dc`, and the
lapis fallback for local files and radio. `providerFill(_:)` returns the raw
fill; `providerInk(_:)` is a port of `BrandInk`: unchanged when it clears 4.5:1
on the paper, otherwise its HSL lightness moves toward white (dark) or black
(light) until it does.

**Not ported (documented approximations):**

- Only the standard light and dark ladders exist. High contrast, wallpaper
  palettes, tint, cover-tinted planes and the per-edition accents are desktop
  settings with no pass-1 iPhone control.
- Washes are `Color.opacity` blends (Core Animation compositing) rather than
  the Hub's sRGB-solved `SRGBAlpha`; over the paper they land within a level.
- No cover-sampled accent: `sel`/`gold` stay Ryoku orange. The blurred cover
  backdrop on Now Playing is the artwork blurred (46 pt), slightly desaturated
  and faded into `ground` with a three-stop gradient, instead of the OKLCH
  lightness band of `look/backdrop.go`. It is static.

### Typography (`Design/LithicTypography.swift`)

Geologica and Martian Mono are not bundled, so the roles map to the system
faces: SF Pro (default design) for the sans roles and SF Mono (`.monospaced`)
for the mono roles. Sizes and weights are the token values: name 52 bold,
sentence 34 bold, pageTitle 32 bold, section 21 bold, title/row 15 medium,
proof 15 regular, body 14 regular, label 13 medium, detail 13 regular,
caption/group 12, mono 10, monoSm 9. Display roles get slight negative tracking
(-0.2 to -1.0) as a stand-in for Geologica's tighter setting; spaced capitals
use the Hub's tracking (0.8 to 1.4, 2 for the colophon gloss) and `.textCase`,
never typed capitals.

Deviations: `hero` (28/34 bold) is the Now Playing title, a narrowed
`sentence` for phone width. Dynamic Type scales every role from a mapped system
text style through `UIFontMetrics`, capped per role (display roles at
xxLarge, section at xxxLarge, mono at xLarge, the rest at accessibility2) and
at 1.9x growth. `label`, `mono` and `monoSm` use tabular figures.

### Motion (`Design/LithicMotion.swift`)

Durations and curves are the token values: chisel `(0.2, 0, 0, 1)` for
controls, press 90 ms, navigate 200 ms, reveal 200 ms + 40 ms stagger, select
and move 240 ms, switch 240 ms, tint/field 320 ms, dialog 300/160 ms, placard
300/220 ms with a 5 s life, count-up 640 ms, highlight 1600 ms, seal 1480 ms.
The Hub's working curve, OutCubic, is `(0.33, 1, 0.68, 1)` for rows, page
changes, the ruler marker and the selection wash. Every animation checks
`accessibilityReduceMotion`: when on, changes land at once and loops (the
working seal, the now-playing bars, the placard drain) hold still while their
timers and state text keep working. `lithicReveal(_:)` implements Lithic's
Reveal: page blocks rise 8 pt and fade in over 200 ms on chisel, 40 ms apart,
the first five only; it is used on the page head and section blocks of Home,
Library, Settings, Search and Radio.

## 2. Shapes and components (`Design/`)

- **`CutRect`** (`LithicShapes.swift`): an `InsettableShape` with an
  independent 45 degree cut per corner. `inset(by:)` shrinks the rectangle and
  reduces each cut by `inset * (2 - sqrt(2))`, so `strokeBorder` draws an even
  1 pt hairline inside the chamfer exactly as `CutRect.qml` does. Cuts clamp
  proportionally on small planes. Asymmetric cuts are supported for notched
  shapes (docked corners with 0 cut).
- **`RegistrationSheet`**: Canvas dot grid, plus marks every fourth crossing,
  four print-register crosses; static, non-interactive.
- **`TickRuler`**: 8 pt ticks, every fifth tall, vein baseline, 24 x 3 `sel`
  marker easing 120 ms on OutCubic.
- **`HatchPattern`**, **`BladeShape`**, **`BladeBar`**, **`WorkingSeal`**,
  **`NowPlayingBars`**, **`TickCorner`** / `lithicPlateTicks()`.
- **Plaque button style** (`LithicPlaqueButtonStyle`, `LithicPlaqueButton`):
  seven tiers (quiet, line, gold, tonal, danger, dangerLine, on), press cut
  +4 and 1 pt sink, disabled at 0.5, busy shows the working seal. The visual
  plaque keeps its 40/32 pt height inside a 44 pt hit target.
- **Icon button style** (`LithicIconButtonStyle`, `LithicIconButton`): quiet
  (fg2), strong (fg), gold, on (sel), tonal; 44 pt square default.
- **Row button style** (`LithicRowButtonStyle`): selection wash + press wash
  in the same cut.
- **Toggle** (`LithicToggleStyle`), **Slider** (`LithicSlider`), **Chip**
  (`LithicChip` + `LithicChipButtonStyle`), **Search field**
  (`LithicSearchField`: prompt, VoiceOver label, optional `onSubmit`, 44 pt
  clear button).
- **Layout parts** (`LithicLayout.swift`): `LithicPageHead` (title, lead,
  spec strip with lit facts), `LithicSectionHead` (title, hairline, ordinal or
  count mark), `LithicSlab` (paper, cut 8, vein hairline, inset 21 or 0),
  `LithicFacts` / `LithicFact`, `LithicSettingRow`, `EmptyState` (octagonal
  72 pt vein frame, 30 pt fg3 glyph, title, body, actions), `LithicColophon`
  (力と美のために + page id).
- **Overlays** (`LithicOverlays.swift`): `LithicOverlayCenter` (one dialog and
  one placard at a time, injected by `RootView`), `LithicDialogView` (stone4,
  cut 8, vein hairline, scrim, quiet/gold/danger plaques) and
  `LithicPlacardView` (sel plane, onSel text, Dismiss, 2 pt drain blade).
- **Artwork** (`ArtworkView.swift`): `ArtworkSource.resolve` accepts http(s)
  URLs, `file://` URLs and absolute paths; `ArtworkCache` decodes off the main
  actor (detached read for local files, `URLSession` for remote covers) and
  caches decoded `UIImage`s in NSCache. Remote covers load through that cache
  rather than `AsyncImage` so the same decoded image can feed both the cover
  and the blurred Now Playing backdrop without a second fetch.
  `ArtworkView` fills a square (fixed side or proposed width) clipped to a
  `CutRect` with a vein hairline; the fallback is `EmptyCoverArt` (field plane,
  quiet 45 degree hatch, note glyph). `ArtworkBackdrop` is the blurred cover
  layer for Now Playing.
- **Seek bar** (`SeekBar.swift`): 6 pt field band, `sel` blade, 8 x 20 cut-2
  handle that widens to 10 while held, full-width 44 pt drag target, elapsed
  and remaining labels in tabular `label` type that preview the target while
  dragging, adjustable accessibility action (+/- 5 s). `TimeFormat` and the
  `Track.artistLine` / `durationClock` helpers live here.
- **Transport** (`TransportControls.swift`): `PlayPauseButton` (gold cut-8
  plaque, glyph crossfade on chisel), `TransportIconButton` (quiet when off,
  solid `sel` plane when on), `TransportStepButton`.
- **Track row** (`LithicTrackRow.swift`): the slab row shared by Library and
  Search: ordinal in mono (or the moving now-playing bars for the current
  track), 40 pt cover cut 6, title over artists, duration in mono, the
  selection wash on the current track, and a hairline between rows. Tapping
  plays the row's list from its position; the context menu offers Play, Play
  next and Add to queue, plus Delete when the caller passes `onDelete` (the
  Library does; Search results do not).

### Deliberate deviations from the desktop components

- **Seek and volume handle.** The desktop slider is a handle-less band with a
  wake. On a touch screen a visible grab handle is needed, so the token's
  8 x 20 handle is drawn at the value (widening 2 pt while held) and the wake
  is omitted. The hit strip is 44 pt tall.
- **Empty state title** uses the `section` role (21/28 bold) rather than
  `title` (15/20 medium) for phone hierarchy.
- **Dialog padding** is 21 (the compact dialog inset) rather than 34, and the
  dialog caps at 420 pt wide.
- **Facts** fold their 140 pt label column at accessibility sizes.
- **No Code 39 barcode** in the colophon; the page id is set in mono capitals
  at the far edge.
- **Glosses are always shown** (the desktop's Japanese gloss switch is not in
  pass 1). The glosses are the real words from `docs/DESIGN.md`: 表紙, 書庫,
  放送, 設定, 検索, 再生, 音楽.
- **The confirm dialog is Lithic, not the system action sheet.** Deletes and
  error notices use `LithicDialogView` over the scrim, so the consequence text
  and the danger plaque match the Hub's `Confirm`. No native `.alert` or
  `.confirmationDialog` is used.
- **Stop after current** is a `LithicChip` whose label switches between
  "Stop after this track" and "Keep playing after this track" (the desktop's
  `queue.go` wording), so the state is carried by the word as well as the
  `sel` plane.
- **No hover states.** iPhone has no pointer hover; the hover washes and the
  close glyph's quarter turn are not drawn. Press states remain.

## 3. The shell (`UI/RootView.swift`)

- **Places**: Home 00 表紙, Library 01 書庫, Radio 02 放送, Settings 05 設定,
  Search 06 検索, with the desktop's numbering. Now Playing is 07 再生.
- **Masthead**: `§ 01` in `sel`, "Ryotunes / Library" in spaced capitals
  `fg2`, the gloss in `fg3`, `P 02/05` at the far edge, then the tick ruler.
  The ruler's 24 x 3 `sel` marker shows which of the five places is open
  (0 for Home, 1 for Settings), easing 120 ms on OutCubic when the place
  changes. This is the phone reading of the Hub's scroll marker.
- **Registration sheet** under the whole shell; pages are bare paper on it.
- **Bottom navigation** (`LithicBottomBar`): 56 pt bar under a vein hairline;
  five 48 pt tiles inside a 4 pt inset; the open place wears the cut-8
  selection wash (matched-geometry, so it travels over 240 ms OutCubic), its
  filled glyph in `sel` and its label in `fg`; the rest are `fg3`. Labels are
  mono capitals with 1.1 tracking. Each button is labelled for VoiceOver and
  carries `.isSelected` when open.
- **Content**: a `switch` over the place inside a `Group` keyed by `.id(place)`
  with a fade + 14 pt slide-in on OutCubic (fade only under reduced motion).
  Pages are not kept alive across switches.
- **Mini player**: docked above the navigation whenever
  `env.playback.current != nil` (vein hairline, 2 pt blade, 44 pt cover cut 6,
  title/artists, gold play/pause, quiet next); tapping the cover or words opens
  Now Playing; it slides in and out over 200 ms.
- **Placard**: shown at the foot of the content area, above the mini player
  and navigation, for 5 s with a draining blade; dismissed by its Dismiss
  button or by the timer.
- **Dialog**: centred over the whole shell (scrim covers the navigation too).
- **Theme**: `LithicTheme.system(colorScheme)` is injected with
  `.environment(\.lithicTheme, theme)`; `LithicOverlayCenter` with
  `.environment(overlays)`.

## 4. Screens

- **Home** (`HomeView.swift`): page head with spec strip (`Songs`, `Queue`,
  `Source`), section 01 "Now playing" (the loaded track card with 56 pt cover,
  title, artists, gold play/pause and a 2 pt progress blade; or a plain note
  and an "Open library" line plaque), section 02 "On this iPhone" (facts and
  a quiet "Open library" plaque), colophon. Nothing is invented: every figure
  is read from `env`.
- **Library** (`LibraryView.swift`): page head with spec strip (`Songs`,
  `Time`) and an Import plaque (quiet while the library is empty so the empty
  state's CTA is the one gold; gold once there are tracks). Import opens
  `.fileImporter(allowedContentTypes: LocalScanner.supportedContentTypes, allowsMultipleSelection: true)`
  (every supported audio type plus `.folder`, so folders can be picked and are
  enumerated recursively); picked URLs go to `env.library.importURLs` in a `Task`; imported songs raise
  a placard, failures raise a Lithic dialog listing each file and reason;
  cancellation is ignored. While `env.library.isImporting` the header shows
  the lapis working seal and "Importing files", and the import buttons show
  the seal and are disabled. Tracks render as `LithicTrackRow`s in a
  `LazyVStack` inside a slab: ordinal (or animated now-playing bars for the
  current track), 40 pt cover cut 6, title, artists, duration; the current
  row wears the selection wash. Tap plays
  `env.playback.play(tracks: tracks, startingAt: index)`. Context
  menu: Play, Play next, Add to queue, Delete. Delete asks in a Lithic
  confirm ("Delete “Title”?" / consequence / Cancel + danger Delete), then
  calls `env.library.delete(track)` and `env.playback.removeTracks(ids: [track.id])`
  so the song also leaves the queue, with a placard on success and an error
  dialog on failure. Pull to refresh calls `env.library.reload()`. The empty
  state is `EmptyState` with a gold "Import music" plaque.
- **Now Playing** (`NowPlayingView.swift`), full-screen cover: cover backdrop,
  351 pt artwork (capped at 440 in landscape) with plate registration ticks,
  title in `hero`, artists, album, `SeekBar` (elapsed + remaining), transport
  (shuffle, previous, gold play/pause 64, next, repeat cycling off → all →
  one), hairline, stop-after-current chip, volume slider bound with
  `@Bindable`, then "Up next" with every queue row numbered, the current row
  highlighted and animated bars, tap calls `playQueueEntry(at:)`, long press
  on a later row removes it via `removeFromQueue(at:)`. Close chevron in the
  top bar; empty state ("Nothing playing" / "Choose a track to see it here.")
  when `env.playback.current == nil`.
- **Settings** (`SettingsView.swift`): Playback 01 (Volume bound to
  `playback.volume` with live percentage), Library 02 (real song count, total
  time, storage facts, note that imported files are copied into Ryotunes'
  folder), About 03 (app, version from the bundle with 1.0.0 fallback, design,
  motto and gloss, colophon note). No non-functional controls.
- **Search** (`SearchView.swift`): the real search over SoundCloud. Page head
  ("Search", "Find any song on SoundCloud and play it here.", `Source
  SoundCloud`), the enabled `LithicSearchField` ("Search SoundCloud"), a
  debounced query, a results spec strip (`Results`, `Source`, `Query`) and a
  `LazyVStack` slab of `LithicTrackRow`s that play the results as a queue and
  page in more at the end. States, copy and behaviour are under "Search over
  SoundCloud (pass 2)" below.
- **Radio** (`RadioView.swift`): honest placeholder: page head, empty state
  ("No stations yet") explaining that stations arrive with the providers pass,
  quiet "Open library" plaque.

### Search over SoundCloud (pass 2)

- **Field.** `LithicSearchField` (`Design/LithicControls.swift`) is enabled and
  bound to `@State private var query`, with the "Search SoundCloud" prompt,
  `.submitLabel(.search)`, autocorrection and auto-capitalisation off, a
  44 x 44 clear button, and a VoiceOver label of "Search SoundCloud" (the
  prompt stays a placeholder). The keyboard's Search key calls `onSubmit`,
  which skips the debounce and asks at once. The scroll view uses
  `.scrollDismissesKeyboard(.immediately)`. Clearing the field is the cancel:
  it cancels the pending task and returns to the invitation.
- **Debounce and staleness.** Every change of `query` trims whitespace; an
  empty query resets to idle. Otherwise the previous task is cancelled, a
  generation counter is bumped, and a `Task { @MainActor in ... }` sleeps
  300 ms, checks cancellation, then calls
  `env.providers.provider(for: .soundcloud)?.search(trimmed, kind: .tracks,
  offset: 0, limit: 20)`. A result is applied only when the task was not
  cancelled, its generation is still current, and the trimmed field still
  matches the query that was sent.
- **States.**
  - Idle: `EmptyState` "Search SoundCloud" / "Type a song, artist or mix to
    begin." with a quiet "Open library" plaque.
  - First search: a slab with a lapis `WorkingSeal`, "Searching SoundCloud",
    and "Looking for “query”".
  - Results: the spec strip and slab below.
  - Empty results: `EmptyState` "No results for “query”" / "Nothing on
    SoundCloud matches. Try another spelling."; the query stays in the field.
  - Error: an inline slab with a jasper alert glyph, "Search did not finish",
    `ProviderError.userMessage` (or "Could not reach SoundCloud. Check your
    connection and try again.") and a line "Try again" plaque that repeats the
    query at once.
  - No provider registered: `EmptyState` "SoundCloud is not available" /
    "Search has no SoundCloud source to ask. Your library still plays on this
    iPhone." with the quiet library plaque; the field is disabled.
- **Results.** The strip reads `RESULTS 20  SOURCE SoundCloud  QUERY …` in the
  page-head spec-strip manner (monoSm, `fg3` labels, `fg` values, tracking
  1.2, 18 apart); the first two facts hold their width and the query takes
  the rest, truncating at the tail. Rows are `LithicTrackRow`s (extracted to
  `Design/LithicTrackRow.swift` and shared with the Library), so the current
  track wears the selection wash and animated bars and the context menu is
  Play, Play next, Add to queue (no Delete). Tapping a row calls
  `env.playback.play(tracks: results, startingAt: index)`.
- **Re-searching.** While a new query is debounced or in flight and the
  previous results are still on screen, the old strip and rows stay put and a
  small lapis seal with "Searching SoundCloud" appears in a reserved 18 pt
  slot under the field, so nothing jumps. The strip keeps naming the query
  those rows answer until the new page lands.
- **Pagination.** When the last row appears and a `next` token exists (no
  search pending, no page loading, no paging error showing), the view calls
  `searchMore(token)`. New tracks are appended in order, deduped by id; a page
  with nothing new, or the same token again, ends the run. While loading, a
  footer row inside the slab shows a lapis seal and "Finding more songs". A
  paging error keeps the existing rows and shows the message with a quiet
  "Try again" plaque in the footer; it never wipes the list.
- **Motion and accessibility.** State swaps animate on the quick curve unless
  `accessibilityReduceMotion` is on; the seal and bars hold still under
  reduced motion. The spec strip is one VoiceOver element ("20 results from
  SoundCloud for …"), the loading slab and paging footer combine, rows keep
  the Library's label/value/hint, and every icon-only control (the field's
  clear button) has a label. Controls keep 44 pt targets; text uses the Lithic
  roles with their Dynamic Type caps.

### Copy

All strings are English, sentence case, second person, no em dashes, no
exclamation marks, no "OK". Errors say what happened and what to do next
("Could not open the files" / "<reason> Try again, or pick another file.").
Counts are zero-padded in the sheet (`Songs 03`), durations are `m:ss`, and
quoted titles use curly quotes. Running heads and place names are set in
capitals by `.textCase`, never typed in capitals.

## 5. Files

```
ios/Ryotunes/Design/
  LithicTokens.swift        cuts, space, alpha, metrics
  LithicTheme.swift         palette, derived roles, brand colours, EnvironmentKey
  LithicTypography.swift    roles, Dynamic Type, LithicText, lithicType()
  LithicMotion.swift        curves, durations, ready animations, haptics
  LithicShapes.swift        CutRect, registration sheet, tick ruler, blade, seal, bars, plate ticks
  LithicControls.swift      plaque/icon/row button styles, toggle, chip, slider, search field
  LithicLayout.swift        page head, section head, slab, facts, setting row, empty state, colophon
  LithicOverlays.swift      overlay centre, dialog, placard
  ArtworkView.swift         artwork source/cache/view, empty cover, backdrop
  SeekBar.swift             TimeFormat, Track helpers, SeekBar
  TransportControls.swift   play/pause, toggle transport, step buttons
  LithicTrackRow.swift      slab track row shared by Library and Search
ios/Ryotunes/UI/
  RootView.swift            LithicPlace, RootView, MastheadBar, LithicBottomBar
  HomeView.swift            HomeView, HomeNowPlayingCard
  LibraryView.swift         LibraryView, import/delete flows
  NowPlayingView.swift      NowPlayingView and its private sections
  MiniPlayerBar.swift       MiniPlayerBar
  SettingsView.swift        SettingsView, SettingsPlaybackSection
  SearchView.swift          SearchView, SearchSpecStrip
  RadioView.swift           RadioView
ios/DESIGN.md               this file
```

## 6. Risks and things a compiler must confirm

Written on Linux without Xcode or a Swift toolchain, so nothing here has been
compiled yet. The code sticks to iOS 17 APIs and the shared contract in
`ios/ARCHITECTURE.md`, and avoids `#Preview`, `@Entry`, iOS 18 modifiers and
third-party packages. Points to watch on the first macOS build:

- **Swift 5 concurrency diagnostics.** `ArtworkCache.fetchData` is
  `nonisolated` and returns `Data?`; decoding to `UIImage` happens on the main
  actor. `LithicOverlayCenter` is `@MainActor @Observable`. `Task` closures
  that touch playback or overlay state are annotated `@MainActor`. Expect at
  most warnings in Swift 5 mode, but check strict-concurrency settings.
- **`@Environment` reads in action closures.** `RootView.select(_:)` reads
  `reduceMotion` from the environment; it is only called while `RootView` is
  installed. `LibraryView` captures `env.library` and `overlays` into locals in
  `body` before the file picker closure uses them.
- **Custom `ButtonStyle` hit areas.** Plaques, chips and icon buttons rely on
  a final `.contentShape(Rectangle())` / `CutRect` to make the full 44 pt box
  tappable. Verify with a device or simulator that the 32 pt plaques and chips
  respond across the whole 44 pt strip.
- **`matchedGeometryEffect` for the bottom-bar wash.** It sits on a
  conditional background inside a `ForEach`; if the wash does not travel in the
  simulator, replace it with a single positioned wash driven by the selection
  index.
- **Blur performance.** The Now Playing backdrop blurs a full-width image with
  radius 46 (`opaque: true`); check it on older devices and in landscape.
- **Symbol names.** `text.line.first.and.arrowtriangle.forward`,
  `text.line.last.and.arrowtriangle.forward`, `arrow.right.to.line`,
  `forward.end.fill`, `backward.end.fill`, `dot.radiowaves.left.and.right` and
  `repeat.1` are expected to exist in iOS 17's SF Symbols; a missing name
  renders an empty glyph rather than failing the build. Swap to a simpler
  symbol if one is absent.
- **Dynamic Type extremes.** Layouts were reasoned at the default size and at
  capped accessibility sizes; long titles in the Now Playing transport row and
  the bottom bar rely on `lineLimit(1)` plus `minimumScaleFactor`.
- **No previews or screenshots** were produced here. The first visual pass
  should check spacing of the masthead ruler, the 21 pt page inset on a 393 pt
  screen, and the Now Playing column against a real device.
- **Pass 2 Search depends on the parallel lanes' types.** `SearchView` reads
  `env.providers.provider(for: .soundcloud)`,
  `MusicProvider.search(_:kind:offset:limit:)`, `searchMore(_:)`, `SearchPage`,
  `SearchKind` and `ProviderError.userMessage` exactly as written in
  `ios/ARCHITECTURE.md` and delivered by the providers and playback lanes
  (`Core/Providers/**`, `AppEnvironment.providers`). Any rename there must be
  mirrored here.
- **Search tasks.** `SearchView` keeps `Task<Void, Never>?` handles in `@State`,
  creates them with `Task { @MainActor in ... }`, and mutates `@State` after an
  `await` only when the task was not cancelled, its generation is current and
  the trimmed field still matches the sent query. Expect at most Swift 5
  concurrency warnings for capturing the view struct in the `@Sendable` task
  closure.
- **Search field clear button.** It is 44 x 44 with `.padding(.trailing, -10)`
  so the glyph sits near the field's trailing edge while the tap area stays
  44 pt; check on device that the hit box is not clipped and does not overlap
  the text field, and that the reserved 18 pt searching slot under the field
  keeps the spec strip from jumping when the line appears.
- **Pagination trigger.** The next page is requested from the last row's
  `.onAppear`; verify in the simulator that appending a page does not re-fire
  it in a loop and that a failing `searchMore` leaves the existing rows in
  place with the footer's "Try again" plaque.
