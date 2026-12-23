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

Pass 3 keeps the same foundation and turns Home into real shelves from
SoundCloud and YouTube Music, adds playlist/album and artist pages pushed
inside Home's own `NavigationStack`, gives Search a source switch (SoundCloud
/ YouTube Music), and puts SoundCloud sign-in in Settings. The new shared
pieces live in `Design/LithicBrowse.swift` and `Design/LithicDetail.swift`;
sections 4 and 6 record the screens, the navigation pattern and the risks.

Pass 4 adds TIDAL's device-code sign-in to Settings (the TIDAL account slab
with its code plate and waiting line) and provider library sections to the
Library place: SoundCloud and TIDAL likes, playlists, albums and artists load
concurrently under the local music section, and Library now has its own
`NavigationStack` so cards push the same `PlaylistDetailView` and
`ArtistDetailView` pages Home does. The shared additions are the `code` type
role (`Design/LithicTypography.swift`), `BrowseCopy.libraryProviders`
(`Design/LithicBrowse.swift`) and `BrowseDestinationView`
(`UI/BrowseRoute.swift`); sections 1, 2, 4 and 6 record them.

Pass 5 replaces the Radio placeholder with the real directory page over the
Radio Browser provider and adds a like toggle beside the Now Playing title for
signed-in SoundCloud, TIDAL and YouTube Music accounts. The pass 5 follow-up
closes the loop on YouTube Music: Settings gains a `SettingsYouTubeSection`
(so `YouTubeAuthController.signIn()` / `signOut()` are reachable), and the
Library place now shows YouTube Music's liked songs, playlists, albums and
artists alongside SoundCloud's and TIDAL's (`BrowseCopy.libraryProviders`
becomes `[.soundcloud, .tidal, .youtube]`, and `LibraryView` maps `.youtube`
to `env.youtubeAuth.isSignedIn` and loads it with the others). No new shared
component was added to `Design/`: Radio reuses the page head, search field,
slabs, section heads, empty states, browse copy and overlays with a private
`StationRow` in `RadioView.swift`; Now Playing's like plaque is a private
`NowPlayingLikeButton` in `NowPlayingView.swift`; the YouTube Music account
slab is a private `SettingsYouTubeSection` in `SettingsView.swift`. Sections 4
and 6 record the screens, their states and the risks.

Pass 6 adds lyrics, play history and on-device playlists. Now Playing gains
two small plaques under the title block, "Lyrics" (a full-screen lyrics cover
with synced lines that follow playback and seek on tap) and "Add to playlist"
(the shared picker, also opened from the Library's local rows). The Library
gains a "Recently played" section (hidden while empty) and a "Playlists"
section holding device playlists and the three history-backed smart playlists
as cards, plus a "New playlist" prompt; device playlists and smart playlists
open `LocalPlaylistDetailView` and `SmartPlaylistView` inside Library's own
stack. The new shared pieces live in `Design/LithicPlaylists.swift`
(`PlaylistCopy`, `LithicPromptModel` / `LithicPromptDialogView`, and
`LithicAddToPlaylistPicker`); `LithicTrackRow` gains optional "Add to
playlist…" and "Remove from playlist" context-menu actions; `BrowseRoute`
gains `.localPlaylist` and `.smartPlaylist`. Section 4 ("Library", "Now
Playing", "LocalPlaylistDetailView", "SmartPlaylistView" and the three pass 6
subsections) and section 6 record the screens, copy and risks.

Pass 7 adds kind-filtered search, the five-band equalizer in Settings, offline
downloads across the Library, Settings and Now Playing, and a download
affordance on every track row. Search gains a kind chip row under the source
switch (`provider.supportedSearchKinds` in the provider's order), renders
albums, artists and playlists as browse cards in an adaptive grid, pages both
kinds, and now owns a `NavigationStack` for pushed album, playlist and artist
pages. Settings gains an "Equalizer" section (enable toggle, ten preset chips,
five band sliders with live dB readouts, preamp readout, Reset and the HLS
caption) and its Library slab gains a downloads summary and "Remove all
downloads"; the page now has seven sections (`01 / 07` … `07 / 07`). The
Library gains a "Downloads" section (hidden while empty) whose rows carry the
file size and a download glyph, play the downloaded list from the tapped row
and offer "Remove download"; every `LithicTrackRow` context menu gains the
state-aware Download / Cancel download / Remove download action for tracks
`DownloadManager` can save. Now Playing's action row gains the download
control (Download, Queued, percentage while downloading with tap to cancel,
Downloaded, Retry with the failure reason as a caption under the row). New
shared pieces are `Design/LithicDownloads.swift` (`DownloadCopy` size and
summary formatting), `LithicBrowseCard.fillsWidth`, `LithicSlider`'s optional
`step`/`valueText`, and `LithicTrackRow`'s download menu action. The new
subsections "Search kind filters (pass 7)", "Equalizer (pass 7)" and
"Downloads (pass 7)" in section 4 and the pass 7 risks in section 6 record the
details.

Pass 8 adds provider actions, queue editing, Home insights and Recap, karaoke
lyrics, search recents/suggestions/links, and Settings' equalizer editor (the
Settings lane's own file). Home gains "Jump back in" (the last two weeks'
distinct plays as song cards), "Picked for you" (`PickedForYou.rank` over the
loaded shelves, recent plays and top artists) and "Your listening" (a week
datasheet, two 14-day readings drawn as `LithicBarChart`s and a "Whole week"
plaque that pushes the new `RecapView` through `BrowseRoute.recap`). Search
shows "Recent searches" while the field is empty, up to six YouTube Music
suggestions while typing, and handles pasted YouTube playlist/track links and
Spotify links (inline "Spotify isn't available on this iPhone."). Now Playing
gains queue "Reorder" (a cover with a `List` in edit mode using
`moveInQueue`), "Save queue" (prompt then `QueuePlaylistSaver`) and "Clear
queue" (confirm then `clearQueue()`), "Start radio" for YouTube tracks, and
word-by-word karaoke highlighting on the active synced lyric line
(`LyricsKaraoke`) with romanized captions under lyric lines. Playlist/album
pages gain YouTube "Remove from playlist" and the "Save album" / "Saved"
toggle; every track row's context menu gains "Start radio" for YouTube tracks;
the add-to-playlist picker lists YouTube Music playlists when signed in and
creates the new playlist on YouTube Music for YouTube tracks. New shared
pieces are `Design/LithicInsights.swift` (`InsightCopy`, `LithicBarChart`,
`LithicChartAxis`), `UI/PlaylistActions.swift` (`ProviderActionCopy`,
`TrackRadioAction`), the optional provider on `LithicDetailBar`, and the
extended `LithicAddToPlaylistPicker`. The new pass 8 subsections in section 4
and the pass 8 risks in section 6 record the screens, copy and risks.

Pass 9 adds the Computer place (03 接続) for controlling Ryotunes on a
computer over the local network (`UI/RemoteView.swift` and the new
`UI/Remote*.swift` files). It is the sixth place in the bottom bar and the
first place that drives another device: audio stays on the computer and the
iPhone mirrors its state. Unpaired, it lists Bonjour-discovered computers,
asks for the pairing code in a Lithic prompt, and offers the manual host,
port (8765) and code form; connecting, failed and unauthorized states use the
existing slabs and copy. Connected, the dashboard shows the computer's name
and "Playing on <name>", a Now Playing slab (cover, title, artists, album,
seek, shuffle, previous, gold play/pause, next, repeat, stop after current,
volume, refresh), the Up next queue (tap to play, long press to remove,
Reorder cover using `moveInQueue`, Clear queued songs), Search (kind chips
Tracks / Albums / Artists / Playlists) and the computer's Home shelves;
playlist, album and artist cards push remote detail pages with "Play all",
track rows that play on the computer, an album "Save album" toggle and artist
top songs and shelves. No shared `Design/` component changed; the remote
pieces live in `UI/RemoteSupport.swift` and the new `Remote*.swift` screens.
The pass 9 subsection in section 4 and the pass 9 risks in section 6 record
the screens, copy and risks.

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
`sentence` for phone width. `code` (30/36 semibold, monospaced, tracking 2 at
the role and 3 at the call site, iOS pass 4) is the one-time sign-in code on
the TIDAL slab: it scales from `.title2` and caps at xxLarge like the other
display roles, so an eight-character code keeps the full plate width even at
accessibility sizes. Dynamic Type scales every role from a mapped system
text style through `UIFontMetrics`, capped per role (display roles at
xxLarge, section at xxxLarge, mono at xLarge, the rest at accessibility2) and
at 1.9x growth. `label`, `mono`, `monoSm` and `code` use tabular figures.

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
- **Toggle** (`LithicToggleStyle`), **Slider** (`LithicSlider`: optional `step`
  for VoiceOver increment/decrement and optional `valueText` so a dB slider can
  read "+3 dB" instead of a percentage; volume and seek sliders are unchanged),
  **Chip**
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
- **Track row** (`LithicTrackRow.swift`): the slab row shared by Library,
  Search, PlaylistDetailView, ArtistDetailView, LocalPlaylistDetailView and
  SmartPlaylistView: ordinal in mono (or the moving now-playing bars for the
  current track), 40 pt cover cut 6, title over artists, duration in mono, the
  selection wash on the current track, and a hairline between rows. Tapping
  plays the row's list from its position; the context menu offers Play, Play
  next and Add to queue, the download action for tracks
  `DownloadManager.isDownloadable` allows (Download for `.none` and `.failed`,
  Cancel download for `.queued`/`.downloading`, a destructive Remove download
  for `.downloaded`, reading `env.downloads.state(for:)` so it updates with the
  job; hidden for local and radio tracks, and a failed remove raises a Lithic
  dialog), plus Add to playlist… when the caller passes `onAddToPlaylist` (the
  Library's local rows), Remove from playlist when it passes
  `onRemoveFromPlaylist` (a device playlist page), and Delete when the caller
  passes `onDelete` (the Library does; Search results, playlists and artists do
  not). The optional actions are grouped behind `Divider()`s and the removal
  actions are destructive.
- **Browse parts** (`LithicBrowse.swift`, pass 3):
  - `BrowseCopy`: one place for the provider names ("SoundCloud",
    "YouTube Music", "TIDAL"), item kind titles ("Song", "Album", "Playlist",
    "Artist", "Station"), the Home/Search provider order
    (`catalogProviders = [.soundcloud, .youtube]`), the Library provider order
    (`libraryProviders = [.soundcloud, .tidal, .youtube]`; pass 4 added
    SoundCloud and TIDAL, the pass 5 follow-up adds YouTube Music), the
    fallback error line
    ("Could not reach <provider>. Check your connection and try again.") and
    the Search invitation line. `LithicOrdinal.mark(_:of:)` formats section
    marks ("02 / 07").
  - `LithicProviderMark`: an 8 pt `providerFill` square beside the provider's
    name in mono capitals set in `providerInk`, so each provider group carries
    its brand identity without spending the `sel` accent.
  - `LithicBrowseCard`: a shelf card, 132 pt wide (180 pt at accessibility
    sizes): the cut-8 cover with a small `ground`-filled, vein-outlined kind
    tag (cut 4) on its lower corner ("Song", "Album", "Playlist", "Artist"),
    title in `row` (two lines) over subtitle in `detail` (one line). The kind
    tag tells what a tap will do before it is made. `isBusy` replaces the tag
    with a working seal over a dimmed cover while a song resolves. VoiceOver
    reads "Title, Kind, Subtitle" with a hint ("Plays this song now", "Opens
    the playlist", ...). Pass 7 adds `fillsWidth` (default false): true lets
    the card and its cover stretch to the width the Search card grid offers,
    keeping a square cover via `ArtworkView(side: nil)` and `.aspectRatio(1,
    contentMode: .fit)`; shelves keep the fixed measure.
  - `LithicBrowseCardButtonStyle`: press wash cut 8 over the card plus a 1 pt
    sink, nothing moves; no layout change, so cards stay aligned to the page
    inset.
  - `LithicBrowseShelf`: a `LithicSectionHead` with its ordinal mark, then a
    horizontal `ScrollView` of cards that bleeds to the screen edges (the
    scroll view takes a negative page-inset padding and its row restores the
    inset), so cards scroll off the trailing edge while the first card lines
    up with the page inset. Hit targets are the full card (well over 44 pt).
- **Detail parts** (`LithicDetail.swift`, pass 3):
  - `LithicDetailBar`: the only chrome on a pushed page: a 44 pt quiet back
    chevron ("Back"), the running line "Ryotunes / Playlist" (or Album,
    Artist, Recap) in mono capitals `fg2`, and the provider mark at the far
    edge. Pass 8 makes `provider` optional (default nil): the Recap page has
    no single provider and omits the mark, while every existing page keeps it.
  - `LithicDetailHead`: the cut-8 cover (132 pt, 160 pt at accessibility
    sizes) beside the kicker ("Playlist", "Album", "Artist"), the title in
    `hero`, an optional subtitle, then the page-head spec strip (monoSm labels
    in `fg3`, values in `fg` or `sel` when lit, 18 apart). At accessibility
    sizes the cover stacks above the words so the title keeps the full width.
  - `LithicLoadSlab`: a slab with a lapis `WorkingSeal` beside the title and a
    detail line under it ("Loading SoundCloud" / "Fetching shelves from
    SoundCloud."), combined into one VoiceOver element.
  - `LithicErrorSlab`: a slab with the jasper alert glyph, title, message and
    an optional line "Try again" plaque (`.line` tier, small) when a retry is
    possible; used for provider failures on Home and for detail-page
    failures, and without a retry for an unavailable provider.
- **Playlist parts** (`LithicPlaylists.swift`, pass 6):
  - `PlaylistCopy.trackCount(_:)`: "No tracks yet", "1 track" or "5 tracks",
    shared by the Library cards and the add-to-playlist picker.
  - `LithicPromptModel` / `LithicPromptDialogView`: the Lithic dialog with one
    text field, for playlist names (new playlist in the Library, new playlist
    while adding a song, rename on a device playlist page). Same `stone4`
    plane cut 8, vein hairline, scrim, title in `section`, message in `body`
    `fg2` and action row as `LithicDialogView`; the field is the `field` plane
    cut 8 with an `edge` hairline that turns `fg2` while focused (the search
    field's recipe), 44 pt tall, `body` type, Done return key that confirms,
    words capitalisation, no autocorrection. The confirm plaque takes the
    model's kind (gold here) and is disabled while the field is only
    whitespace; a scrim tap cancels; the field focuses after 250 ms so the
    keyboard rises as the dialog lands. Callers draw it as an overlay with
    `.id(model.id)` so a new prompt starts with fresh text.
  - `LithicAddToPlaylistPicker`: the add-to-playlist cover shared by Now
    Playing and the Library's local rows. Full-screen Lithic paper with its
    own close bar ("Ryotunes / Add to playlist"), a slab carrying the song
    (cover, title, artists), the section head "Your playlists" with a count
    mark, one row per device playlist (ordinal in mono, playlist glyph, title
    over `PlaylistCopy.trackCount`, a quiet plus at the far edge, 60 pt
    minimum, hairline between rows), and a separate slab row "New playlist…"
    with a `sel` plus. With no playlists yet the list is replaced by a note
    ("No playlists yet. Create one and this song is added to it.") and only
    "New playlist…" remains. Tapping a playlist calls
    `env.playlists.add(_:to:)`, reports the stored title through `onAdded` and
    dismisses; "New playlist…" raises `LithicPromptDialogView` ("New
    playlist" / "Name the playlist. “Title” is added to it." / "Create and
    add"), creates the playlist, adds the song and reports it. Failures raise
    `LithicDialogView` inside the cover; a playlist that was created but
    could not take the song says so. The caller shows the "Added to “Title”"
    placard once the cover dismisses. Pass 8 extends it: when the reader is
    signed in to YouTube Music, the provider can edit playlists and the song
    is a YouTube Music track, a second block under the `LithicProviderMark`
    YouTube Music kicker lists the account's playlists from `provider.library()`
    (loading slab with a lapis seal "Loading YouTube Music playlists"; failure
    note "Could not load your YouTube Music playlists. The playlists on this
    iPhone still work."; empty note "No playlists on YouTube Music yet. Create
    one and this song is added to it."; rows with a `play.rectangle` glyph and
    the item subtitle or "YouTube Music playlist"). Tapping one calls
    `PlaylistEditor.addToPlaylist`; the busy row wears a lapis seal, and
    failures (including `PlaylistEditError.duplicate`'s "This track is already
    in the playlist.") raise "Could not add “Title”". "New playlist…" creates
    the playlist on YouTube Music (`createPlaylist` then `addToPlaylist`) when
    signed in with a YouTube track, with the prompt message "Name the playlist.
    “Title” is added to your YouTube Music library.", and otherwise keeps the
    device path; the YouTube add-after-create failure says the playlist was
    created but the song could not be added and reloads the YouTube list.
    Device playlists are still listed and added to for every track.
- **Download copy** (`LithicDownloads.swift`, pass 7): `DownloadCopy.size(_:)`
  formats byte counts in short units ("812 KB", "24.1 MB", "1.2 GB", decimal
  steps) and `DownloadCopy.summary(count:bytes:)` gives the Settings Library
  downloads line ("No downloads yet", "1 track · 4.2 MB", "3 tracks · 24.1 MB").
  The Library's Downloads rows reuse `size` for their file-size line.
- **Insights parts** (`LithicInsights.swift`, pass 8):
  - `InsightCopy`: `listeningTime(seconds:)` for Home's "Time listening" fact
    and readings ("0 min", "31 min", "1 h", "1 h 5 min"),
    `recapTime(ms:)` for Recap row durations ("45 s", "5 min", "1 h 05 min"),
    `playCount(_:)` ("1 play", "3 plays"), `pad2`, and day-string helpers for
    the history store's "yyyy-MM-dd" days: `shortDate` ("Jan 2"), `dayName`
    ("Tuesday, Nov 10"), `dayRange(first:last:)` ("Jan 2 - Jan 8") and
    `weekdayInitials(first:count:)` ("M", "T", ...). Parsing uses the current
    calendar/timezone with `en_US_POSIX`, so the day labels match the local
    days `HistoryStore` counted.
  - `LithicBarChart`: a row of cut bars standing on a vein baseline, scaled to
    the largest value, with zero values left as short vein stubs and optional
    per-bar monoSm ticks (used by the Recap's seven weekday letters and 24 hour
    labels). Colours come from the caller (`sel` for plays, `lapis` for
    listening time). One VoiceOver element with the caller's label and value;
    bars are hidden from VoiceOver.
  - `LithicChartAxis`: leading, optional middle and optional trailing monoSm
    labels spread across the chart width, for Home's 14-day readings where a
    tick per bar would be too cramped on a phone (first date, middle date,
    "Today"). Hidden from VoiceOver (the chart carries the summary).
- **Paper background** (`LithicPaper.swift`, pass 3 follow-up):
  `LithicPaperBackground` + `View.lithicPaperBackground()`. iOS 17's
  `NavigationStack` container paints an opaque system background over
  RootView's `RegistrationSheet` (CI screenshots showed the Home content area
  as plain white), so every page inside the stack (`homeScroll`,
  `PlaylistDetailView`, `ArtistDetailView`, and since pass 6
  `LocalPlaylistDetailView` — including its reorder `List` — and
  `SmartPlaylistView`) puts this behind its transparent `ScrollView`. It draws
  `theme.colors.ground` and a `RegistrationSheet` whose
  canvas is anchored to the window's top-leading corner (a `GeometryReader`
  reads the page's frame in `.global` and offsets the canvas by its origin)
  and clipped to the page, so dots, plus marks and register crosses continue
  the sheet RootView shows behind the masthead instead of restarting at the
  page's own top edge. Because the canvas is anchored to the window, the
  paper stays put during the push slide while the content travels over it.
  The background is non-interactive and hidden from VoiceOver. Pages without
  a `NavigationStack` (Search, Radio, Settings) keep relying on RootView's
  sheet and do not need the modifier. In pass 4 the Library place also wraps
  its page in a `NavigationStack` (for pushed playlist, album and artist
  pages), so its scroll carries `.lithicPaperBackground()` too. Pass 7 gives
  Search its own `NavigationStack` for card results, so its scroll carries the
  modifier as well; Radio and Settings remain outside any stack.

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

- **Places**: Home 00 表紙, Library 01 書庫, Radio 02 放送, Computer 03 接続,
  Settings 05 設定, Search 06 検索, with the desktop's numbering. Now Playing
  is 07 再生. The bottom bar order is Home, Search, Library, Radio, Computer,
  Settings.
- **Masthead**: `§ 01` in `sel`, "Ryotunes / Library" in spaced capitals
  `fg2`, the gloss in `fg3`, `P 03/06` at the far edge, then the tick ruler.
  The ruler's 24 x 3 `sel` marker shows which of the six places is open
  (0 for Home, 1 for Settings), easing 120 ms on OutCubic when the place
  changes. This is the phone reading of the Hub's scroll marker.
- **Registration sheet** under the whole shell; pages are bare paper on it.
- **Bottom navigation** (`LithicBottomBar`): 56 pt bar under a vein hairline;
  six 48 pt tiles inside a 4 pt inset; the open place wears the cut-8
  selection wash (matched-geometry, so it travels over 240 ms OutCubic), its
  filled glyph in `sel` and its label in `fg`; the rest are `fg3`. Labels are
  mono capitals with 1.1 tracking, `lineLimit(1)`, `minimumScaleFactor(0.65)`
  and tightening allowed, so the six titles share the width equally and
  "Computer" fits on a 375 pt screen without wrapping or clipping. Each
  button is labelled for VoiceOver and carries `.isSelected` when open.
- **Content**: a `switch` over the place inside a `Group` keyed by `.id(place)`
  with a fade + 14 pt slide-in on OutCubic (fade only under reduced motion).
  Pages are not kept alive across switches.
- **Detail navigation (pass 3, extended to Library in pass 4, playlists in
  pass 6, Recap in pass 8).** Home and
  Library each wrap their page in a `NavigationStack(path: $path)` whose
  `path` holds `BrowseRoute` values (`UI/BrowseRoute.swift`:
  `.playlist(provider:id:title:thumbnailURL:isAlbum:)`,
  `.artist(provider:id:title:thumbnailURL:)`, since pass 6
  `.localPlaylist(id:title:)` and `.smartPlaylist(id:title:)`, and since
  pass 8 `.recap`). A card tap
  appends a route;
  `ArtistDetailView` pushes albums and playlists further through the same
  path. Both stacks push the same pages through `BrowseDestinationView`
  (`UI/BrowseRoute.swift`), which switches on the route, builds
  `PlaylistDetailView`, `ArtistDetailView`, `LocalPlaylistDetailView`,
  `SmartPlaylistView` or `RecapView` and hides the system navigation
  bar on each, so Home and Library cannot drift apart. Only the Library
  appends the two playlist routes; Home's shelves never produce them. The
  stack lives inside
  the place's content area, so the masthead, tick ruler, mini player and
  bottom navigation stay in place while a detail page is open, and switching
  places resets the stack with the page. The system navigation bar is hidden
  on the root and on every destination
  (`.toolbar(.hidden, for: .navigationBar)`); each detail page draws
  `LithicDetailBar` (back chevron, running line, provider mark) as its own
  Lithic chrome and calls `dismiss()` to pop. Search results were tracks only
  until pass 7, so Search kept no stack of its own; pass 7 adds a third
  `NavigationStack` to Search for album, artist and playlist card results,
  using the same `path: [BrowseRoute]`, `BrowseDestinationView` and hidden bar
  pattern. Pass 9 adds a fourth `NavigationStack` inside the Computer place
  (`RemoteView`), whose path holds `RemoteRoute` values
  (`.playlist(id:title:thumbnail:isAlbum:)` and
  `.artist(id:title:thumbnail:)`); `RemoteRouteDestination` builds the remote
  playlist/album and artist pages and hides the system bar, and an artist
  page pushes further remote pages through the same path. Because the stack's
  container paints
  an opaque system background over RootView's sheet, the roots (`homeScroll`,
  `libraryScroll`, `searchScroll`) and every destination carry
  `.lithicPaperBackground()` (see
  "Paper background" above), so the ground and the window-aligned registration
  sheet show behind the transparent `ScrollView` on every page in the stack.
  The lyrics cover and the add-to-playlist cover are full-screen covers
  presented on top of their presenter (Now Playing presents both; the Library
  presents the picker), not stack pushes.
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

- **Home** (`HomeView.swift`, rewritten in pass 3): page head ("Ryotunes",
  "Now playing, shelves from SoundCloud and YouTube Music, and what lives on
  this iPhone.", spec strip `Songs`, `Queue`, `Sources` = local files plus the
  registered catalogue providers). The page lives in its own `NavigationStack`
  (see "Detail navigation" above). Sections are numbered over the whole page
  (`01 / NN` … `NN / NN`):
  - 01 "Now playing": the compact card (56 pt cover, title, artists, gold
    play/pause, 2 pt progress blade; or "Nothing playing yet" with an "Open
    library" line plaque).
  - Then one group per catalogue provider in the order SoundCloud, YouTube
    Music: a `LithicProviderMark` kicker with a trailing `lineWash` hairline,
    followed by the provider's shelves as `LithicBrowseShelf`s (each a
    `LithicSectionHead` with its ordinal + a horizontal card run) or by that
    provider's own state block. While loading: `LithicLoadSlab` "Loading
    SoundCloud" / "Fetching shelves from SoundCloud." (and the same for
    YouTube Music). On failure: `LithicErrorSlab` "Could not load SoundCloud"
    with `ProviderError.userMessage` (or "Could not reach SoundCloud. Check
    your connection and try again.") and a "Try again" plaque that reloads
    only that provider. A provider that answered with nothing shows "No
    shelves from SoundCloud right now." in a slab. One provider failing never
    hides the other's shelves.
  - When no provider is loading and none has shelves: `EmptyState` "Nothing to
    browse yet" / "SoundCloud and YouTube Music have no shelves to show right
    now. Your library still plays on this iPhone." with a quiet "Open library"
    plaque (provider error slabs stay above it so their retry is reachable).
  - Last section "On this iPhone": `Songs`, `Listening time`, `Kept on`
    ("This iPhone"), `Sources` ("Local files, SoundCloud, YouTube Music") and
    a quiet "Open library" plaque, then the colophon (`home`).
  - **Loading.** On first appearance `.task` calls `loadProviders`, which
    bumps a generation counter and starts an unstructured `Task { @MainActor in
    ... }` whose `runLoad` asks both providers concurrently with `async let`
    (`HomeView.fetchHome(providerID:registry:)`, `nonisolated`, returns a
    `HomeFetchOutcome`: loaded / failed / unavailable / cancelled). Outcomes
    are applied only when the task was not cancelled and its generation is
    still current. Shelves with no items are dropped; an empty loaded state
    reads as "No shelves from X right now." The load task is owned by `@State`
    so pushing a detail page (which cancels `.task`) does not cancel a
    provider still in flight; returning to Home keeps the cached shelves
    (`hasStartedLoad`). Pull to refresh (`.refreshable`) runs `reloadAll`,
    which bumps the generation and replaces both providers' results without
    flashing the loading slabs.
  - **Card taps.** `.song` resolves the track with `provider.track(id:)` in a
    `Task { @MainActor in ... }` and calls `env.playback.play(tracks:
    [track], startingAt: 0)`; while it resolves, that card's cover wears a
    working seal (`pendingSongID`, one song at a time) and other taps wait.
    Failure raises a Lithic dialog "Could not play “Title”" with the provider
    message. `.playlist` / `.album` push `PlaylistDetailView` (albums pass
    `isAlbum: true`); `.artist` pushes `ArtistDetailView`; `.station` raises
    an honest dialog ("Stations are not ready yet") because no provider
    serves stations yet. Routes are `BrowseRoute` values appended to `path`;
    `ArtistDetailView` receives an `onOpen` closure that routes its albums
    and playlists through the same `open(_:)`.
  - **Motion and accessibility.** Provider state changes animate on the quick
    curve unless `accessibilityReduceMotion` is on; page blocks keep the
    Reveal order (head 0, Now playing 1, empty state 2, facts 3); cards,
    load/error slabs and section heads carry the labels and hints described
    under "Browse parts" and "Detail parts".
  - **Pass 8 shelves and insights.** Home refreshes its history reads
    synchronously (`refreshInsights`) in `.task`, on pull to refresh and on
    `.onChange(of: path)` (returning from a pushed page or Recap):
    `recentUnique(since: now - 14 days, limit: 12)` (local snapshots filtered
    against the library), `listeningDays(days: 14)` and `listeningStats()`.
    - **Jump back in** (numbered after Now playing when the recent list is
      non-empty, hidden otherwise): a `LithicBrowseShelf` of `.song` cards
      built from the recent tracks (title, artist line, thumbnail, provider).
      Tapping a card goes through Home's song handler; local cards play the
      library copy directly (or raise "Could not play “Title”" when the file
      is gone), provider cards resolve `provider.track(id:)` and play.
    - **Picked for you** (numbered after Jump back in, or after Now playing
      when Jump back in is hidden; hidden when the ranking is empty):
      `PickedForYou.rank(items: pool, recentTracks: recentTracks,
      topArtists: listeningStats?.topArtists ?? [])` over the loaded visible
      shelves' items in display order. Recomputed on `.onChange(of:
      providerStates)` and after each history refresh, so it never ranks
      against stale shelves. Cards use the same `handle(_:)` as provider
      shelves (songs resolve and play, albums/playlists/artists push).
    - **Your listening** (always shown, numbered after the provider shelves
      and before "On this iPhone"): `LithicSectionHead` "Your listening" with
      its ordinal, then a `LithicSlab` holding the datasheet, the readings and
      a quiet "Whole week" plaque. The datasheet is `LithicFacts` with only
      the facts that are known (`Plays this week`, `Time listening`, `Top
      artist`, `Top song` as "Title, artists"); with no listening facts it is
      omitted. When the 14-day series has at least two days and any play, two
      readings are stacked full width: "Plays" (count in `section`, `sel`
      bars, proof "Last 14 days, most on <weekday, date>") and "Listening
      time" (total in `section`, `lapis` bars, proof "About <time> a day"),
      each with `LithicChartAxis` (first date, middle date, "Today") and one
      VoiceOver summary. With no plays in 14 days the slab shows the quiet
      line "Play something and your days draw here." instead. "Whole week"
      (line small plaque, `calendar`) pushes `.recap`. The section is
      included in `sectionTotal` from the first frame; its content waits for
      `hasLoadedInsights`.
    - Section numbering: Now playing is 1, Jump back in 2 when shown, Picked
      for you next when shown, provider shelves follow, then Your listening,
      then On this iPhone (`sectionTotal` is the last number). All marks
      recount as the personal shelves appear or vanish and as shelves load.
- **Recap** (`RecapView.swift`, new in pass 8, pushed from Home's "Whole
  week" plaque through `.recap`): a reading page over the paper with
  `LithicDetailBar(section: "Recap")` (no provider mark), then a
  `LithicPageHead` "Recap" / "Your week in music, counted on this machine."
  with the facts `Minutes`, `Plays`, `Songs`, `Artists` from
  `env.history.weekRecap()` (shown once loaded). Below five minutes of
  listening (`have == false`) the page shows `EmptyState` "Not enough of a
  week yet" / "Five minutes of listening makes a story. The ledger counts
  what you actually heard, here on this machine; nothing is uploaded." with
  the `sparkles` glyph. Otherwise the sections follow:
  - **The week's shape**: section head marked with the day range ("Jan 2 -
    Jan 8" from `firstDate`/`lastDate`), a gold small "Play my week" plaque
    when there are songs (`env.playback.play(tracks: week.songs.map(\.track),
    startingAt: 0)`, hint "Plays the songs you listened to this week"), and a
    slab with the week's minutes in `section` beside "minutes heard", the
    delta sentence in the desktop's words ("One play so far.", "The ledger
    began with this week.", "A new week: nothing counted before it.", "As
    much as last week.", "+N% than last week", "-N% than last week"), and
    seven `lapis` day bars with weekday initial ticks.
  - **Songs that stayed**: section head marked with the song count, a
    `LithicSlab(inset: 0)` of `RecapSongRow`s (ordinal or moving bars, 40 pt
    cover, title with a `sel` "New" badge on the lower corner when `new`,
    artists, listened time in mono over "N plays" in monoSm). Tapping plays
    the week's songs from that row; the current song wears the selection wash.
    Empty list: "No songs counted this week yet."
  - **Your hands were on**: section head marked with the artist count, rows
    of artist name over "<time> · N songs" (mono, right aligned). Empty list:
    "No artists counted this week yet."
  - **First heard this week**: section head marked with `newSongs`, rows of
    the songs flagged new (32 pt cover, title in `label` over artists).
    Tapping plays the new songs from that row. Empty: "No new songs this
    week."
  - **When you listened**: section head marked "mostly HH:00" when
    `peakHour >= 0` (set in capitals by `.textCase`), a slab with 24 `lapis`
    hour bars (ticks "00", "06", "12", "18") or, when `hours` is empty (under
    twenty minutes listened), the quiet line "Listen a little longer to see
    when you listened.".
  - **Footnote**: "Everything here was counted on this machine, from what the
    player actually heard. Nothing was uploaded." in `detail` `fg3`, then the
    `recap` colophon.
  - The page reads the ledger synchronously in `.task` (and on pull to
    refresh), shows no body until `hasLoaded` so the empty state never flashes,
    and keeps the Reveal order (head 0, sections 1-4). Its rows are private to
    `RecapView.swift`; no shared row component was added.
- **Library** (`LibraryView.swift`, provider sections and own stack in
  pass 4, YouTube Music added in the pass 5 follow-up, history and playlists
  in pass 6, downloads in pass 7): the page lives in its
  own `NavigationStack(path: $path)` like
  Home, with `.lithicPaperBackground()` on the scroll and
  `BrowseDestinationView` as the destination, so playlist, album, artist,
  device playlist and smart playlist cards push their pages inside the place.
  Page
  head ("Library", "Your music on this iPhone, downloads, your playlists and
  recent plays, and your likes on SoundCloud, TIDAL and YouTube Music.", spec strip
  `Songs` / `Time` counting local songs and `Playlists` counting device
  playlists) with an
  Import plaque (quiet while the library is empty so the empty state's CTA is
  the one gold; gold once there are tracks). Import opens
  `.fileImporter(allowedContentTypes: LocalScanner.supportedContentTypes, allowsMultipleSelection: true)`
  (every supported audio type plus `.folder`, so folders can be picked and are
  enumerated recursively); picked URLs go to `env.library.importURLs` in a `Task`; imported songs raise
  a placard, failures raise a Lithic dialog listing each file and reason;
  cancellation is ignored. While `env.library.isImporting` the header shows
  the lapis working seal and "Importing files", and the import buttons show
  the seal and are disabled.
  - **01 Local music.** Tracks render as `LithicTrackRow`s in a
    `LazyVStack` inside a slab: ordinal (or animated now-playing bars for the
    current track), 40 pt cover cut 6, title, artists, duration; the current
    row wears the selection wash. Tap plays
    `env.playback.play(tracks: tracks, startingAt: index)`. Context
    menu: Play, Play next, Add to queue, Add to playlist…, Delete. Add to
    playlist… sets `addTrack`, which presents `LithicAddToPlaylistPicker` as a
    full-screen cover with the Library's `env` and theme injected; on add the
    picker reports the title and RootView's overlay centre raises "Added to
    “Title”", and the cover's `onDismiss` reloads the local sections so card
    counts refresh. Delete asks in a Lithic
    confirm ("Delete “Title”?" / consequence / Cancel + danger Delete), then
    calls `env.library.delete(track)` and `env.playback.removeTracks(ids: [track.id])`
    so the song also leaves the queue, with a placard on success and an error
    dialog on failure; the local sections reload so a deleted song leaves
    "Recently played" at once. When there are no local tracks and no provider is
    signed in, the section shows the `EmptyState` "No local music yet" /
    "Add the audio files you keep on this iPhone. They are copied into
    Ryotunes and stay here, ready to play." with a gold "Import music"
    plaque. When a provider is signed in and the local library is still
    empty, the section shrinks to a compact slab note ("No local music yet"
    / "Files you import are copied into Ryotunes and stay on this iPhone,
    ready to play." with a line "Import music" plaque) so the provider's
    likes are not pushed below the fold.
  - **Downloads (pass 7).** Shown after "Local music" only while
    `env.downloads.items` is non-empty: a numbered section "Downloads" over a
    `LithicSlab(inset: 0)` of `DownloadedTrackRow`s (cover, title, artists and
    album, duration, file size and a jade download glyph) that play the
    downloaded list from the tapped row and offer "Remove download" in their
    context menu. Every `LithicTrackRow` context menu also gains the
    state-aware Download / Cancel download / Remove download action for
    downloadable tracks. Numbering counts the Downloads slot; details are
    under "Downloads (pass 7)" below.
  - **Recently played (pass 6).** Loaded synchronously on `.task`, on every
    change of `path` (so returning from a pushed page refreshes it), on
    `.onChange(of: tracks.count)`, on pull to refresh and after a delete:
    `env.history.recentUnique(since: now - 7 days, limit: 10)`, filtered to
    drop local snapshots whose file is no longer in `env.library.tracks`. When
    non-empty it is the numbered section "Recently played" holding a
    `LithicSlab(inset: 0)` of `LithicTrackRow`s (tap plays the recent list
    from that row; context menu Play / Play next / Add to queue, no Delete
    and no Add to playlist). When empty the whole section, head included, is
    hidden. Its number is `02 / NN` and everything after shifts by one.
  - **Playlists (pass 6).** Always present as a numbered section after
    Recently played (or after Local music when Recently played is hidden).
    Device playlists from `env.playlists.playlists()` come first when there
    are any, as `LibraryPlaylistCard`s in a `PlaylistCardShelf`; then a
    "Smart playlists" kicker (monoSm `fg3` capitals and a `lineWash` hairline)
    and the three smart cards from `SmartPlaylistCatalog.all` (On Repeat, "Top
    plays"; Recently Played, "Last 7 days"; Rediscover, "1 to 2 weeks ago");
    then a line "New playlist" plaque. The card is the browse card's 132 pt
    measure (180 pt at accessibility sizes) and press style, with a `field`
    tile carrying the quiet hatch and a glyph (`music.note.list`, `repeat`,
    `clock.arrow.circlepath`, `sparkles`), the same small `ground` kind tag
    on its lower corner ("Playlist" or "Smart"), the title in `row` over the
    subtitle in `detail` (the track count from `PlaylistCopy.trackCount` or
    the smart card line). Taps append `.localPlaylist(id:title:)` or
    `.smartPlaylist(id:title:)` to `path`. "New playlist" raises
    `LithicPromptDialogView` over the stack ("New playlist" / "Name the
    playlist. You can add songs from your library or Now Playing." /
    "Create"), drawn in an overlay ZStack with its own animation so the
    stack's push is untouched; Create calls `env.playlists.create(title:)`,
    reloads the local sections, raises "Created “Title”" and pushes the new
    playlist's page. A failure raises "Could not create the playlist" with
    the store's message. Both the playlists list and the recent list reload
    whenever `path` changes, so returning from a playlist page shows the
    current order and counts.
  - **Provider libraries (pass 4; YouTube Music added in the pass 5
    follow-up).** After playlists come the providers in
    `BrowseCopy.libraryProviders` order: SoundCloud, TIDAL then YouTube Music.
    Each group opens with a `LithicProviderMark` kicker and a `lineWash`
    hairline, like Home's provider blocks, and is one of:
    - Signed out (`env.soundCloudAuth.isSignedIn`,
      `env.tidalAuth.isSignedIn` or `env.youtubeAuth.isSignedIn` false): a
      compact slab with the quiet line "Sign in to SoundCloud in Settings to
      see your likes." (or TIDAL, or YouTube Music). No fake data and no
      request is made. TIDAL's likes line is the only TIDAL content until
      sign-in, and the YouTube Music line the only YouTube Music content.
    - Signed in and loading: `LithicLoadSlab` "Loading SoundCloud library" /
      "Fetching your likes and playlists from SoundCloud." (or TIDAL). YouTube
      Music reads liked songs plus three collections, so its line is "Fetching
      your liked songs, playlists and albums from YouTube Music."
    - Provider not registered: `LithicErrorSlab` "SoundCloud is not
      available" / "This iPhone has no SoundCloud source to ask. Your library
      still plays." (no retry).
    - Failed: `LithicErrorSlab` "Could not load your SoundCloud library" with
      `BrowseCopy.errorMessage(for:provider:)` and a "Try again" plaque that
      reloads only that provider (per-provider retry token, like Home).
    - Loaded: a numbered section "Liked on SoundCloud" (or TIDAL, or YouTube
      Music) holding a
      `LithicSlab(inset: 0)` of `LithicTrackRow`s (tap plays the liked tracks
      from that row, context menu Play / Play next / Add to queue, current
      track highlighted) or, when nothing is liked, a compact slab note
      "Nothing liked on SoundCloud yet." (with the second line "Songs,
      albums and playlists you like on SoundCloud show up here." when no
      shelves follow). Then one `LithicBrowseShelf` per non-empty list:
      "Playlists", "Albums", and "Artists" (TIDAL favorites include artists;
      SoundCloud's split playlists are albums; YouTube Music's library grids
      fill all three, with its liked songs in VLLM). Cards push
      `PlaylistDetailView` (albums with `isAlbum: true`) or
      `ArtistDetailView` through `open(_:)`, which appends the `BrowseRoute`
      to `path`; YouTube album ids (`MPRE…` / `OLAK…`) and `VL…` playlist ids
      go to `YouTubeProvider.playlist(id:)` unchanged, and artist ids (`UC…`)
      to `artist(id:)`.
    - Numbering runs over the whole page like Home: local music is 1,
      Recently played is 2 when it shows, Playlists follows (2 when
      Recently played is hidden), then
      each loaded provider's liked section and non-empty shelves
      (`01 / NN` … `NN / NN`; with all three providers loaded a page can reach
      `14 / 14`); signed-out, loading, failed and empty-provider
      groups add no numbered sections. Provider groups are not part of the
      page's Reveal (they arrive with the load), matching Home.
    - Loading: `.task` on the scroll calls `startLoadIfNeeded()`, which bumps
      `loadGeneration` and starts an unstructured `Task { @MainActor in ... }`
      (`loadTask`, owned by `@State`, so pushing a detail page does not
      cancel a provider still in flight). `runLoad` asks all three providers
      concurrently with `async let` on a `nonisolated static fetchLibrary`
      (`LibraryFetchOutcome`: loaded / failed / unavailable / signedOut /
      cancelled); outcomes apply only when the task was not cancelled and
      the generation is current. A `.signInRequired` answer (the account was
      rejected mid-call) lands as `.signedOut`, so the group shows the quiet
      sign-in line instead of an error. Returning from a pushed page keeps
      the cached snapshots (`hasStartedLoad`).
    - Pull to refresh: `.refreshable` calls `reloadAll()`, which reloads the
      local library from disk (with the existing "Could not refresh the
      library" dialog on failure) and then re-asks every signed-in provider
      without flashing the loading slabs. A refresh never hides the local
      section, and one provider failing never hides the others or the local
      library.
    - Motion and accessibility: provider state changes animate on the quick
      curve unless `accessibilityReduceMotion` is on; loading and error slabs
      combine their labels, shelves and rows keep the labels and hints
      described under "Browse parts" and "Track row", and every control keeps
      a 44 pt target.
- **Now Playing** (`NowPlayingView.swift`), full-screen cover: cover backdrop,
  351 pt artwork (capped at 440 in landscape) with plate registration ticks,
  title in `hero` with the like plaque beside it when the track's provider is
  signed in (see "Now Playing like toggle (pass 5)" below), artists, album,
  a row of small `line` plaques under the words ("Lyrics" with
  `quote.bubble`, "Add to playlist" with `text.badge.plus`, since pass 8
  "Start radio" for YouTube Music tracks, and since pass 7 the download
  control for the current track; see "Now Playing lyrics (pass 6)",
  "Add to playlist (pass 6)", "Downloads (pass 7)" and "Now Playing queue and
  radio (pass 8)" below), `SeekBar` (elapsed + remaining), transport
  (shuffle, previous, gold play/pause 64, next, repeat cycling off → all →
  one), hairline, stop-after-current chip, volume slider bound with
  `@Bindable`, then "Up next" with its "Reorder", "Save queue" and "Clear
  queue" plaques and every queue row numbered, the current row highlighted
  and animated bars, tap calls `playQueueEntry(at:)`, long press on a later
  row removes it via `removeFromQueue(at:)`. Close chevron in the top bar;
  empty state ("Nothing playing" / "Choose a track to see it here.") when
  `env.playback.current == nil`. Its placards and dialogs are drawn inside
  the cover (see the pass 5 subsection); since pass 8 it also draws the save
  queue prompt and presents the queue reorder cover. The top bar is a private
  `NowPlayingTopBar` reused by the lyrics cover and the queue reorder cover
  with their own running lines.
- **PlaylistDetailView** (`PlaylistDetailView.swift`, new in pass 3): a
  playlist or album page pushed inside Home's stack. Inputs: `providerID`,
  `playlistID`, `fallbackTitle`, `fallbackThumbnail` and `isAlbum` (default
  `false`, so albums opened from an artist shelf say "Album" and "This album
  is empty"). Layout: `LithicDetailBar` ("Ryotunes / Playlist" or "Album",
  provider mark, back chevron calling `dismiss()`), `LithicDetailHead` (cover,
  kicker, title in `hero`, subtitle from the page, facts `Tracks NN` and
  `Time` from the loaded page; before loading only the fallback cover and
  title are shown, no invented facts), then the body:
  - Loading: `LithicLoadSlab` "Loading playlist" / "Asking SoundCloud for the
    track list." (album/playlist word follows `isAlbum`).
  - Unavailable provider: `LithicErrorSlab` "SoundCloud is not available" /
    "This iPhone has no SoundCloud source to ask. Your library still plays."
    (no retry).
  - Failure: `LithicErrorSlab` "Could not load this playlist" with the
    provider message and a "Try again" plaque that bumps `reloadToken` so
    `.task(id:)` runs the load again.
  - Empty: `EmptyState` "This playlist is empty" / "There are no tracks in
    this playlist to play yet." (album wording when `isAlbum`).
  - Loaded: a gold "Play all" plaque (`env.playback.play(tracks:
    page.tracks, startingAt: 0)`, hint "Plays every track in this playlist
    from the start"), section head "Tracks" (`01 / 01`), and a `LithicSlab(inset:
    0)` of `LithicTrackRow`s (tap plays the page's tracks from that row;
    context menu Play / Play next / Add to queue; current track highlighted).
    Colophon `playlist` or `album`.
  - Loading uses `.task(id: reloadToken)`; a `Phase` enum (loading /
    loaded(PlaylistPage) / failed(String) / unavailable) drives the body and
    animates on the quick curve unless motion is reduced. Provider lookups go
    through `env.providers.provider(for: providerID)`; `provider.playlist(id:)`
    receives the BrowseItem id unchanged (SoundCloud system playlist ids are
    handled by the provider; YouTube `VL` normalization happens there too).
  - **YouTube Music actions (pass 8).** On a signed-in YouTube playlist
    (`!isAlbum`), each row whose `track.setVideoID` is present gets the
    context-menu "Remove from playlist" action; it calls
    `PlaylistEditor.removeFromPlaylist(playlistID:trackID:setVideoID:)` with
    the route's playlist id, raises "Removed “Title” from the playlist" and
    reloads the page silently (the loading slab is not flashed), or raises
    "Could not remove “Title”" with `ProviderActionCopy.message`. On a
    signed-in YouTube album (`isAlbum`), the action row beside "Play all"
    gains a small "Save album" (`heart`, `.line`) plaque that becomes "Saved"
    (`heart.fill`, `.on`) after saving; the initial saved state is read
    best-effort from `provider.library().albums` (normalizing a leading "VL"
    on both ids). Tapping toggles `AlbumSaver.setAlbumSaved(albumID:
    playlistID, saved:)` with a working seal while in flight, raising "Saved
    to library" or "Removed from your library" on success and "Could not save
    the album" / "Could not remove the album" on failure. The action row uses
    `ViewThatFits` so Play all and Save album fold to a column at large
    Dynamic Type sizes.
- **ArtistDetailView** (`ArtistDetailView.swift`, new in pass 3): an artist
  page pushed inside Home's stack. Inputs: `providerID`, `artistID`,
  `fallbackName`, `fallbackThumbnail`, `onOpen: (BrowseItem) -> Void`.
  Layout: `LithicDetailBar` ("Ryotunes / Artist"), `LithicDetailHead`
  (kicker "Artist", name in `hero`, facts `Top songs`, `Albums`, `Playlists`
  once loaded), then:
  - Loading: `LithicLoadSlab` "Loading artist" / "Asking YouTube Music for
    songs, albums and playlists."
  - Unavailable / failure: `LithicErrorSlab` as on the playlist page ("Could
    not load this artist" + "Try again").
  - Empty (no top tracks, albums or playlists): `EmptyState` "Nothing here
    yet" / "<Name> has no songs, albums or playlists on <provider> right
    now."
  - Loaded: a gold "Play top songs" plaque (`env.playback.play(tracks:
    page.topTracks, startingAt: 0)`), then the non-empty sections numbered
    over the sections present: "Top songs" (a `LithicSlab(inset: 0)` of
    `LithicTrackRow`s playing `topTracks` from the tapped row), "Albums" and
    "Playlists" (`LithicBrowseShelf` of `LithicBrowseCard`s whose taps call
    `onOpen(item)`; Home appends the resulting `BrowseRoute.playlist(...)` to
    its path, so an album opens `PlaylistDetailView(isAlbum: true)` and a
    playlist opens `PlaylistDetailView(isAlbum: false)`). Colophon `artist`.
  - `.task(id: reloadToken)`, the same `Phase` pattern and quick-curve
    animation as `PlaylistDetailView`.
- **LocalPlaylistDetailView** (`LocalPlaylistDetailView.swift`, new in pass 6):
  a device playlist page pushed inside Library's stack from a
  `.localPlaylist(id:title:)` route. Input: `playlistID`. The store is local
  SQLite, so there is no loading state: `.task` calls `reload()` (the playlist
  row from `env.playlists.playlists()` plus `env.playlists.tracks(in:)`) and
  the page shows blank paper for the first instant (`hasLoaded`) instead of
  flashing "not found". Layout:
  - `LithicDetailBar` ("Ryotunes / Playlist", local provider mark, back
    chevron calling `dismiss()`), `LithicDetailHead` (empty cover, kicker
    "Playlist", the title in `hero`, facts `Tracks NN` and `Time` from the
    loaded tracks).
  - Action row: a gold "Play all" plaque (`env.playback.play(tracks:
    tracks, startingAt: 0)`, hint "Plays every track in this playlist from
    the start") and a line small "Edit" plaque (`arrow.up.arrow.down`, hint
    "Lets you drag songs into a new order"), in a `ViewThatFits` that folds
    to a column when both do not fit; below them a quiet small "Rename"
    plaque (`pencil`) and a `dangerLine` small "Delete" plaque (`trash`).
    With no tracks, Play all and Edit are hidden and Rename/Delete remain.
  - Empty: `EmptyState` "This playlist is empty" / "Add songs from your
    library or Now Playing." with a quiet "Back to library" plaque
    (`chevron.left`, `dismiss()`).
  - Loaded: `LithicSectionHead` "Tracks" (`01 / 01`), then a
    `LithicSlab(inset: 0)` of `LithicTrackRow`s (tap plays the playlist from
    that row; context menu Play / Play next / Add to queue / Remove from
    playlist). Remove from playlist calls
    `env.playlists.remove(trackID:from:)` at once, reloads and raises
    "Removed “Title” from the playlist"; a failure reloads and raises "Could
    not remove “Title”". Colophon `playlist`.
  - Edit mode: "Edit" is refused with the placard "Add at least two songs to
    change their order" when there are fewer than two tracks; otherwise
    `editMode` becomes `.active` and the page swaps to a reorder layout:
    `LithicDetailBar`, the kicker "Edit order" over the title in `section`,
    an `on` small "Done" plaque (`checkmark`) at the trailing edge, the hint
    "Drag a song by its handle to move it. Each move is saved straight away.",
    and a `List` with `.listStyle(.plain)`, `.scrollContentBackground(.hidden)`
    and `.environment(\.editMode, $editMode)` so the paper shows through and
    the system draws its reorder grip. Rows are a private `ReorderTrackRow`
    with `LithicTrackRow`'s measurements (ordinal or now-playing bars, 40 pt
    cover, title over artists, duration, vein hairline) without the play
    button, inset to the page inset with clear backgrounds and hidden
    separators. `.onMove` calls `moveTracks(from:to:)`: the local array moves
    at once with `move(fromOffsets:toOffset:)` for the List's animation, and
    the store is called with the song's final zero-based position
    (`destination > from ? destination - 1 : destination`, because
    `PlaylistStore.reorder` takes a final index while `onMove` reports an
    insertion offset before removal). Each move is saved straight away;
    `reload()` then reads back what the store holds, and a failure reloads
    and raises "Could not reorder the playlist" with "The order was put back
    the way it was." "Done" sets `editMode` back to `.inactive` and returns
    to the read layout.
  - Rename: a quiet "Rename" plaque raises `LithicPromptDialogView` over the
    page ("Rename playlist" / "Give “Title” a new name." / "Playlist title" /
    "Save", prefilled with the current title); Save calls
    `env.playlists.rename(id:title:)` (skipped when the name is unchanged),
    reloads and raises "Renamed to “Title”"; a failure raises "Could not
    rename the playlist".
  - Delete: a Lithic confirm ("Delete “Title”?" / "The playlist is removed
    from this iPhone. The songs themselves stay in your library and in your
    other playlists." / Cancel + danger Delete) calls
    `env.playlists.delete(id:)`, raises "Deleted “Title”" and pops
    (`dismiss()`); a failure raises "Could not delete “Title”".
  - Missing: when the playlist is no longer in the store, `EmptyState`
    "Playlist not found" / "This playlist is no longer on this iPhone." with
    the quiet "Back to library" plaque.
  - The page reads RootView's `LithicOverlayCenter` for dialogs and
    placards; the rename prompt is drawn locally because the overlay centre
    only carries text dialogs and placards. The page reloads on `.task`
    (each appearance) and after every mutation.
- **SmartPlaylistView** (`SmartPlaylistView.swift`, new in pass 6): a smart
  playlist page pushed inside Library's stack from a
  `.smartPlaylist(id:title:)` route. Inputs: `smartID`, `title`.
  `SmartPlaylistCatalog` (same file) lists the three smart playlists in
  display order with their ids from `HistoryStore`: On Repeat (`topPlays`,
  30 days, "Top plays", `repeat`), Recently Played (`recentUnique`, 7 days,
  "Last 7 days", `clock.arrow.circlepath`) and Rediscover (latest play 7 to
  14 days ago, "1 to 2 weeks ago", `sparkles`); each carries a lead sentence
  and the honest empty line. `.task` reads
  `env.history.tracks(forSmartID:)` synchronously (nil or empty → empty).
  Layout: `LithicDetailBar` ("Ryotunes / Smart playlist", local provider
  mark, back chevron), `LithicDetailHead` (empty cover, kicker "Smart
  playlist", the title in `hero`, the lead as subtitle, facts `Songs NN` and
  `Time` once loaded), then a gold "Play all" plaque
  (`env.playback.play(tracks: tracks, startingAt: 0)`), `LithicSectionHead`
  "Songs" (`01 / 01`) and a `LithicSlab(inset: 0)` of `LithicTrackRow`s (tap
  plays the list from that row; context menu Play / Play next / Add to
  queue). Empty: `EmptyState` with the smart playlist's glyph, title
  "Nothing here yet" and its explanation (On Repeat: "Play songs for at
  least half their length and your most played ones show up here.";
  Recently Played: "Play a song for at least half its length and it will
  show up here."; Rediscover: "Songs you last played one to two weeks ago
  show up here."). No rename, delete, reorder or add affordance: the list is
  derived from play history. Colophon `smart playlist`.
- **Settings** (`SettingsView.swift`): page head ("Settings", "How Ryotunes
  plays, your equalizer, your SoundCloud, TIDAL and YouTube Music accounts,
  what it keeps on this iPhone, and which Ryotunes this is.", `Version`,
  `Songs`). Seven sections marked `01 / 07` … `07 / 07`: Playback 01 (Volume
  bound to `playback.volume` with live percentage), Equalizer 02 (the
  equalizer slab, see "Equalizer (pass 7)" below), SoundCloud 03 (the account
  slab below), TIDAL 04 (the device-code account slab below), YouTube Music 05
  (the account slab below), Library 06 (real song count, total time, the
  downloads summary from `env.downloads.items`, storage facts, note that
  imported files are copied into Ryotunes' folder and downloads kept for
  offline listening, and "Remove all downloads" while there are any), About 07
  (app, version from the bundle with 1.0.0 fallback, design, motto and gloss,
  colophon note). The Reveal order is head 0, Playback 1, Equalizer 2,
  SoundCloud 3, TIDAL 4, then YouTube Music, Library and About at 4 (the
  helper caps at the fifth block). No non-functional controls.
  - **SoundCloud account (pass 3).** `SettingsSoundCloudSection` is a slab
    that reads `env.soundCloudAuth`. Signed out: a row "Not signed in" with
    "Sign in to reach your likes and private playlists, with high quality
    streams. Guest listening works without an account." and a gold
    "Sign in to SoundCloud" plaque (each account slab keeps one gold action:
    Sign in to SoundCloud, Sign in to TIDAL, Open TIDAL while a code is
    waiting, or Sign in to YouTube Music; the rest of Settings stays quiet). While
    the sign-in sheet is up the plaque shows the working seal, is disabled
    and reads "Waiting for SoundCloud" (`@State isSigningIn`). The action is
    `Task { @MainActor in ... }`: `try await env.soundCloudAuth.signIn()`
    then `overlays.showPlacard("Signed in as <username>")` (or "Signed in to
    SoundCloud" when no name came back); `CancellationError` is silent (the
    sheet was simply closed); any other error raises a Lithic dialog "Could
    not sign in to SoundCloud" with `ProviderError.userMessage` or "Sign-in
    did not finish. Check your connection and try again.". Signed in: facts
    `Account` (the username, or "Signed in") and `Source` ("SoundCloud"), a
    hairline, "Likes and private playlists are read from this account. Sign
    out to listen as a guest." and a `dangerLine` small "Sign out" plaque
    calling `env.soundCloudAuth.signOut()` with the placard "Signed out of
    SoundCloud". No confirmation: signing back in is one tap.
  - **TIDAL account (pass 4).** `SettingsTidalSection` is a slab that reads
    `env.tidalAuth` and runs TIDAL's device-code flow in place.
    - Signed out and idle: a row "Not signed in" with "TIDAL has no guest
      catalogue. Sign in to browse, search and play from your TIDAL
      account." and a gold "Sign in to TIDAL" plaque (`person.crop.circle`).
      Tapping calls `Task { @MainActor in try await env.tidalAuth.startSignIn() }`;
      while that call runs the plaque shows the working seal, is disabled and
      reads "Starting sign-in…" (`@State isStarting`). A failure raises a
      Lithic dialog "Could not start TIDAL sign-in" with
      `ProviderError.userMessage` or "TIDAL did not answer. Check your
      connection and try again."; `CancellationError` is silent.
    - Signed out with `pendingCode != nil`: `TidalDeviceCodePanel` shows the
      heading "Finish signing in on TIDAL", the line "Enter this code on
      TIDAL to finish signing in.", and a field-filled cut-8 code plate
      ("Your code" in monoSm capitals over `code.userCode` in the `code` role,
      tracking 3, selectable, `minimumScaleFactor(0.6)`, VoiceOver label
      "Your TIDAL code: …"). Below it a lapis `WorkingSeal` with "Waiting for
      TIDAL…", a gold "Open TIDAL" plaque that opens
      `verificationURIComplete ?? verificationURI` through
      `UIApplication.shared.open` (http/https with a host only; a malformed
      link leaves the plaque disabled, a refused open raises "Could not open
      TIDAL" / "Open TIDAL on another device and enter the code shown
      here."), a quiet small "Cancel" plaque, and the caption "Keep this
      screen open until sign-in finishes." The "Open TIDAL" and "Cancel"
      plaques sit on their own rows so Dynamic Type never crowds them.
    - Polling: `pollForToken()` runs in a `@State pollTask: Task<Void, Never>?`
      started by `syncPolling(deviceCode:)`, which `.onChange(of:
      env.tidalAuth.pendingCode?.deviceCode, initial: true)` drives and which
      cancels any earlier task first, so a code change or a return to Settings
      never runs two polls. `.onDisappear` cancels the task; the controller's
      `pollForToken()` clears `pendingCode` and `isSigningIn` on every exit
      (success, error or cancellation), so leaving Settings ends the wait and
      returning shows the signed-out slab again (hence the caption "Keep this
      screen open until sign-in finishes."). Opening TIDAL in Safari
      backgrounds the app without leaving the page, so the poll pauses and
      resumes with the app. On success: placard "Signed in as <displayName>"
      (or "Signed in to TIDAL" without a name) and a selection haptic. On
      `CancellationError`: silent. On any other error: the task calls
      `env.tidalAuth.cancelSignIn()` (already cleared by the controller, kept
      as a guard) and raises a Lithic dialog "Could not sign in to TIDAL" with
      `ProviderError.userMessage` or "TIDAL did not finish signing in. Start
      again for a new code, or check your connection and try again." (the
      fallback also covers `TidalAuthError.codeExpired`, which is not a
      `ProviderError`). "Cancel" cancels the task first, then calls
      `env.tidalAuth.cancelSignIn()`, with a selection haptic.
    - Signed in: facts `Account` (`displayName`, or "Signed in"), `Country`
      (`env.tidalAuth.auth?.countryCode` uppercased, omitted when empty) and
      `Quality` ("HiRes Lossless" when the stored entitlement is `hires`,
      otherwise "Lossless", the same ceiling Go's `ceilingForEntitlement`
      uses), a hairline, "Likes, playlists and mixes are read from this
      account. Sign out to disconnect TIDAL on this iPhone." and a
      `dangerLine` small "Sign out" plaque calling `env.tidalAuth.signOut()`
      with the placard "Signed out of TIDAL". No confirmation: signing back
      in is one tap.
  - **YouTube Music account (pass 5 follow-up).** `SettingsYouTubeSection` is a
    slab that reads `env.youtubeAuth` and opens YouTube Music's own page in a
    sheet through `YouTubeAuthController.signIn()`.
    - Signed out: a row "Not signed in" with "Sign in to reach your liked
      music, playlists and albums on YouTube Music. Guest listening and search
      work without an account." and a gold "Sign in to YouTube Music" plaque
      (`person.crop.circle`). While the sheet is up the plaque shows the
      working seal, is disabled and reads "Waiting for YouTube Music…"
      (`@State isSigningIn`). The action is `Task { @MainActor in ... }`:
      `try await env.youtubeAuth.signIn()`, then the placard "Signed in as
      <displayName>" (or "Signed in to YouTube Music" when YouTube sent no
      name) and a selection haptic. `CancellationError` is silent (the sheet
      was closed or swiped away without finishing). Any other error raises a
      Lithic dialog "Could not sign in to YouTube Music":
      `ProviderError.http(403)` (YouTube's bot/network gate on the account
      proof) reads "Google blocked sign-in from this network (403). Try again
      later or on another network."; `ProviderError.offline` (the five-minute
      timeout) reads "Sign-in did not finish in time. Check your connection
      and try again. Google also blocks sign-in on some networks.";
      `ProviderError.unavailable` (no sheet could be presented) reads
      "Sign-in could not open its page. Close any open sheet and try again.";
      anything else uses `ProviderError.userMessage`, falling back to "Sign-in
      did not finish. Check your connection and try again.".
    - Signed in: facts `Account` (`displayName`, or "Signed in"), `Email` when
      `env.youtubeAuth.auth?.email` is non-empty and `Channel` when
      `env.youtubeAuth.auth?.channelID` is non-empty (the `UC…` id from the
      account menu; the stored session carries the id, not the handle), a
      hairline, "Likes, playlists and albums are read from this account. Sign
      out to browse YouTube Music as a guest." and a `dangerLine` small "Sign
      out" plaque calling `env.youtubeAuth.signOut()` with the placard "Signed
      out of YouTube Music". No confirmation: signing back in is one tap.
      `signOut()` clears the stored session and the `youtube_auth` key at once
      and deletes the YouTube/Google cookies in the background (the next
      `signIn()` awaits that cleanup before presenting the sheet).
- **Search** (`SearchView.swift`): the real search over the chosen source.
  Page head ("Search", "Find any song on <source> and play it here.", `Source
  <source>`), the source switch (below), the kind chip row for the source's
  supported kinds (pass 7), the enabled `LithicSearchField` ("Search
  <source>"), a debounced query, a results spec strip (`Results`, `Source`,
  `Query`) and either a `LazyVStack` slab of `LithicTrackRow`s that play the
  results as a queue or a slab of `LithicBrowseCard`s in an adaptive grid that
  push album, artist and playlist pages inside Search's own `NavigationStack`;
  both kinds page in more at the end. States, copy and behaviour are under
  "Search over SoundCloud (pass 2)", "Search source switch (pass 3)",
  "Search kind filters (pass 7)" and "Search recents, suggestions and links
  (pass 8)" below.
- **Radio** (`RadioView.swift`, real in pass 5): page head ("Radio", "Live
  stations from the Radio Browser directory.", facts `Stations NN` and
  `Source Radio Browser`), an enabled `LithicSearchField` ("Search stations"),
  a top-stations slab of station rows from `provider(.radio).home()`, and a
  search over the directory once the field holds two characters. Tapping a
  station resolves it to a track (top list) or uses the search result's track,
  then plays it. States, rows, copy and actions are under "Radio (pass 5)"
  below.

### Search over SoundCloud (pass 2)

Pass 2 built Search over a fixed SoundCloud source; pass 3 replaces the fixed
source with the chips described in "Search source switch (pass 3)" below.
Everything here still holds with the chosen source in place of SoundCloud
(prompts, labels, empty and error copy, and the strip's `Source` fact all name
the active provider).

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

### Search source switch (pass 3)

- **Chips.** Above the field, a row of two `LithicChip`s in
  `BrowseCopy.catalogProviders` order: "SoundCloud" and "YouTube Music". The
  chosen one wears the `sel` fill with `onSel` ink (the existing chip style);
  the other rests quiet in `fg2`. Each chip is 32 pt tall inside the token's
  44 pt hit target (`LithicMetrics.hitTarget`), carries `.isSelected` and an
  "On"/"Off" value for VoiceOver, and gives a selection haptic when chosen.
  The row sits 26 pt under the page head and the field 4 pt under the row.
- **State.** `@State private var providerID: ProviderID = .soundcloud`
  (kept simple; the persisted `provider` setting is not read or written by
  Search in this pass). `resultSource: ProviderID` remembers which provider
  produced the rows currently on screen, so the spec strip and its VoiceOver
  summary ("20 results from YouTube Music for …") stay truthful while a
  search on the other source is in flight.
- **Switching.** `selectProvider(_:)` ignores a tap on the active chip. With
  an empty field it cancels pending work, bumps the generation, clears
  results and returns to the invitation, which now speaks for the new source
  (page head lead and `Source` fact, field prompt and VoiceOver label "Search
  YouTube Music", `EmptyState` "Search YouTube Music" / "Type a song, artist
  or album to begin."). With a query typed it calls `beginSearch(trimmed,
  debounce: false)` at once: the old rows stay up under the "Searching
  YouTube Music" line until the new page lands, then strip, rows and states
  all name the new source. The generation check drops any late answer from
  the previous source, and pagination calls `provider(for: providerID)` with
  the same generation guard.
- **Copy per source.** `BrowseCopy.providerName` gives "SoundCloud" and
  "YouTube Music"; the idle invitation for YouTube Music reads "Type a song,
  artist or album to begin." (SoundCloud keeps "Type a song, artist or mix to
  begin."). Empty results: "Nothing on <source> matches. Try another
  spelling." Unavailable: "<source> is not available" / "Search has no
  <source> source to ask. Your library still plays on this iPhone." (the
  field is disabled and the page head drops its `Source` fact). Errors use
  `ProviderError.userMessage`, falling back to "Could not reach <source>.
  Check your connection and try again.". The paging footer, debounce, cancel
  and re-search behaviour are unchanged from pass 2.

### Search kind filters (pass 7)

- **Kind chips.** Directly under the source chips, a horizontal
  `ScrollView` holds one `LithicChip` per `provider.supportedSearchKinds` in
  the provider's own order: SoundCloud → Tracks, Playlists, Artists; YouTube
  Music → Tracks, Albums, Artists, Playlists; a provider with no answer or an
  unavailable source falls back to Tracks alone. The chosen kind wears the
  `sel` plane with `onSel` ink like the source chips; tapping another kind
  gives a selection haptic. The row scrolls on narrow screens and at large
  Dynamic Type sizes instead of wrapping, and each chip keeps its 44 pt hit
  target. The row is 4 pt under the source row and the search field 4 pt under
  it.
- **State.** `@State kind: SearchKind` and `resultKind: SearchKind` (the kind
  the settled results on screen answer, like `resultSource`). Results live in
  two arrays, `tracks: [Track]` and `items: [BrowseItem]`; `hasResults`,
  `resultCount` and the empty/footer copy read the result kind.
- **Switching source.** `selectProvider(_:)` resets `kind` to the new
  provider's first supported kind (`.tracks`), cancels pending tasks, bumps
  the generation, clears both result arrays and the paging token, and either
  returns to the invitation (empty field) or searches the current query at
  once for the new source and kind (`beginSearch(_:debounce:false,
  clearResults:true)`). Old rows or cards from the other source never sit
  under the new chips.
- **Switching kind.** `selectKind(_:)` ignores the active chip, cancels
  pending tasks, bumps the generation, clears results and paging, and searches
  the current query at once for the new kind; an empty field returns to the
  invitation. Clearing the query returns to idle as before.
- **Debounce and re-search.** Typing still debounces 300 ms and keeps the
  previous results on screen under the small "Searching <source>" line in the
  18 pt slot; the generation and trimmed-query guards drop late answers from
  older queries, kinds or sources. The keyboard's Search key and "Try again"
  still skip the debounce.
- **Track results.** `.tracks` renders the existing `LithicSlab(inset: 0)` of
  `LithicTrackRow`s: tap plays `tracks` as a queue from the tapped index, the
  current track wears the selection wash and animated bars, and the context
  menu offers Play / Play next / Add to queue plus the shared download action.
- **Card results.** `.albums`, `.artists` and `.playlists` render
  `LithicBrowseCard(item:fillsWidth:true)` inside a `LithicSlab` with an
  adaptive `LazyVGrid` (one flexible column track with minimum 132 pt and 13 pt
  spacing, so phones get two even columns and wider screens more; cards fill
  their column so there are no gaps). Tapping a card calls `open(_:)`, which
  builds `BrowseRoute(item:)` and appends it to Search's
  `NavigationStack(path: $path)`; `BrowseDestinationView(route:onOpen:)`
  pushes `PlaylistDetailView` (albums with `isAlbum: true`) or
  `ArtistDetailView`, and nested album/playlist cards from an artist page push
  further through the same path. The stack hides the system navigation bar on
  its root and destinations like Home's and Library's, and the search scroll
  carries `.lithicPaperBackground()` so the registration sheet shows through.
- **Paging.** Both kinds use the same last-item `.onAppear` trigger
  (`loadMoreIfNeeded()` → `searchMore(token)`), dedupe by id (`tracks` for
  tracks, `items` for cards), append, and stop on an empty page or the same
  token. The inline footer sits inside the slab: a hairline and a lapis seal
  with "Finding more songs" (tracks) or "Finding more albums" / "artists" /
  "playlists", or the error line with a quiet "Try again" plaque. The track
  slab keeps the 13 pt footer inset; the card slab's hairline runs to the slab
  inset.
- **Copy.** The spec strip's `Results` fact counts the active result list
  (tracks or items) and keeps the `Source` and `Query` facts. Empty results
  name the kind and source: "No albums for “query” on YouTube Music", "No
  tracks for “query” on SoundCloud", and the same pattern for playlists and
  artists, with "Nothing on <source> matches. Try another spelling." under it.
  Searching, failed ("Search did not finish" + retry plaque), unavailable and
  idle states keep the pass 2/3 wording with the current source.
- **Navigation lifecycle.** Search's `NavigationStack` owns the path, so
  switching places resets it with the view. `.onDisappear` on the stack (not
  the scroll) cancels in-flight tasks and bumps the generation when the place
  is left; a search cancelled by a cover reappearing resumes on `.onAppear`
  when `isSearching` is still true and no task is attached.

### Equalizer (pass 7)

- **Section.** Settings' second section, marked `02 / 07`, holds one
  `LithicSlab` (`SettingsEqualizerSection`): a `LithicSettingRow` "Equalizer"
  ("Five bands with ten presets.") with the `LithicToggleStyle` switch bound
  through `env.equalizer.setEnabled`; a vein hairline; the preset block; the
  five band sliders; the preamp readout with Reset; another hairline; and the
  caption "Equalizer applies to local files and progressive streams. HLS
  streams play flat on iOS 17." The toggle and every control write straight to
  `EqualizerController`, which persists and updates the live tap snapshot.
- **Presets.** A monoSm "Preset" label with the current preset name at the
  trailing edge ("Custom" when a manual edit cleared `settings.preset`), then
  a horizontal `ScrollView` of all ten `EqualizerSettings.builtInPresets` as
  `LithicChip`s ("Flat", "Bass boost", "Bass reducer", "Treble boost", "Vocal",
  "Loudness", "V-shape", "Acoustic", "Electronic", "Speech"). The chip is on
  when `settings.preset == preset.name`; tapping calls
  `env.equalizer.applyPreset(preset.name)` and gives a selection haptic.
- **Bands.** Five `EqualizerBandRow`s from `settings.bands.prefix(5)`: the
  frequency label from `band.frequency` ("60 Hz", "250 Hz", "1 kHz", "4 kHz",
  "12 kHz", or the preset's actual frequency such as "1.5 kHz" for Vocal) and
  the live gain readout ("+3 dB", "−3.5 dB", "0 dB") over a `LithicSlider`
  from -12 to +12 dB. Moves snap to 0.5 dB and call
  `env.equalizer.setBandGain(at: index, to:)`; the slider passes `step: 0.5`
  and `valueText:` the gain formatter so VoiceOver reads "+3 dB" instead of a
  percentage. The readout uses a typographic minus for negative gains.
- **Preamp and Reset.** "Preamp −6.0 dB" (one decimal, typographic minus,
  "+" for positive) from `settings.preamp`, with a `line` small "Reset"
  plaque (`arrow.counterclockwise`) that calls `env.equalizer.reset()` (back to
  the disabled Flat curve). A `ViewThatFits` folds the readout and Reset into
  a column at large Dynamic Type sizes.
- **Note on editing.** `applyPreset` keeps the enabled flag; a manual band
  edit clears `settings.preset`, so no chip stays lit and the preset label
  reads "Custom" until another preset is chosen. Reset selects "Flat" again
  and turns the switch off.

### Downloads (pass 7)

- **Library Downloads section.** Shown after "Local music" only while
  `env.downloads.items` is non-empty; hidden entirely (head included) when
  there are none. `LithicSectionHead` "Downloads" with its ordinal over a
  `LithicSlab(inset: 0)` of private `DownloadedTrackRow`s, newest first as the
  manager returns them. Each row copies `LithicTrackRow`'s measure (ordinal or
  moving bars, 40 pt cover cut 6, title over "artists · album", vein hairline)
  and adds a trailing column with the duration in mono over a 10 pt jade
  `arrow.down.circle.fill` glyph and the file size ("24.1 MB") in monoSm.
  Tapping a row plays `items.map(\.track)` as a queue from that index
  (`env.playback.play(tracks:startingAt:)`), the current track wears the
  selection wash, and VoiceOver reads title, artists, duration and size with
  "Now playing" / "Paused" as the value. The context menu offers Play, Play
  next, Add to queue and a destructive Remove download, which calls
  `env.downloads.remove(track.id)`, raises "Removed “Title” from downloads"
  on success, and raises a Lithic dialog "Could not remove “Title”" on
  failure.
- **Section numbering.** Local music is 1, Downloads 2 when it shows, Recently
  played next (2 or 3), Playlists follows, then each loaded provider's
  sections. `sectionTotal`, `downloadsNumber`, `recentlyPlayedNumber`,
  `playlistsNumber` and `sectionStart(for:)` all include the Downloads slot,
  so marks recount as downloads are added or removed.
- **Track row menus.** Every `LithicTrackRow` whose track passes
  `DownloadManager.isDownloadable` (not local, not radio, no
  `RYOTUNES_RADIO:` id) gains a download group in its context menu after Add
  to queue: "Download" (`arrow.down.circle`) for `.none` and `.failed` (a
  failed job retries through `enqueue`), "Cancel download" (`xmark.circle`) for
  `.queued` and `.downloading`, and a destructive "Remove download" (`trash`)
  for `.downloaded`. The state comes from `env.downloads.state(for: track.id)`,
  which is observable, so an open menu and the rows update as jobs progress.
  Local and radio tracks show no download item at all; the existing Play, Play
  next, Add to queue, Add to playlist…, Remove from playlist and Delete
  actions are unchanged.
- **Settings Library summary.** The Library slab's facts gain a "Downloads"
  row: `DownloadCopy.summary(count:bytes:)` gives "No downloads yet" or
  "3 tracks · 24.1 MB" (total `fileSize` of `env.downloads.items`). When there
  is at least one download a `dangerLine` small "Remove all downloads" plaque
  appears under the caption; it raises a Lithic confirm ("Remove all
  downloads?" / "The downloaded track is removed from this iPhone. They stay
  in your library and can be downloaded again." or the plural wording, Cancel
  + danger "Remove all"). Confirming calls `env.downloads.removeAll()`, raises
  the placard "Removed all downloads" and gives a selection haptic; a thrown
  error raises "Could not remove downloads" with the reason and "Try again.".
- **Now Playing download control.** `NowPlayingActionRow` gains a fourth
  item beside Lyrics and Add to playlist for the current track when
  `DownloadManager.isDownloadable(track)`; local and radio tracks show only
  the two existing plaques. Its state follows
  `env.downloads.state(for: track.id)`:
  - `.none`: a `line` small plaque "Download" with `arrow.down.circle`; tap
    calls `env.downloads.enqueue(track)` and gives a selection haptic.
  - `.queued`: a `line` small plaque with a goldInk `WorkingSeal` and
    "Queued"; tap calls `env.downloads.cancel(track.id)`. VoiceOver reads
    "Cancel download", value "Queued", hint "Cancels this download".
  - `.downloading(progress)`: the same plaque with the seal and the rounded
    percentage ("42%"); tap cancels. VoiceOver value "42% downloaded".
  - `.downloaded`: a disabled `line` small plaque "Downloaded" with
    `arrow.down.circle.fill`; non-destructive, VoiceOver value "Available
    offline".
  - `.failed(message)`: a "Retry" plaque (`arrow.clockwise`) that calls
    `enqueue` again, plus the failure message as a jasper `caption` under the
    action row (VoiceOver: "Download failed. <message>"). No new cover, alert
    or overlay is presented for it.
  The three controls stay on one line when they fit; `ViewThatFits` falls back
  to two rows (Lyrics + download, then Add to playlist) and then a column on
  narrow screens and at large Dynamic Type sizes. The seal holds still under
  reduced motion; every control keeps its 44 pt target. Lyrics and Add to
  playlist behave as before.

### Search recents, suggestions and links (pass 8)

- **Recent searches.** While the field is empty and the source is available,
  `SearchRecents.load(from: env.settings)` (up to 8) replaces the invitation
  with a "Recent searches" section: a custom ruled head (section title, vein
  hairline, a quiet small "Clear" plaque with `xmark` labelled "Clear recent
  searches") over a `LithicSlab(inset: 0)` of `RecentSearchRow`s. Each row
  has a `clock` glyph and the query in `row` (tapping runs the search again
  and moves it to the front) and a separate 44 pt `xmark` remove button
  ("Remove <query> from recent searches") that rewrites the stored array
  through `SearchRecents.key`. "Clear" calls `SearchRecents.clear(in:)`.
  With no recents the pass 2 invitation `EmptyState` stays. The list reloads
  on appear, when the query empties and after every change.
- **YouTube Music suggestions.** While typing with the source on YouTube
  Music, a 200 ms debounce asks `(provider as? any Suggesting)?.suggest(query)`
  (cancelled on every edit, a generation guard drops late answers and a
  query/provider check keeps suggestions truthful). The results are trimmed,
  deduped case-insensitively and capped at 6. They show only while a search
  is in flight (`isSearching`), as a "Suggestions" section with a count mark
  over `SuggestionRow`s (`magnifyingglass`, the words in `row`, an
  `arrow.up.left` at the far edge; 56 pt rows). Tapping one runs it as a
  search at once and records it in the recents. Suggestions are cleared when
  results land, on submit, on an empty query, on a link-looking query and on
  a source change to anything but YouTube Music. SoundCloud and other
  sources never ask for suggestions.
- **Pasted links.** On the keyboard's Search key (or "Try again"), the
  trimmed text is offered to `LinkParser.parseYouTube` and then
  `LinkParser.parseSpotify`:
  - `.playlist(id:rawID:watch:)` pushes
    `BrowseRoute.playlist(provider: .youtube, id: link.id, title: "Playlist",
    thumbnailURL: nil, isAlbum: false)` inside Search's stack (clearing the
    field and returning to idle behind it), except a watch link whose raw id
    starts with "RD" and not "RDCLAK", which falls through to a normal search
    as the desktop does.
  - `.track(videoID:)` shows a `LithicLoadSlab` "Opening link" / "Looking up
    this video on YouTube Music.", resolves `provider.track(id:)`, plays the
    track as a queue and clears the field; a failure shows the error slab
    "Could not open the link" with the provider message and "Try again".
  - `parseSpotify` `.item` shows the inline notice slab "Spotify isn't
    available on this iPhone." (`info.circle` in lapis). A clearly link-shaped
    input that neither parser accepts (a URL with `://`, a `spotify:` URI, or a
    YouTube/Spotify host) shows the parser's failure message in the same
    notice slab, preferring the Spotify message when the text is Spotify-shaped.
  - Plain text (both parsers answer `not-link`, and the text is not shaped
    like a URL) searches normally and is recorded with
    `SearchRecents.record(_:in:)` (which returns the updated list); this
    includes ordinary queries with a colon. While a link-looking string is
    merely typed or pasted, the debounced search is skipped and the notice
    reads "Tap Search to open this link." so a pasted URL never runs as words.
    Links are never recorded.
  - All existing provider/kind chips, paging, states, generation guards,
    `.lithicPaperBackground()` and Search's `NavigationStack` are unchanged.

### Now Playing queue and radio (pass 8)

- **Queue actions.** When the queue is non-empty, `NowPlayingQueueSection`
  draws a row under "Up next" with three small plaques: "Reorder" (`line`,
  `arrow.up.arrow.down`, VoiceOver "Reorder queue"), "Save queue" (`line`,
  `text.badge.plus`, VoiceOver "Save queue as playlist") and "Clear queue"
  (`dangerLine`, `trash`). `ViewThatFits` keeps them on one line when they
  fit, then two rows, then a column. "Clear queue" raises a Lithic confirm
  ("Clear queue?" / "Every song in the queue is removed and playback stops."
  / Cancel + danger "Clear queue"); confirming calls
  `env.playback.clearQueue()`, gives a selection haptic and raises the
  placard "Queue cleared" (the cover falls to its "Nothing playing" empty
  state once the current track clears).
- **Save queue as playlist.** "Save queue" raises `LithicPromptDialogView`
  over the cover ("Save queue as playlist" / "Name the playlist. Every song in
  the queue is saved in order." / placeholder "Playlist title" / "Save",
  initial text "Queue"). Confirming calls
  `QueuePlaylistSaver.save(tracks: queue.map(\.track), title: title,
  provider: env.providers.provider(for: .youtube), signedIn:
  env.youtubeAuth.isSignedIn, playlists: env.playlists)`. The placard reads
  "Saved “Title” on this iPhone" for a device playlist and "Saved “Title” to
  <destination>" for a YouTube Music playlist; a failure raises "Could not
  save the queue" with `ProviderActionCopy.message` (including
  `QueuePlaylistError.emptyQueue`'s "There is nothing in the queue to save."
  and `PlaylistEditError`'s copy). The prompt is drawn in Now Playing's own
  overlay ZStack (it sits outside RootView's overlay centre) with the same
  dialog animation and `.id(prompt.id)`.
- **Queue reorder cover.** "Reorder" presents `QueueReorderView` as a
  full-screen cover over Now Playing: paper and registration sheet,
  `NowPlayingTopBar` with running line "Queue", gloss 音楽 and close label
  "Close queue order", the kicker "Edit order" over "Up next" with an `on`
  small "Done" plaque, the hint "Drag a song by its handle to move it. The
  queue updates straight away.", and a transparent `List` in edit mode
  (`.listStyle(.plain)`, `.scrollContentBackground(.hidden)`,
  `.environment(\.editMode, $editMode)`) of `ReorderQueueRow`s (ordinal or
  moving bars, title over artists, duration, vein hairline). `.onMove`
  converts the insertion offset to the final index (`destination > from ?
  destination - 1 : destination`) and calls
  `env.playback.moveInQueue(from:to:)`; the local array moves at once and
  syncs from `env.playback.queue` if playback changes the queue meanwhile.
  With no rows it shows `EmptyState` "Nothing queued" / "Play something and
  the next tracks show here.".
- **Start radio.** For a YouTube Music track whose provider conforms to
  `RadioStarter` (`TrackRadioAction.canStart`), Now Playing's action row
  gains a `line` small "Start radio" plaque (`dot.radiowaves.left.and.right`,
  hint "Starts a radio station from this song"). The same check adds "Start
  radio" to every `LithicTrackRow` context menu after Add to queue. Tapping
  calls `RadioStarter.startRadio(trackID:)`; the Now Playing plaque shows a
  working seal while the request runs (other radio taps wait). A non-empty
  answer starts a new context queue (`env.playback.play(tracks:startingAt:)`)
  and raises "Radio started"; an empty answer raises "Could not start radio" /
  "YouTube Music did not return any tracks for “Title”."; a failure raises
  "Could not start radio" with `ProviderActionCopy.message`. The action row's
  `ViewThatFits` now folds Lyrics / Add to playlist / Start radio / Download
  into two rows and then a column.

### Karaoke lyrics (pass 8)

- **Word by word.** `NowPlayingLyricsView` prepares `LyricsKaraoke.prepare(
  lines:)` once when the lyrics land and keeps the `KaraokeLine`s by line
  index. `SyncedLyricsView` reads `lyrics_word_by_word` (absent means on) and
  passes the active line's `KaraokeLine` to `LyricLineButton`. The active line
  renders `KaraokeLineView` when the setting is on and the line has words:
  it reads `env.playback.position` itself (only the active line re-renders on
  each tick), wraps centred in `KaraokeFlowLayout` (a custom `Layout` that
  measures each word, breaks at the proposed width with `spaceBefore` word
  spacing, centres each line and places right-to-left when `KaraokeLine.rtl`
  is true) and draws each word as `KaraokeWordView`: unsung words in `fg2`,
  the sung portion in `sel` clipped from the left edge by
  `LyricsKaraoke.progress(word:positionMS:)`. With motion reduced a started
  word is highlighted in full instead of partially wiped. Inactive lines keep
  the existing `proof` text; with the setting off the active line is whole in
  `fg`. The existing blade, seek-on-tap, scroll-to-active, VoiceOver labels
  and current-line value are unchanged; the karaoke flow is hidden from
  VoiceOver because the button already reads the whole line.
- **Romanized captions.** When `LyricsLine.romanized` is non-nil and non-empty
  (the lyrics service only fills it when `lyrics_romanize` is on), a `caption`
  in `fg3` sits under the main line in both synced and plain lyrics. In synced
  lyrics it is part of the line button and included in the spoken label after
  a comma; in plain lyrics it sits under each `proof` line.

### YouTube Music playlist and album actions (pass 8)

- **Remove from playlist.** In `PlaylistDetailView`, a signed-in YouTube
  playlist (`providerID == .youtube`, `env.youtubeAuth.isSignedIn`,
  `!isAlbum`) whose provider conforms to `PlaylistEditor` passes
  `onRemoveFromPlaylist` to rows that carry a non-empty `track.setVideoID`.
  The action calls `removeFromPlaylist(playlistID:trackID:setVideoID:)` with
  the route's playlist id, guards against a second tap on the same row,
  raises "Removed “Title” from the playlist" and reloads the page silently
  (`provider.playlist(id:)` replaces the loaded phase without the loading
  slab); a failure raises "Could not remove “Title”" with
  `ProviderActionCopy.message(for:provider: .youtube)` (so
  `PlaylistEditError`'s localized copy shows). Rows without a `setVideoID`
  show no removal item.
- **Save album.** On a signed-in YouTube album page the action row beside
  "Play all" shows "Save album" (small `line` plaque, `heart`) or "Saved"
  (small `on` plaque, `heart.fill`) with a working seal while the call runs.
  The initial saved state comes best-effort from `provider.library().albums`,
  matching ids after stripping a leading "VL". Tapping calls
  `AlbumSaver.setAlbumSaved(albumID: playlistID, saved:)`, flips the state and
  raises "Saved to library" or "Removed from your library"; a failure keeps
  the previous state and raises "Could not save the album" / "Could not
  remove the album" with `ProviderActionCopy.message`. Signed-out and
  non-YouTube albums show no save plaque.
- **Track menus.** `LithicTrackRow` adds "Start radio" after Add to queue for
  YouTube Music tracks whose provider conforms to `RadioStarter`; all existing
  Play / Play next / Add to queue / download / Add to playlist / Remove from
  playlist / Delete items are unchanged. The start-radio menu action runs
  `TrackRadioAction.startFromMenu`, which plays the answer as a new context
  queue with the "Radio started" placard or explains the failure in a Lithic
  dialog. The Library's local rows, Search results, playlist pages, artist
  pages and smart playlists all inherit it where the track is from YouTube
  Music.
- **Add to playlist on YouTube Music.** `LithicAddToPlaylistPicker` is
  extended as described under "Playlist parts": device playlists always,
  YouTube Music account playlists when signed in with a YouTube track, and
  "New playlist…" creating on YouTube Music in that case and on the iPhone
  otherwise. The duplicate-track error is surfaced as "This track is already
  in the playlist." through `ProviderActionCopy`.

### Radio (pass 5)

Pass 5 makes the Radio place real over `RadioProvider` (radio-browser.info).
The page keeps `RadioView(onOpenLibrary:)` and lives directly in RootView's
content column, so it keeps relying on RootView's registration sheet (no
`NavigationStack`, no `lithicPaperBackground`).

- **Page head.** "Radio", lead "Live stations from the Radio Browser
  directory.", facts `Stations NN` and `Source Radio Browser` (dropped when no
  radio provider is registered, like Search drops `Source`). `Stations` counts
  the station rows on the page: the top list while the field is quiet, the
  results once a search has landed. The page blocks keep the Reveal order
  (head 0, field 1).
- **Field.** `LithicSearchField` bound to `@State query`, prompt and VoiceOver
  label "Search stations", `.submitLabel(.search)`, clear button; disabled
  when no radio provider is registered. The scroll uses
  `.scrollDismissesKeyboard(.immediately)`.
- **Search threshold and debounce.** The trimmed query is the measure. Fewer
  than two characters shows the top stations; one character shows the hint
  "Type one more character to search stations." in the reserved line under the
  field. At two or more characters the search runs: every change cancels the
  previous task, bumps a generation counter and starts a
  `Task { @MainActor in ... }` that sleeps 300 ms (skipped on the keyboard's
  Search key and on "Try again"), then calls
  `provider.search(trimmed, kind: .tracks, offset: 0, limit: 20)`. An answer is
  applied only when the task was not cancelled, its generation is current and
  the trimmed field still matches the query that was sent. Clearing the field
  cancels pending work and returns to the top stations. There is no pagination
  (radio-browser has no continuation token; `searchMore` is unsupported).
- **States (top list).** Loading: `LithicLoadSlab` "Loading stations" /
  "Asking Radio Browser for the most voted stations." Failure:
  `LithicErrorSlab` "Could not load stations" with
  `BrowseCopy.errorMessage(for:provider:.radio)` and a "Try again" plaque.
  Unavailable provider: `EmptyState` "Radio directory is not available" /
  "This iPhone has no radio source to ask. Your library still plays on this
  iPhone." with a quiet "Open library" plaque. Loaded with nothing:
  `EmptyState` "No stations right now" / "Radio Browser has no stations to
  show right now. Pull down to ask again, or open your library." with the same
  plaque.
- **States (search).** Nothing to keep on screen yet: `LithicLoadSlab`
  "Searching stations…" / "Looking for “query” in the Radio Browser
  directory." Earlier results stay put while the next query is debounced or in
  flight and a small lapis seal with "Searching stations…" appears in the
  reserved 18 pt line under the field. Empty results: `EmptyState` "No
  stations found for “query”" / "Nothing in the Radio Browser directory
  matches. Try another name or a shorter search." Failure: `LithicErrorSlab`
  "Could not search stations" with the provider message and a "Try again"
  plaque that repeats the query at once.
- **Station rows.** Both the top list and the search results are slabs of
  private `StationRow`s (the same shape as `LithicTrackRow`): ordinal in mono
  (or animated now-playing bars on the current station), a 44 pt favicon in an
  `ArtworkView` cut 6 (the Lithic empty cover stands in when a station has no
  favicon), the station name in `row` over its facts in `detail`, and a small
  `sel` "Live" chip at the far edge (a 5 pt `sel` cut square, "Live" in
  `monoSm` capitals, on the `container` wash with a faint `sel` hairline).
  Top-list subtitles come from the provider ("Canada · indie · AAC 192 kbps");
  search results read "Live Radio" from the track's artist line. The current
  station wears the selection wash and animated bars; the row that is
  resolving shows a `sel` working seal in place of the Live chip. Rows are 60 pt
  minimum with the full width tappable.
- **Top stations.** `home()` returns one shelf ("Top stations", 36 stations);
  each non-empty shelf becomes a numbered section (`LithicSectionHead` with
  `LithicOrdinal.mark(n, of: total)`, "01 / 01" for the single shelf) over a
  `LithicSlab(inset: 0)` of rows. Search results are one section, "Stations",
  marked `01 / 01`.
- **Playing.** A search result already is a `Track`: tapping it calls
  `env.playback.play(tracks: [track], startingAt: 0)` at once. A top-list row
  is a `BrowseItem`: tapping it sets `pendingStationID`, shows the seal on
  that row, calls `provider.track(id:)` in a `Task { @MainActor in ... }`, then
  plays the resolved track; other rows wait while one resolves. A failure
  raises a Lithic dialog "Could not play “Title”" with
  `BrowseCopy.errorMessage(for:provider:.radio)`.
- **Context menu.** Play, Play next and Add to queue on every station row.
  Search results queue at once (`playNext` / `addToQueue`) with a placard
  "Playing next “Title”" or "Added “Title” to the queue". Top-list rows resolve
  their track first (seal on the row, one at a time), then queue with the same
  placards; a failure raises "Could not queue “Title”" with the provider
  message.
- **Loading and refresh.** `.task` calls `startLoadIfNeeded()` once
  (`hasStartedLoad`), awaiting `nonisolated static fetchHome` and applying the
  outcome only when the generation is current. `.refreshable` awaits
  `refresh()`: it re-asks `home()` without flashing the loading slab, then
  repeats the active search (if the trimmed query is two characters or more)
  and awaits that too, so the spinner covers both. Retry from the error slab
  bumps the same generation.
- **Motion and accessibility.** State swaps and the searching line animate on
  the quick curve unless `accessibilityReduceMotion` is on; the seal and bars
  hold still under reduced motion. Rows carry "Name, Station, facts", the value
  "Now playing" / "Paused" / "Loading station" and the hint "Plays this station
  now"; the Live chip is decorative and read through the row label; controls
  keep 44 pt targets and text uses the Lithic roles with their Dynamic Type
  caps.

### Now Playing like toggle (pass 5)

The like plaque sits beside the title block (top trailing of `NowPlayingInfo`),
not in the top bar: the top bar keeps its close chevron, masthead line and
`P 07/07`, and the heart stays next to the track it rates. When the heart is
absent the title block is unchanged.

- **When it shows.** Only when the current track's provider keeps likes and
  that account is signed in: `.soundcloud` with `env.soundCloudAuth.isSignedIn`,
  `.tidal` with `env.tidalAuth.isSignedIn`, `.youtube` with
  `env.youtubeAuth.isSignedIn`. Local files, radio, Spotify and signed-out
  providers show no heart at all. The YouTube Music account is connected from
  Settings ("Sign in to YouTube Music", pass 5 follow-up); that one sign-in
  makes its likes, the Library sections and the heart reachable.
- **Look.** `LithicIconButtonStyle` at 44 pt with a 19 pt glyph: unliked is
  the quiet outline `heart` in `fg2`; liked is the solid `sel` plaque with an
  `onSel` `heart.fill` (the same on-state shuffle and repeat wear). The
  glyph crossfades on chisel over 200 ms unless motion is reduced. VoiceOver
  reads "Like" or "Unlike", with `.isSelected` when liked and the hint "Adds
  this track to your likes" / "Removes this track from your likes".
- **State.** `@State likeOverrides: [String: Bool]` keyed by track id; a
  value there wins over `track.rating == .liked`. This replaces seeding a
  liked-id set from the rating: providers often send `.none`, and a queued
  `Track` keeps a stale rating after an unlike, so an OR with
  `track.rating == .liked` could never be turned off. With the override, the
  first look at a track is `track.rating == .liked`, an unlike sticks when the
  track comes round again, and a failure restores the exact previous value
  (removing the override when there was none).
- **Tapping.** The tap toggles the override at once (selection haptic), adds
  the track id to `ratingTrackIDs` (the button is disabled and its heart is
  replaced by a 16 pt `WorkingSeal`, lapis on the quiet heart and `onSel` on the
  liked `sel` plane, dimmed to the disabled alpha), and
  runs `Task { @MainActor in try await provider.rate(trackID: track.id,
  rating: nextLiked ? .liked : .none) }` against
  `env.providers.provider(forTrack:)`. Success shows the placard "Liked" or
  "Removed from liked". Failure puts the previous override back and raises a
  Lithic dialog: "Could not like “Title”" or "Could not remove the like from
  “Title”" with `BrowseCopy.errorMessage(for:provider:)` (so a rejected session
  reads "Sign in to your account to do that." and the auth controller's
  rejection callback hides the heart on the next render). `CancellationError`
  is silent. A missing provider raises "Could not update the like".
- **Notices inside the cover.** RootView presents Now Playing as a
  full-screen cover above the shell and does not inject its overlay centre
  into it, so `NowPlayingView` owns a local `@State overlays =
  LithicOverlayCenter()` and draws `LithicPlacardView` (bottom, 8 pt above the
  safe area, 13 pt side inset) and `LithicDialogView` (centred, scrim over the
  whole cover) with RootView's paddings, transitions and animations. The
  shared `LithicOverlayCenter` class and overlay views are unchanged.
- **Untouched.** The cover backdrop, artwork, seek bar, transport, chip,
  volume, queue, empty state and close chevron behave exactly as before.

### Now Playing lyrics (pass 6)

- **Controls.** Two `line` small plaques sit under the title block in
  `NowPlayingInfo` (not in the top bar): "Lyrics" (`quote.bubble`) and "Add to
  playlist" (`text.badge.plus`), both in the `line` tier (goldInk ink and
  hairline) so they read
  as controls on the cover backdrop without competing with the gold
  play/pause. A `ViewThatFits(in: .horizontal)` keeps them on one row when
  they fit and folds them into a column at large Dynamic Type sizes. The like
  heart stays where pass 5 put it (beside the title). "Lyrics" sets
  `lyricsTrack`, which presents `NowPlayingLyricsView` as a full-screen cover
  over Now Playing with `env` and the theme injected.
- **Cover layout.** `NowPlayingLyricsView` draws the ground and
  `RegistrationSheet` (no cover backdrop: this is a reading page), the shared
  `NowPlayingTopBar` with the running line "Ryotunes / Lyrics", gloss 歌詞 and
  close label "Close lyrics" (it still reads `P 07/07`), then a header of the
  track title in `section` over the artists in `detail` with a vein hairline,
  then the lyrics area, then a footer caption. The cover follows
  `env.playback.current` and falls back to the track it was opened for, so a
  queue advance reloads it through `.task(id: track.id)`.
- **Loading.** `LyricsStatus`: a 22 pt lapis `WorkingSeal` over "Looking for
  lyrics…" (`row`, `fg`) and "Checking this iPhone, LRCLIB and lrc.red."
  (`detail`, `fg2`), centred in the area above the footer and combined for
  VoiceOver. The lyrics load from `await env.lyrics.lyrics(for: track)`; a
  result is stored in `@State` as `.loaded(Lyrics)` with its timed-line table
  precomputed, a nil answer becomes `.notFound`, and a cancelled task
  (track change or dismissal) applies nothing.
- **Synced lyrics.** `SyncedLyricsView` reads `env.playback.position` in its
  own body (so the parent header does not re-render on every tick), converts
  it to `Int((position * 1000).rounded(.down))`, and finds the active line by
  binary search over `[TimedLyricLine]` (the timed lines' `(index, timeMS)`
  pairs, built once when the lyrics land, sorted by time then line index).
  The active line is the last timed line at or before the position; nil
  before the first timed line. Lines sit in a centred `VStack` inside a
  `ScrollViewReader` + `ScrollView` with 160 pt of vertical padding so the
  first and last lines can reach the centre. Inactive lines are `proof` (15
  regular) in `fg2`; the active line is `section` (21 bold) in `fg` with a
  24 x 3 `sel` cut-3 blade beneath it (the tick ruler's marker motif); empty
  timed cues show a centred `music.note` glyph (`fg3`, `sel` and larger when
  active) so an instrumental break is visible and tappable. Timed lines are
  buttons (plain style) that call `env.playback.seek(to: Double(timeMS) /
  1000)` with a tap haptic; untimed lines are plain text. When the active
  index changes (and once on appearance, `initial: true`) the list scrolls the
  active line to the centre (`scrollTo(_:anchor: .center)`) over 240 ms
  OutCubic, or without animation under reduced motion, after one main-actor
  `Task.yield()` so the rows are registered. Scrolling fires on index change
  only, never on a timer, so it does not fight a thumb dragging the list
  between line changes; the next line change re-centres it. VoiceOver reads
  each line with the value "Current line" when active and the hint "Seeks to
  this line"; empty cues read "Musical break".
- **Unsynced lyrics.** `PlainLyricsView`: a `ScrollView` of the lines centred
  in `proof` `fg` (max 560 wide), blank lines kept as 13 pt gaps. The footer
  reads "Not synced · <source>" (the note in `caption` `fg3`, the source in
  `monoSm` `fg3`).
- **Instrumental and misses.** An instrumental answer shows `EmptyState`
  "Instrumental" / "This recording has no lyrics to show." (`music.mic`) and
  only the source in the footer. A miss shows `EmptyState` "No lyrics found
  for “Title”" / "Nothing matched in LRCLIB or lrc.red." (`quote.bubble`),
  with no footer. A synced flag with no timed lines falls back to the plain
  view and the "Not synced" footer.
- **Source caption.** The footer always names `Lyrics.source` as the service
  returns it ("LRCLIB", "lrc.red" or "Local file"), centred at the foot of
  the cover above the home indicator, combined into one VoiceOver element
  ("Lyrics from LRCLIB", "Not synced. Lyrics from lrc.red").

### Add to playlist (pass 6)

- **Where it starts.** Now Playing's "Add to playlist" plaque sets `addTrack`
  (any current track, local or provider) and the Library's local row context
  menu "Add to playlist…" sets the same state; both present
  `LithicAddToPlaylistPicker(track:)` as a `.fullScreenCover(item:)` with
  `env` and the theme injected (Now Playing nests the cover over its own
  cover; the Library presents it over its stack).
- **Picker.** Described under "Playlist parts" in section 2: a Lithic paper
  cover with close chevron ("Close add to playlist") and running line
  "Ryotunes / Add to playlist", the song slab, "Your playlists" with a count
  mark and one row per device playlist (title, `PlaylistCopy.trackCount`,
  quiet plus), and the "New playlist…" row. The picker reloads
  `env.playlists.playlists()` on appear; with no playlists the list is
  replaced by "No playlists yet. Create one and this song is added to it."
- **Adding.** A playlist row calls `env.playlists.add(track, to: id)` and
  reports the playlist's stored title to `onAdded`; the picker dismisses, and
  the presenter raises "Added to “Title”" through its overlay centre (Now
  Playing's local `overlays`, RootView's `overlays` for the Library). In the
  Library the cover's `onDismiss` also reloads the local sections so the
  playlist cards' track counts update.
- **New playlist.** "New playlist…" raises `LithicPromptDialogView` inside
  the picker ("New playlist" / "Name the playlist. “Title” is added to it." /
  placeholder "Playlist title" / "Create and add"); confirming calls
  `env.playlists.create(title:)` (the store trims and caps the name), then
  `env.playlists.add(track, to: created.id)`, then reports the stored title
  and dismisses. A create failure raises "Could not create the playlist"; an
  add failure after a successful create raises "Could not add “Title”" with
  "The playlist “Name” was created, but the song could not be added. …" and
  reloads the list. Errors are `LithicDialogView` overlays inside the cover.
- **What it does not do.** The picker does not mark playlists that already
  hold the song; the store's `INSERT OR IGNORE` dedupes, and the placard
  reports the add that was asked for. There is no "remove from playlist" in
  the picker; removal lives on the playlist page.

### Local playlists and smart playlists (pass 6)

- **Routes.** `BrowseRoute` gains `.localPlaylist(id:title:)` and
  `.smartPlaylist(id:title:)`; `BrowseDestinationView` builds
  `LocalPlaylistDetailView(playlistID:)` and
  `SmartPlaylistView(smartID:title:)` for them and hides the system
  navigation bar, like the provider pages. `BrowseRoute(item:)` is unchanged,
  so Home's shelves never produce these routes.
- **Cards.** The Library's playlist cards are private to `LibraryView.swift`
  (`PlaylistCardShelf`, `LibraryPlaylistCard`) and copy `LithicBrowseCard`'s
  measure, press style, kind tag and shelf bleed, with a hatched `field` tile
  and a glyph in place of cover art. Device cards carry the tag "Playlist"
  and `PlaylistCopy.trackCount`; smart cards carry "Smart" and a short line
  ("Top plays", "Last 7 days", "1 to 2 weeks ago").
- **Copy.** Device playlist counts: "No tracks yet", "1 track", "5 tracks".
  Smart empty states: title "Nothing here yet" with the per-list explanation
  in `SmartPlaylistCatalog`. Smart leads: "Your most played songs from the
  last 30 days." / "Songs you played in the last 7 days, newest first." /
  "Songs you last played one to two weeks ago, oldest first."
- **Refresh.** `LocalPlaylistDetailView` and `SmartPlaylistView` read their
  stores synchronously in `.task` on each appearance; the Library's local
  sections reload on `.task`, `.onChange(of: path)`, `.onChange(of:
  tracks.count)`, pull to refresh and after a delete or an add-to-playlist
  cover.

### Computer (pass 9)

The Computer place (`03 接続`) controls Ryotunes on a computer over the local
network. Audio stays on the computer; the iPhone sends commands and mirrors
the computer's state through `env.remote` (`RemoteController`).

- **Unpaired (`RemoteUnpairedView`)**: page head "Computer", lead "Control
  playback on your computer from this iPhone. Audio stays on the computer.",
  spec strip `State` (Searching / Connecting / Not connected / Pair again),
  and the exact instruction "Open Ryotunes on your computer, turn on Phone
  remote in Settings, then enter the code shown there."
  - "Saved computer" (shown only when a pairing is stored and the place is
    idle or searching): a slab with the computer's name, "Paired on this
    iPhone", "Reconnect" (accessibility "Reconnect to <name>", calls
    `connectSaved()`) and "Forget" (confirm dialog, then `forget()` and
    discovery restarts).
  - "On your network": discovered computers as 60 pt rows (desktop glyph,
    name, "Tap to pair", chevron); tapping opens the Lithic prompt
    "Pair with <name>" (placeholder "Pairing code", gold "Pair") and calls
    `pair(code:computer:)`. While searching with no results: `LithicLoadSlab`
    "Looking for computers" and "Search again"; `.ready`/`.idle` with none:
    slab "No computers found yet" and "Search again"; `.denied`:
    `LithicErrorSlab` "Local network access is off" with "Search again" and
    "Open Settings" (opens the app's settings page); `.failed`: error slab
    "Could not search your network". With results while still browsing, a
    lapis seal line "Still looking for computers".
  - "Pair with a code": a slab with "If your computer doesn't appear above,
    enter its network address and the pairing code.", fields Address
    ("192.168.1.20 or studio.local"), Port (default "8765", digits only,
    error "Port must be a number from 1 to 65535."), Pairing code
    ("XXXX-XXXX", auto-grouped and uppercased), and the gold "Pair and
    connect" plaque calling `connectManual(host:port:code:)`.
  - Connecting: `LithicLoadSlab` "Connecting to <name>" and "Cancel"
    (`disconnect()`). `.failed`: `LithicErrorSlab` "Could not connect" with
    "Try again" (repeats the saved reconnect or the last pairing attempt),
    and "Forget computer" when a pairing is saved. `.unauthorized`: error
    slab "Pairing was not accepted" with "Pair again" (restarts discovery)
    and the pairing sections below.
  - On appear the place reconnects to a saved pairing (`connectSaved()`) or
    starts Bonjour discovery; leaving the place stops discovery. The pairing
    prompt is drawn as a local overlay on `RemoteUnpairedView` (RootView's
    overlay centre cannot carry text prompts).
- **Connected (`RemoteDashboardView`)**: head "Computer", lead "Playing on
  <name>. Audio comes out of the computer.", facts `State Connected`, `Queue
  03`, `Volume 80%`; the trailing controls are a quiet refresh glyph (lapis
  working seal while `refreshSnapshot()` runs) and a quiet ellipsis menu
  (Refresh, Disconnect, Forget computer). Pull to refresh asks the computer
  for a new snapshot and Home feed.
  - 01 "Now playing": a slab with the cover (88 pt), provider mark, title,
    artists and album; `SeekBar` over `position`/`duration` (seeks through
    `seek(to:)`); the transport row (shuffle, previous, the one gold
    play/pause, next, repeat cycling off/all/one); a vein hairline; the
    stop-after chip ("Stop after this track" / "Keep playing after this
    track"); and the volume row (speaker glyph, 0–100 `LithicSlider` with 5%
    steps and a "NN percent" spoken value, tabular percentage; drags send
    `setVolume` 120 ms after the last change). With nothing loaded: "Nothing
    playing on <name>" and "Pick a song below and it plays on your computer."
  - 02 "Up next": "From <source>" when the queue names its source; "Reorder"
    and "Clear" plaques; rows show the ordinal or moving bars for the current
    entry, 40 pt cover, title over artists and duration, tap to
    `playQueueEntry(at:)`, long press a later row for "Remove from queue"
    (`removeFromQueue(at:)`). "Clear" is disabled unless the queue holds
    manually queued songs after the current one; confirming "Clear queued
    songs?" calls `clearUpcoming()` and says "Removes the songs you queued
    after the current one on <name>. Songs from the current playlist stay."
    "Reorder" opens a full-screen cover (a transparent `List` in edit mode
    whose rows carry `.onMove`, "Done" plaque, "Drag a song by its handle to
    move it. The queue updates straight away."); each move updates the list
    and calls `moveInQueue(from:to:)`, and a refusal puts the list back with
    a jasper line.
  - 03 "Search": `LithicSearchField` ("Search <name>"), kind chips Tracks,
    Albums, Artists, Playlists; typing debounces 300 ms, submitting and kind
    switches search at once through `search(_:kind:)`. Track results are
    `RemoteTrackRow`s (tap plays the results as a queue from that row; long
    press Play, Play next, Add to queue, Start radio). Album, artist and
    playlist results are browse cards in an adaptive 132 pt grid. Idle line
    "Type a song, album, artist or playlist to find it on <name>.",
    "Searching <name>" slab, "No <kind> for “<query>”" empty state, and
    "Search did not finish" error slab with retry.
  - 04+ Home shelves: `home()` loads the computer's Home feed; a
    `LithicProviderMark` kicker sits over `LithicBrowseShelf`s whose song
    cards play with `play(track:)` (busy seal on the card) and whose album,
    playlist and artist cards push `RemoteRoute` pages. While loading:
    "Loading Home"; failure: "Could not load Home" with retry; empty:
    "Nothing on <name>'s Home right now." with "Try again". A provider
    change event reloads the feed.
  - Last "Connection": facts Computer, Address (`host:port`, or "Found on
    your network" for Bonjour, "Local network" when unknown), State
    Connected; "Disconnect" (quiet, keeps the pairing) and "Forget computer"
    (danger line, confirms first).
- **Remote detail pages (`RemoteDetailViews.swift`)**: pushed inside the
  Computer place's own stack with `LithicDetailBar` and the paper background.
  Playlist/album pages load `playlist(id:)`/`album(id:)`, show
  `LithicDetailHead` with facts Tracks and Time, a gold "Play all" plaque
  (`playQueue(tracks:startIndex:0, sourceName:title)`), and `RemoteTrackRow`s
  that play from the tapped index. Album pages also offer "Save album" /
  "Saved" (heart, `setAlbumSaved(albumID:saved:)`) when the page is owned or
  editable or the id is a YouTube Music album (`MPRE`, `OLAK5uy_`, `VL`); the
  call is best-effort and the computer's error is shown if it cannot save.
  Artist pages load `artist(id:)`, show the listener line, facts Top songs /
  Albums / Playlists, "Play top songs" (`playQueue` of the top songs), top
  songs as rows, and each section as a `LithicBrowseShelf` whose cards play
  songs or push more remote pages. Loading, error with retry and empty states
  use the shared slabs and empty state.
- **Copy and feedback**: every action failure names what did not finish and
  shows `env.remote.lastError` in a Lithic dialog when still connected; small
  transport/volume failures use a placard; successes that add to the queue,
  start radio, remove a row, clear queued songs or save an album raise
  placards ("Playing next on <name>", "Added to the queue on <name>", "Radio
  started on <name>", "Removed from the queue", "Cleared queued songs",
  "Saved to library" / "Removed from your library"). Connection failures
  switch the place to the unpaired error slabs instead of raising a dialog.
- **Shared pieces**: `UI/RemoteSupport.swift` holds `RemoteCopy`,
  `RemoteCode`, `RemoteBrowseMap` (wire browse item to `BrowseItem` /
  `RemoteTrack` / `RemoteRoute`), `RemoteFeedback`, `RemoteActions`,
  `RemoteTextField`, `RemoteRefreshButton`, `RemoteVolumeSlider` and
  `RemoteTrackRow`. `RemoteRoute` is the Computer place's own route enum,
  separate from `BrowseRoute` because the remote pages read from
  `RemoteController`. `Design/` is unchanged: the place reuses the existing
  heads, slabs, chips, slider, seek bar, transport controls, browse
  cards/shelves, artwork view, prompt dialog, error/load slabs, empty state,
  overlays and paper.

### Share cards (pass 10)

A share card is a poster of one song, rendered as a PNG at the exact pixel
size of its shape and shared through the system sheet. Any screen can ask
for one through `env.shareCards.present(track)` (`ShareCardPresenter` in
`Core/Share/**`); `RootView` hosts the cover (`ShareCardSheet`) above every
place, and the model comes from `ShareCardBuilder` (feature split, title /
artist fallbacks, rarity from plays in the last 30 days, synced lyric line
and next line, serial `1...9999`).

- **Canvas (`UI/ShareCardCanvas.swift`)**: `ShareCardCanvas(model:artwork:
  size:)` draws one `ShareCardModel` at `format.pixelSize` (1080x1920 story,
  1080x1350 post, 1080x1080 square, 1600x900 wide) or at a scaled size of the
  same aspect for the sheet's preview. It is its own dark print: fixed Lithic
  dark-poster colours (warm white ink, deep ground, `sel` orange and the
  minerals), no Dynamic Type, and every measurement derived from the format's
  pixel size and safe insets (story 120/160/120/200, post 100/84/100/84,
  square 96/80/96/80, wide 110/96/110/96). Type follows Go's per-format scale
  (story 1, post .86, square .76, wide .8).
  - Ground: the cover filled, blurred and darkened under a deep tint and a
    vignette; with no cover, a seeded gradient from the Lithic minerals
    (`sel`, `lapis`, `jade`, `amber`). Light and dark grain specks sit over
    the whole card.
  - Holo card: a graded case filling the safe area. Its rim wears the
    rarity's finish (common graphite, rare silver, epic bronze, legendary
    gold, mythic obsidian with a fine gold line and a full-art cover face).
    Inside: title (hero, bold, two lines) and artists at the head; the cover
    in a cut panel (a hatched Lithic gradient with a note when missing);
    the song's signature row — clocks `TimeFormat.clock(position)` and
    `TimeFormat.clock(duration)` at the ends of 46 deterministic bars seeded
    from the title and artists (FNV-1a), lit up to the position fraction with
    a bright head; the serial and rarity line `"No. 0042 · Common"` in the
    rarity's accent; and the brand row `"Ryotunes"` + `"ryoku.dev"` with the
    cut mark. The wide shape sets the cover panel beside the words (title,
    artists, signature, serial, brand) like Go's aside.
  - Lyrics: the current lyric line huge (or the title when the lyric is
    plain, absent or instrumental) with a `sel`/rarity blade at its start,
    the next line smaller and fainter below, over the cover-colour ground.
    The foot holds the cover tile, title and artists, the signature row with
    clocks, and the brand row.
- **Sheet (`UI/ShareCardSheet.swift`)**: a full-screen Lithic cover on
  `ground` + `RegistrationSheet` with the top bar "Ryotunes / Share card" +
  gloss `共有` and the close chevron. The preview is the canvas itself scaled
  to fit the screen (max 360 x 460 pt, aspect kept), clipped to cut 8 with
  vein hairline and plate ticks; a slow sheen crosses the preview only (never
  the PNG) and is hidden with motion reduced.
  - Chips: "Look" (`01 / 02`) Holo card / Lyrics; "Shape" (`02 / 02`) Story
    / Post / Square / Wide with the format's hint caption ("Reels, TikTok,
    Shorts, Stories", "X, Instagram, Threads, Bluesky", "Discord, Telegram,
    WhatsApp", "X, Mastodon, YouTube posts"). The chips use `LithicChip`
    (sel when on) and wrap to two rows or a column when they cannot share a
    line. Switching style loads the synced lyrics once and caches them; the
    model rebuilds on style, format, lyrics or position change. Opening a
    track resets the choices, draws a fresh serial, reads
    `env.history.playCount(trackID:since:)` for the last 30 days and loads
    the cover through `ArtworkCache` (disk file or URLSession with the URL
    cache; nil falls back to the gradient).
  - Actions: "Share" (gold, `square.and.arrow.up`, busy seal while working)
    renders the canvas with `ImageRenderer` at `scale = 1` and proposed size
    = `format.pixelSize`, encodes PNG, writes it to a unique file in the
    temporary directory and opens `UIActivityViewController` through a
    `UIViewControllerRepresentable` sheet (Save Image, Copy, send). "Copy
    image" (quiet, `square.on.square`) renders the same PNG and sets
    `UIPasteboard.general.image`, then raises the placard "Copied the card.
    Paste it into a chat or a post." While rendering the preview is dimmed
    with a `WorkingSeal` and "Drawing the card", and both plaques are busy.
    A failed render or file write logs under source `share` and shows the
    Lithic dialog "Could not make the card" (or "Could not share the card")
    with what happened and "Try again."
  - Accessibility: preview labelled "Share card preview" with value "style,
    format, title by artists"; chips announce On/Off and selected; plaques
    carry hints; the busy overlay reads "Drawing the card".
- **Entry points**: Now Playing's action row adds the `line` small plaque
  "Share card" (`square.and.arrow.up`) for the current track, wrapping to
  two or three rows (then a column) with the other plaques; `LithicTrackRow`
  adds "Share card" to the long-press menu for any track. `RootView` presents
  `ShareCardSheet` with `.fullScreenCover(item: $shareCards.request)` and
  injects `env` and the theme. Because Now Playing is itself a full-screen
  cover, it hosts the same `.fullScreenCover(item: $shareCards.request)` while
  it is open (RootView's binding stays nil while `showNowPlaying` is true), so
  the plaque in Now Playing presents the poster above Now Playing rather than
  asking the root presenter to stack two covers.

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
  LithicTypography.swift    roles, Dynamic Type, LithicText, lithicType() (+ code role, pass 4)
  LithicMotion.swift        curves, durations, ready animations, haptics
  LithicShapes.swift        CutRect, registration sheet, tick ruler, blade, seal, bars, plate ticks
  LithicControls.swift      plaque/icon/row button styles, toggle, chip, slider (+ step/valueText, pass 7), search field
  LithicLayout.swift        page head, section head, slab, facts, setting row, empty state, colophon
  LithicOverlays.swift      overlay centre, dialog, placard
  ArtworkView.swift         artwork source/cache/view, empty cover, backdrop
  SeekBar.swift             TimeFormat, Track helpers, SeekBar
  TransportControls.swift   play/pause, toggle transport, step buttons
  LithicTrackRow.swift      slab track row shared by Library, Search, playlists and artists (+ add/remove from playlist actions, pass 6; download menu action, pass 7; Share card menu item, pass 10)
  LithicBrowse.swift        BrowseCopy, LithicOrdinal, provider mark, browse card (+ fillsWidth, pass 7) + style, browse shelf (pass 3; libraryProviders pass 4, YouTube Music added in the pass 5 follow-up)
  LithicDetail.swift        detail bar, detail head, loading slab, error slab (pass 3)
  LithicPlaylists.swift     PlaylistCopy, LithicPromptModel + LithicPromptDialogView, LithicAddToPlaylistPicker (pass 6; YouTube Music playlists + new-playlist rules pass 8)
  LithicDownloads.swift     DownloadCopy size and summary formatting (pass 7)
  LithicInsights.swift      InsightCopy, LithicBarChart, LithicChartAxis (pass 8)
  LithicPaper.swift         LithicPaperBackground + lithicPaperBackground() for pages inside a NavigationStack (pass 3)
ios/Ryotunes/UI/
  RootView.swift            LithicPlace (six places, including remote Computer 03), RootView (+ share-card cover host, pass 10), MastheadBar, LithicBottomBar
  HomeView.swift            HomeView (provider shelves, Jump back in, Picked for you, Your listening, NavigationStack), HomeNowPlayingCard
  BrowseRoute.swift         BrowseRoute (playlist/album, artist; localPlaylist + smartPlaylist pass 6; recap pass 8) + BrowseDestinationView shared by Home's, Search's and Library's stacks (pass 4, extended pass 6 and pass 8)
  PlaylistDetailView.swift  PlaylistDetailView (playlist and album pages; YouTube remove-from-playlist and Save album pass 8)
  ArtistDetailView.swift    ArtistDetailView (top songs, album and playlist shelves)
  RecapView.swift           RecapView, RecapSongRow, RecapArtistRow, RecapHeardRow (pass 8)
  PlaylistActions.swift     ProviderActionCopy, TrackRadioAction (pass 8)
  LocalPlaylistDetailView.swift  LocalPlaylistDetailView, ReorderTrackRow (device playlist page: play, reorder, rename, delete; pass 6)
  SmartPlaylistView.swift   SmartPlaylistInfo, SmartPlaylistCatalog, SmartPlaylistView (On Repeat / Recently Played / Rediscover; pass 6)
  LibraryView.swift         LibraryView (local music, Downloads, Recently played, Playlists, SoundCloud/TIDAL/YouTube Music sections, NavigationStack), PlaylistCardShelf, LibraryPlaylistCard, DownloadedTrackRow, import/delete flows
  NowPlayingView.swift      NowPlayingView and its private sections (like plaque pass 5; lyrics cover, synced/plain lyrics, action row pass 6; download control pass 7; queue actions/reorder cover, start radio, karaoke + romanized lyrics pass 8; Share card plaque and cover host pass 10)
  MiniPlayerBar.swift       MiniPlayerBar
  SettingsView.swift        SettingsView, SettingsPlaybackSection, SettingsEqualizerSection, EqualizerBandRow, EqualizerFormat, SettingsLibrarySection, SettingsSoundCloudSection, SettingsTidalSection, SettingsYouTubeSection, TidalDeviceCodePanel
  SearchView.swift          SearchView (source and kind chips, track rows and browse-card grid, recent searches, suggestions, link handling, NavigationStack), SearchSpecStrip, RecentSearchRow, SuggestionRow
  RadioView.swift           RadioView (top stations, station search, StationRow; pass 5)
  RemoteView.swift          RemoteView (Computer place root, NavigationStack over RemoteRoute, auto reconnect/discovery; pass 9)
  RemoteUnpairedView.swift  RemoteUnpairedView, RemoteComputerRow (Bonjour list, pairing prompt, manual form, saved reconnect, connecting/failed/unauthorized; pass 9)
  RemoteDashboardView.swift  RemoteDashboardView, RemoteNowPlayingSlab, RemoteQueueSection, RemoteQueueRow, RemoteQueueReorderView, RemoteReorderRow (connected dashboard, Now Playing, queue and reorder cover, connection slab; pass 9)
  RemoteBrowseView.swift    RemoteSearchSection (search field, kind chips, debounced search, track/card results; pass 9)
  RemoteDetailViews.swift   RemoteRouteDestination, RemotePlaylistDetailView, RemoteArtistDetailView (remote playlist/album/artist pages; pass 9)
  RemoteSupport.swift       RemoteCopy, RemoteCode, RemoteBrowseMap, RemoteRoute, RemoteFeedback, RemoteActions, RemoteTextField, RemoteRefreshButton, RemoteVolumeSlider, RemoteTrackRow (pass 9)
  ShareCardCanvas.swift     ShareCardCanvas, poster ground and grain, holo and lyrics posters, art panel, clocks, signature bars, brand row (pass 10)
  ShareCardSheet.swift      ShareCardSheet, preview and sheen, style/format chips, PNG render/share/copy, ShareCardTopBar, ShareActivityView (pass 10)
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

### Pass 3 risks (written without a compiler)

- **Parallel-lane APIs.** The pass 3 UI reads only the contract surface from
  `ios/ARCHITECTURE.md`: `env.soundCloudAuth.isSignedIn` / `.username` /
  `signIn()` / `signOut()`; `env.providers.provider(for:)` for `.soundcloud`
  and `.youtube`; `MusicProvider.home()`, `track(id:)`, `playlist(id:)`,
  `artist(id:)`; `Shelf`, `BrowseItem` (`thumbnailURL: URL?`),
  `PlaylistPage`, `ArtistPage`, `ProviderError.userMessage`. Any rename in
  `Core/Providers/**` or `AppEnvironment` must be mirrored in `BrowseCopy`,
  `HomeView`, the two detail pages and `SettingsSoundCloudSection`.
- **`NavigationStack` inside the place.** `HomeView` wraps its scroll in
  `NavigationStack(path: $path)` inside RootView's content column, with
  `.toolbar(.hidden, for: .navigationBar)` on the root and on both
  destinations. **Confirmed in CI (pass 3 screenshots):** the stack's container
  paints an opaque `systemBackground` (white in light mode) over RootView's
  `RegistrationSheet` across the whole content area, so the root and every
  destination now carry `.lithicPaperBackground()` (`Design/LithicPaper.swift`)
  behind their transparent `ScrollView`. That background draws the ground plus
  a registration sheet anchored to the window (its canvas origin is shifted by
  the page's `.global` frame origin and clipped to the page), so the grid
  continues seamlessly from the masthead sheet and stays fixed while the page
  slides during a push. Still to confirm in the simulator: (1) the grid lines
  up with RootView's sheet at the masthead boundary (if `.global` turned out
  not to be window coordinates, the canvas would restart at the page's top
  edge and show a phase jump); (2) the root's scroll offset and cached shelves
  survive a push and pop; (3) the shelf's negative-inset bleed still reaches
  the screen edges over the paper. Hiding the system bar also disables the
  edge swipe-back gesture in most iOS versions; the 44 pt `LithicDetailBar`
  chevron is the way back.
- **Home loading lifecycle.** `.task` on the root starts an unstructured
  `Task { @MainActor in ... }` (`loadTask`) instead of awaiting the fetch
  directly, so pushing a detail page (which cancels `.task`) does not cancel
  a provider still in flight. `runLoad` uses `async let` on a `nonisolated
  static` helper (`fetchHome`) so both `home()` calls overlap; a generation
  counter drops stale results (retry, pull to refresh, a second load).
  `retry(_:)` and `playSong(_:)` also start `Task { @MainActor in ... }`
  closures capturing `self`; in Swift 5 mode that is at most a concurrency
  warning, but check that `nonisolated` on the static helper is accepted
  under the project's concurrency settings.
- **Navigation path mutation from a pushed view.** `ArtistDetailView` pushes
  albums and playlists by calling its `onOpen` closure, which is HomeView's
  `open(_:)` appending to `path` (`@State` in the root). If a nested push
  misbehaves, switch the album/playlist cards to `NavigationLink(value:)` with
  the same `BrowseRoute`.
- **Horizontal shelf bleed.** `LithicBrowseShelf` gives its `ScrollView` a
  negative horizontal padding equal to `pageInset` and restores the inset on
  the card row so cards scroll to the screen edges while the first card lines
  up with the page head. Confirm the scroll view is not clipped by the parent
  VStack and that the trailing edge reaches the screen edge on device.
- **Card layout at Dynamic Type extremes.** Cards are 132 pt wide (180 pt at
  accessibility sizes), titles are capped at two lines and subtitles at one;
  `LithicDetailHead` stacks the cover above the title at accessibility sizes.
  Check that the kind tag on the cover does not collide with the working seal
  (it is hidden while busy) and that the 3-fact artist spec strip fits at
  `xLarge` (monoSm's cap).
- **SF Symbols added in pass 3.** `square.grid.2x2`, `square.stack`,
  `person.crop.circle`, `rectangle.portrait.and.arrow.right` and `person` are
  expected in iOS 17; a missing name renders an empty glyph rather than
  failing the build.
- **Song card resolution.** A song card calls `provider.track(id:)` before
  playing; `pendingSongID` allows one resolution at a time and shows the seal
  on that card. If a provider returns a track whose id differs from the
  `BrowseItem` id (it should not), the busy seal clears when the task ends
  regardless. Failures raise a Lithic dialog through the shared
  `LithicOverlayCenter`, which RootView draws above the whole shell.
- **Sign-in sheet and busy state.** `SoundCloudAuthController.signIn()`
  presents its own WKWebView sheet from the top-most view controller, so the
  Settings plaque's "Waiting for SoundCloud" seal is only visible in the
  moments before the sheet appears and after it closes. Cancellation is
  silent by design; `ProviderError.offline` (5 minute timeout) and other
  failures raise the Lithic dialog. Sign-out is immediate with a placard.

### Pass 4 risks (written without a compiler)

- **Parallel-lane APIs.** The pass 4 UI was written against the contract in
  `ios/ARCHITECTURE.md` and then checked against the landed tidal lane files
  (`Core/Providers/Tidal/TidalAuth.swift`, `AppEnvironment.swift`):
  `env.tidalAuth` (`isSignedIn`, `displayName`, `pendingCode`,
  `startSignIn()`, `pollForToken()`, `cancelSignIn()`, `signOut()`, and
  `auth?.countryCode` / `auth?.entitlement` through the
  `private(set) var auth: TidalAuth?`), `TidalDeviceCode` (`deviceCode`,
  `userCode`, `verificationURI`, `verificationURIComplete`),
  `env.providers.provider(for: .soundcloud / .tidal)` and `library()`,
  `LibrarySnapshot` (`likedTracks`, `playlists`, `albums`, `artists`) all
  match. The Country and Quality facts (`countryLabel`, `qualityLabel` in
  `SettingsTidalSection`) are the only reads of `auth`; if a later change
  hides `auth`, dropping those two rows and the two helpers is the fallback
  and the rest of the UI does not touch `TidalAuth`. The URL guard uses
  `verificationURIComplete ?? verificationURI` with its own trimming rather
  than `TidalDeviceCode.verificationLink`, so an empty complete URI still
  falls back to the plain page.
- **TIDAL device-code polling.** `SettingsTidalSection` owns a
  `@State pollTask: Task<Void, Never>?` and starts `pollForToken()` from
  `syncPolling(deviceCode:)`, driven by
  `.onChange(of: env.tidalAuth.pendingCode?.deviceCode, initial: true)`.
  `syncPolling` cancels the previous task before starting a new one, and
  `.onDisappear` cancels the task. Checked against the landed
  `TidalAuthController` (pass 4 tidal lane): `pollForToken()` requires
  `pendingCode != nil` and `isSigningIn`, and its `defer` clears both whenever
  the generation is unchanged, so leaving Settings ends the wait cleanly and
  there is no stale code to resume. Two things to confirm in the simulator:
  (1) `.onChange` with `initial: true` really fires for the `@Observable`
  `pendingCode` change and does not start a second poll (if it does, move the
  poll to `.task(id: env.tidalAuth.pendingCode?.deviceCode)`); (2) on success
  the controller sets `pendingCode = nil` before `pollForToken()` returns,
  which can run `syncPolling(nil)` and cancel `pollTask` before the success
  continuation resumes; the success path therefore checks `auth.isSignedIn`
  rather than `Task.isCancelled`, so the "Signed in as …" placard is not
  swallowed. On a non-cancellation error the task calls
  `auth.cancelSignIn()` before raising the dialog, so the slab returns to the
  signed-out state even if a future controller leaves `pendingCode` set.
  `TidalAuthError.codeExpired` is not a `ProviderError`, so the dialog's
  fallback copy is what an expired code shows.
- **Device-code plate.** The code uses the new `code` type role (30 pt
  semibold monospaced, tracking 3, capped at xxLarge) inside a `field` plate
  with `.textSelection(.enabled)` and `.minimumScaleFactor(0.6)`. Check on
  device that long codes (9+ characters, or accessibility sizes) stay on one
  line, that long-press selection works inside the vertical `ScrollView`,
  and that VoiceOver reads the plate with the "Your TIDAL code: …" label
  instead of spelling the raw string. `textSelection` does not change the
  hit target of anything else on the page.
- **Opening TIDAL.** "Open TIDAL" calls `UIApplication.shared.open` with
  `verificationURIComplete ?? verificationURI`, accepting only http(s) URLs
  with a host; the plaque is disabled when the link is malformed. The
  completion handler hops back with `Task { @MainActor in ... }` to raise
  "Could not open TIDAL" when iOS refuses the URL. `SettingsView.swift` now
  imports UIKit for `UIApplication`.
- **Library's `NavigationStack` and paper.** Library now wraps its scroll in
  `NavigationStack(path: $path)` with `.lithicPaperBackground()`,
  `.navigationDestination(for: BrowseRoute.self)` and
  `.toolbar(.hidden, for: .navigationBar)`, exactly like Home. Confirm in the
  simulator that (1) the registration sheet lines up with RootView's sheet at
  the masthead boundary and does not restart at the page top; (2) the local
  list's scroll offset and the provider snapshots survive a push and pop;
  (3) the shelf bleed still reaches the screen edges; (4) the file importer
  and pull to refresh still present from inside the stack; and (5) the 44 pt
  `LithicDetailBar` chevron is the way back, since hiding the bar disables
  edge swipe-back on most iOS versions. `BrowseDestinationView`
  (`UI/BrowseRoute.swift`) replaced Home's private `destination(for:)` with
  the same switch and the same `.toolbar(.hidden, for: .navigationBar)`, so
  Home's pushes are unchanged.
- **Library loading lifecycle.** `.task` calls `startLoadIfNeeded()`, which
  spawns an unstructured `Task { @MainActor in ... }` (`loadTask` in
  `@State`) so a push does not cancel a provider fetch; `runLoad` uses
  `async let` over two `nonisolated static fetchLibrary` calls, and
  `loadGeneration` plus per-provider `retryGenerations` drop stale outcomes
  (same pattern as Home). Pull to refresh awaits `runLoad` directly after
  `reloadLocal()`, so the refresh spinner covers both. Confirm that a second
  pull while a refresh is in flight does not interleave outcomes and that a
  provider throwing `.signInRequired` mid-call lands as `.signedOut` (quiet
  line) rather than a loading seal.
- **Provider library shapes.** SoundCloud's `library()` splits playlists into
  albums and playlists; TIDAL's returns playlists, albums and artists. The
  Library renders non-empty lists as "Playlists", "Albums" and "Artists"
  shelves in that order and always shows a numbered "Liked on <provider>"
  section when a signed-in provider loads (with "Nothing liked on <provider>
  yet." inside it when the liked list is empty). Album cards must carry
  `kind == .album` (so `BrowseRoute` sets `isAlbum: true`); if a provider
  returns an album in the playlists list, it opens as a playlist page. The
  section marks (`01 / NN` …) recount as each provider lands, like Home.
- **Library page head copy.** The lead named SoundCloud and TIDAL in pass 4
  ("Your music on this iPhone, and your likes on SoundCloud and TIDAL.") and
  now also names YouTube Music (pass 5 follow-up: "…on SoundCloud, TIDAL and
  YouTube Music."), while the `Songs` and `Time` facts still count local songs
  only; the local
  section is numbered first and titled "Local music" so the numbers stay
  honest. When local music is empty and a provider is signed in, the local
  section shrinks to a compact note with a line "Import music" plaque; the
  full `EmptyState` with the gold plaque stays for the no-local-music,
  no-signed-in-provider case.
- **SF Symbols added in pass 4.** `arrow.up.right.square` and `xmark` (for
  "Open TIDAL" and "Cancel") are expected in iOS 17; a missing name renders
  an empty glyph rather than failing the build. `person.crop.circle` and
  `rectangle.portrait.and.arrow.right` are the ones SoundCloud already uses.

### Pass 5 risks (written without a compiler)

- **Parallel-lane APIs.** The pass 5 UI was written against the contract in
  `ios/ARCHITECTURE.md` and then checked against the landed radio and
  YouTube-auth files (`Core/Providers/Radio/RadioProvider.swift`,
  `RadioModels.swift`, `YouTubeAuth.swift`, `App/AppEnvironment.swift`):
  `env.youtubeAuth.isSignedIn`, `env.providers.provider(for: .radio)`,
  `home()` (one "Top stations" shelf, empty array when there is nothing),
  `search(_:kind:.tracks,offset:limit:)` (tracks with `next == nil`),
  `track(id:)` (cache, then `/json/stations/byuuid/<uuid>`), `rate` throwing
  `.unsupported` for radio, `BrowseCopy.errorMessage(for:provider:)` and
  `ProviderError.userMessage` all match. Any rename in `Core/Providers/**` or
  `AppEnvironment` must be mirrored in `RadioView` and `NowPlayingView`.
- **Now Playing's own overlay centre.** RootView presents Now Playing in a
  `.fullScreenCover` that receives only `env` and the theme; its
  `LithicOverlayCenter` is not injected there and its dialog/placard are drawn
  in the shell underneath the cover. `NowPlayingView` therefore owns a local
  `@State overlays = LithicOverlayCenter()` and draws `LithicPlacardView` and
  `LithicDialogView` itself with the same transitions. Confirm in the simulator
  that (1) the placard sits above the home indicator and does not cover the
  queue row the reader is about to tap for long, (2) the dialog scrim covers
  the top bar and artwork, and (3) dismissing the cover clears both (they are
  local state, so they do not leak into RootView). If RootView later starts
  injecting its centre into the cover, this local one can be removed in favour
  of `@Environment(LithicOverlayCenter.self)` plus an overlay inside the cover.
- **Like state.** `likeOverrides` is keyed by track id and wins over
  `track.rating == .liked`; it is not seeded into a liked-id set on track
  change, because a queued `Track` keeps its old `rating` after an unlike and
  an OR with `track.rating == .liked` would make the heart impossible to turn
  off. Check in the simulator: (1) liking a track whose rating is `.none`
  fills the heart, shows "Liked", and the unlike path shows "Removed from
  liked"; (2) a track whose rating arrives `.liked` starts filled and can be
  unliked; (3) skipping tracks while a rate call is in flight leaves the other
  track's heart usable (`ratingTrackIDs` is per track); (4) a failed call
  restores the previous look exactly and raises the dialog. The rate calls run
  against `env.providers.provider(forTrack:)`; a 401/403 makes the provider
  call `onAuthRejected`, which clears the auth controller, so the heart
  disappears on the next render. YouTube's `.disliked` is not used here.
- **Like plaque placement.** The heart is the trailing item of the title
  `HStack` at 44 pt, aligned to the title's top edge; the title keeps
  `lineLimit(2)`. Check on device that the heart's optical centre sits well
  beside the first title line (it is 5 pt lower than the line's centre at the
  default size) and that long titles at accessibility sizes still read well
  beside it. The top bar was left as it was so its masthead line does not have
  to shrink.
- **Radio search lifecycle.** `beginSearch` mirrors SearchView's debounce and
  generation checks; `refresh()` runs the search inline (awaiting
  `fetchSearch`) instead of through `searchTask`, and bumps the same
  generation, so a refresh and an in-flight debounce cannot both apply. Check
  in the simulator that (1) typing a second character swaps the top list for
  the searching slab at once, (2) a third character keeps the old results
  under "Searching stations…" until the new page lands, (3) deleting back to
  one character restores the top list without a flash, and (4) pulling to
  refresh while results are showing updates both the count and the rows.
  `fetchSearch` and `deduped` are `nonisolated static` helpers so they can run
  off the main actor like Home's and Library's fetch helpers.
- **Radio rows and Dynamic Type.** `StationRow` allows two lines for the name
  and one for the facts, beside a trailing "Live" chip; the chip is a `sel`
  label on the `container` wash, the same `sel` ink the masthead and lit facts
  use. At accessibility sizes the chip widens (monoSm is capped at xLarge) and
  the name column narrows; check that long station names still wrap to two
  lines without pushing the chip off the row, and that the working seal in the
  chip's place does not make the row jump. The favicon is drawn with
  `ArtworkView` (`scaledToFill`), so a non-square favicon is centre-cropped;
  stations without one show the Lithic empty cover with its note glyph.
- **Radio actions.** Top-list rows resolve with `provider.track(id:)` one at a
  time (`pendingStationID`, seal in place of the Live chip) and ignore other
  taps meanwhile; search results play and queue immediately because the
  provider already returned `Track`s. `track(id:)` is answered from the
  provider's station cache for stations that just came from `home()` or
  `search()`, and falls back to `/json/stations/byuuid/<uuid>` when the cache
  has evicted them, so a tap can take a network round trip. Confirm the dialog
  "Could not play “Title”" / "Could not queue “Title”" and the placards
  "Playing next “Title”" / "Added “Title” to the queue" read well with long
  station names, and that queuing into an empty queue (the controller makes
  the station current, paused) still makes sense with the placard.
- **Current-station highlight.** Rows match `env.playback.current?.id` against
  the `RYOTUNES_RADIO:<uuid>` id, which is the same id for a `BrowseItem` and
  its `Track`, so a station stays highlighted when it is reached from the
  search list or the top list. A station that plays through `playNext` or
  `addToQueue` becomes current only when it is actually played, as in the rest
  of the app.
- **Radio placeholder copy is gone.** CI launches the app on Home and Search
  (`-uiPlace search`), not Radio; the old "No stations yet" strings no longer
  exist in `RadioView.swift`. Home's `.station` card dialog ("Stations are not
  ready yet") was left untouched because Home only asks SoundCloud, YouTube
  Music and TIDAL for shelves; no provider returns station items there.
- **SF Symbols added in pass 5.** `heart` and `heart.fill` (iOS 13+) are the
  only new names; `dot.radiowaves.left.and.right`, `magnifyingglass`,
  `music.note.list`, `exclamationmark.triangle` and the context-menu symbols
  are already used elsewhere. A missing name renders an empty glyph rather
  than failing the build.

### Pass 5 follow-up risks (Settings YouTube Music + Library YouTube Music)

- **`YouTubeAuthController` surface.** `SettingsYouTubeSection` reads
  `env.youtubeAuth.isSignedIn`, `.displayName`, `.auth?.email`,
  `.auth?.channelID` and calls `signIn()` / `signOut()` from
  `Core/Providers/YouTube/YouTubeAuth.swift` (`auth` is `private(set) var
  auth: YouTubeAuth?`, so the two optional facts read it the way
  `SettingsTidalSection` reads `env.tidalAuth.auth?.countryCode`). `signIn()`
  throws `CancellationError` (sheet cancelled or swiped away),
  `ProviderError.offline` (five-minute timeout), `ProviderError.http(403)`
  (the account-menu proof was blocked; the lane keeps the cookies and closes
  the sheet) or `ProviderError.unavailable` (no presenter); `signOut()` is
  synchronous and clears the cookies in the background. Any rename there must
  be mirrored in `SettingsYouTubeSection`.
- **Sign-in error copy.** The failure dialog deliberately does not use the
  provider's generic `userMessage` for the two YouTube-specific failures: a
  403 names Google's block ("Google blocked sign-in from this network (403).
  Try again later or on another network."), the timeout names the wait and
  mentions that Google also blocks some networks, and
  `ProviderError.unavailable` from `signIn()` (no sheet could be presented,
  not an unplayable track) gets its own line. Other provider errors keep
  `userMessage` and the generic fallback. The `.http(403)` case is harmless if
  the auth lane keeps the older behaviour (403 → adopt without details or a
  timeout). Check on device that the sheet opens over Settings, that
  Cancel/swipe ends with no dialog, and that a blocked or timed-out sign-in
  lands back on the signed-out slab with the dialog.
- **Account facts.** `Account` is `displayName` (`accountName ?? email`),
  `Email` and `Channel` appear only when the stored session carries them
  (YouTube's account menu may be unreachable during sign-in, in which case
  the session is adopted with no details and the slab shows just "Signed in").
  `Channel` shows the `UC…` browse id, which wraps in `LithicFacts`' value
  column; check it at accessibility sizes. `signOut()` flips the slab and the
  Library's YouTube Music group back to their signed-out lines on the next
  render; the background cookie clear does not block the placard.
- **Settings numbering.** Six sections now carry `01 / 06` … `06 / 06`
  (Playback, SoundCloud, TIDAL, YouTube Music, Library, About), and the page
  lead names all three accounts. The Reveal helper caps at index 4, so YouTube
  Music, Library and About share the last reveal step. The page got one slab
  taller; check the colophon still sits below the About slab and that the
  three signed-out account slabs each keep exactly one gold plaque.
- **Library's third provider.** `BrowseCopy.libraryProviders` is now
  `[.soundcloud, .tidal, .youtube]`; `LibraryView.isSignedIn(.youtube)` reads
  `env.youtubeAuth.isSignedIn`; `runLoad` has a third `async let` and applies
  all three outcomes behind the same generation guard. Signed-out YouTube
  Music shows the quiet "Sign in to YouTube Music in Settings to see your
  likes." line and makes no request; signed in, it loads VLLM liked songs and
  the playlists/albums/artists grids, and `.signInRequired` mid-call lands as
  `.signedOut` (quiet line) like the other providers. Section numbering counts
  only loaded providers, so a full page (local + three loaded providers, with
  TIDAL's and YouTube's artists shelves) can reach `12 / 12`; check the marks
  recount as each provider lands and that a failing YouTube grid shows its own
  error slab with "Try again" without hiding SoundCloud, TIDAL or local music.
- **YouTube library cards.** Playlist cards (`VL…`), album cards (`MPRE…` /
  `OLAK…`) and artist cards (`UC…`) push `PlaylistDetailView` /
  `ArtistDetailView` inside Library's stack through the same `BrowseRoute`;
  `YouTubeProvider.playlist(id:)` browses the id unchanged and `artist(id:)`
  browses the channel id. Verify in the simulator that YouTube liked rows play
  as a queue from the tapped row (the liked tracks come from VLLM and carry
  raw video ids as `Track.id`) and that the liked section's context menu
  (Play / Play next / Add to queue) works with the YouTube provider.
- **Pull to refresh and retry with three providers.** `reloadAll()` awaits
  all three `fetchLibrary` calls; `retry(provider)` still reloads only the
  failing provider. Confirm a pull while one provider is slow does not flash
  the loading slabs and that the third outcome is applied in the same
  generation as the other two (a stale generation drops all three).

### Pass 6 risks (written without a compiler)

- **Parallel-lane APIs.** The pass 6 UI was written against the contract in
  `ios/ARCHITECTURE.md` and then checked against the landed lane files:
  `Core/Store/HistoryStore.swift` (`onRepeatPlaylistID`,
  `recentlyPlayedPlaylistID`, `rediscoverPlaylistID`, `recentUnique(since:
  limit:)`, `tracks(forSmartID:now:)`), `Core/Store/PlaylistStore.swift`
  (`DevicePlaylist`, `playlists()`, `create(title:)`, `rename(id:title:)`,
  `delete(id:)`, `tracks(in:)`, `add(_:to:)`, `remove(trackID:from:)`,
  `reorder(id:from:to:)`), `Core/Lyrics/LyricsModels.swift` (`Lyrics`,
  `LyricsLine`, `LyricsWord`), `Core/Lyrics/LyricsService.swift`
  (`lyrics(for:) async -> Lyrics?`) and `App/AppEnvironment.swift`
  (`env.history`, `env.playlists`, `env.lyrics`). Any rename there must be
  mirrored in `NowPlayingView`, `LibraryView`, `LocalPlaylistDetailView`,
  `SmartPlaylistView`, `LithicPlaylists.swift` and `SmartPlaylistCatalog`.
  The lyrics lane already defines an internal `LyricsTiming` in
  `Core/Lyrics/LyricsMatcher.swift`; the Now Playing timing helper was renamed
  `LyricLineTiming` (private to `NowPlayingView.swift`) to keep the two apart.
- **Reorder semantics.** `PlaylistStore.reorder(id:from:to:)` takes the moved
  song's **final zero-based position** (it clamps `to` to `count - 1`, removes
  at `from` and inserts at that position). SwiftUI's `.onMove` hands over an
  **insertion offset in the list before removal** (`destination` is one past
  the final index when moving down). `LocalPlaylistDetailView.moveTracks`
  converts with `destination > from ? destination - 1 : destination` and
  updates the local array with `move(fromOffsets:toOffset:)` for the List
  animation, then reloads from the store. Verify in the simulator: (1) drag a
  row down one, to the middle and to the end, and up to the top, and confirm
  the persisted order matches what the list shows after leaving and reopening
  the playlist; (2) the optimistic move and the reload do not flash a jump;
  (3) a failed reorder puts the old order back and raises the dialog.
- **`.onMove` inside a `List` in edit mode.** Edit mode swaps the read layout
  for a `VStack` of header + transparent `List` (not a List nested in a
  ScrollView), with `.listStyle(.plain)`, `.scrollContentBackground(.hidden)`,
  `.environment(\.editMode, $editMode)` and `.onMove`. The page's
  `.lithicPaperBackground()` sits behind the VStack, so the List shows paper
  when its scroll background is hidden. Check in the simulator that (1) the
  system reorder grips appear on the trailing edge with the row inset at the
  page inset and do not cover the duration; (2) dragging works by the grip and
  the list animates; (3) "Done" returns to the read layout at the top of the
  page; (4) VoiceOver's reorder actions work in edit mode. If the List's
  grips clash with the row insets, set the trailing row inset to 0 and pad the
  row content itself. The `EditMode` environment is bound with
  `$editMode`; the List only exists while `editMode == .active`, so the two
  never disagree.
- **Lyrics timing and scrolling.** `LyricLineTiming.activeLineIndex` binary
  searches the sorted `[TimedLyricLine]` table built in `load`; the active
  index is recomputed in `SyncedLyricsView.body` from `env.playback.position`
  (four ticks a second), so only that child re-renders per tick and the
  search is O(log n). `scrollTo` runs on `onChange(of: activeIndex,
  initial: true)` after `await Task.yield()` inside a
  `Task { @MainActor in ... }`, with `withAnimation` over 240 ms OutCubic (no
  animation under reduced motion). Check in the simulator that (1) opening
  the cover mid-song scrolls straight to the current line; (2) the active
  line advances with playback and re-centres; (3) dragging the list is only
  re-centred on the next line change, not every tick; (4) tapping a line
  seeks playback and the active line moves there; (5) a synced result whose
  lines are all untimed falls back to the plain view with "Not synced". If
  the first `scrollTo` lands before the rows exist, increase the yield to a
  short `Task.sleep` or move the initial scroll into `.onAppear` of the line
  list.
- **Lyrics copy and states.** The loading line, "Not synced", the source
  caption ("LRCLIB", "lrc.red", "Local file"), the instrumental note and the
  miss ("No lyrics found for “Title”" / "Nothing matched in LRCLIB or
  lrc.red.") follow the pass 6 contract. A local track with a companion `.lrc`
  or `.txt` names "Local file" as its source; a local track with neither
  shows the miss line. A radio track always misses (the service returns nil
  for radio). Check long titles in the header (`lineLimit(2)`) and the miss
  title (the empty state title wraps).
- **Lyrics cover over Now Playing.** `NowPlayingView` presents the lyrics
  cover and the add-to-playlist picker as two `.fullScreenCover(item:)`
  modifiers on its own root, inside RootView's full-screen cover. Both
  receive `.environment(env)` and `.environment(\.lithicTheme, theme)`
  explicitly, like Now Playing itself. Confirm in the simulator that (1)
  nested full-screen covers present and dismiss cleanly on iOS 17; (2) the
  lyrics cover follows a queue advance (`.task(id: track.id)`); (3) the
  add-to-playlist picker's "Added to “Title”" placard is visible on Now
  Playing after the picker dismisses (it is drawn by Now Playing's local
  `overlays`, whose 5 s timer starts while the picker is still sliding away);
  (4) closing Now Playing while a cover is up does not leave the cover behind.
- **Add-to-playlist picker.** `LithicAddToPlaylistPicker` reads
  `env.playlists.playlists()` in `onAppear`, adds through `env.playlists.add`,
  creates through `env.playlists.create` and reports the stored (trimmed,
  capped) title through `onAdded`. Check in the simulator that (1) adding to
  an existing playlist dismisses, raises the placard and updates the Library
  card's count when the Library presented it (`onDismiss` reloads the local
  sections); (2) "New playlist…" raises the prompt over the picker, the field
  focuses and the keyboard rises, "Create and add" is disabled until the
  field has non-whitespace text, and confirming creates the playlist with the
  song in it; (3) an empty list shows the note and only "New playlist…";
  (4) the prompt's Cancel/scrim tap returns to the picker, not to the
  presenter. The picker is a full-screen cover, so it carries its own close
  bar and draws its error dialogs and prompt locally.
- **Text prompt keyboard.** `LithicPromptDialogView` is drawn as an overlay
  (in the Library over the NavigationStack, in `LocalPlaylistDetailView` over
  the page, in the picker over the cover). Its field focuses after a 250 ms
  sleep so the keyboard rises with the dialog. Check in the simulator at the
  smallest screen size that the dialog panel and its Cancel/confirm row stay
  above the keyboard (SwiftUI's keyboard avoidance shrinks the overlay's
  host; if the panel is covered, wrap the panel in a `ScrollView` or offset
  it up when focused). The prompt's `@State text` is seeded from
  `initialText`; call sites give the view `.id(model.id)` so a second prompt
  starts with fresh text. `textInputAutocapitalization(.words)` is used for
  playlist names.
- **Library sections and numbering.** Section order is Local music (1),
  Recently played (2, only when non-empty), Playlists (3 or 2), then the
  loaded providers. `sectionTotal` is `2 + (recent ? 1 : 0) + provider
  sections`; `sectionStart(for:)` starts providers at `3 + (recent ? 1 : 0)`.
  With all three providers loaded and a recent list the page reaches
  `14 / 14` (was `12 / 12`). The `Playlists` fact in the page head counts
  device playlists only (not the three smart lists). Check that the marks
  recount when Recently played appears/disappears (first play recorded, or a
  pull to refresh after a week) and that the `Playlists` fact updates after a
  create or delete.
- **Recently played freshness.** The list is a synchronous read on `.task`,
  `.onChange(of: path)`, `.onChange(of: tracks.count)`, pull to refresh and
  after a delete. It is not re-read while the Library stays on screen and a
  song crosses the play threshold (history records after half the song or
  30 s); switching to another place and back recreates the view and reloads,
  and returning from a pushed page reloads through `path`. Local snapshots
  whose file has since been deleted are filtered out; a deleted song can
  still appear inside a device playlist that holds a snapshot of it (the
  store keeps snapshots, as the Go store does) and playing it will fail with
  the playback layer's missing-file behaviour.
- **Library cards and shelf bleed.** `LibraryPlaylistCard` copies
  `LithicBrowseCard`'s measure (132/180), kind tag and press style with a
  hatched `field` tile and a glyph; `PlaylistCardShelf` copies
  `LithicBrowseShelf`'s negative-inset bleed. Check that the cards scroll to
  the screen edges, that the first card lines up with the page inset, that
  the two shelves (device then smart) read as one section with the "Smart
  playlists" kicker between them, and that long playlist titles wrap to two
  lines without pushing the subtitle off. The "New playlist" plaque sits
  under the shelves, not in the section head.
- **New playlist prompt placement.** The Library's prompt overlay is attached
  to the `NavigationStack`, so its scrim covers the content column (below the
  masthead, above the mini player and bottom navigation) rather than the whole
  window; RootView's overlay centre cannot carry a text prompt. The same is
  true of `LocalPlaylistDetailView`'s rename prompt. Check that the scrim
  reads as modal in both places and that confirming creates the playlist,
  shows "Created “Title”" and pushes its page in one motion.
- **SF Symbols added in pass 6.** `quote.bubble`, `text.badge.plus`,
  `music.mic`, `music.note`, `arrow.up.arrow.down`, `pencil`, `trash`,
  `checkmark`, `repeat`, `clock.arrow.circlepath` and `sparkles` are expected
  in iOS 17; a missing name renders an empty glyph rather than failing the
  build. `minus.circle`, `plus`, `chevron.down`, `chevron.left` and
  `play.fill` are already used elsewhere.
- **Untouched behaviour.** Now Playing's artwork, seek, transport, chip,
  volume, queue, like plaque and empty state, the Library's import/delete
  flows and provider sections, and Home's shelves and detail pages are
  unchanged apart from the additions above; the only edit to shared code
  outside the new files is `LithicTrackRow`'s two optional context-menu
  closures, `BrowseRoute`'s two new cases and `BrowseDestinationView`'s two
  new branches.

### Pass 7 risks (written without a compiler)

- **Parallel-lane APIs.** The pass 7 UI was written against the contract in
  `ios/ARCHITECTURE.md` and checked against the landed lane files:
  `Core/Providers/MusicProvider.swift` (`SearchPage.tracks/items/next`,
  `SearchKind`, `MusicProvider.supportedSearchKinds`),
  `Core/Audio/EqualizerModels.swift` (`EQBand`, `EqualizerPreset`,
  `EqualizerSettings`, `builtInPresets`), `Core/Audio/EqualizerController.swift`
  (`settings`, `setEnabled`, `applyPreset`, `setBandGain(at:to:)`, `setPreamp`,
  `reset`), `Core/Downloads/DownloadModels.swift` (`DownloadedTrack`,
  `DownloadState`), `Core/Downloads/DownloadManager.swift` (`items`,
  `state(for:)`, `enqueue`, `cancel`, `remove`, `removeAll`,
  `isDownloadable`) and `App/AppEnvironment.swift` (`env.equalizer`,
  `env.downloads`). Any rename there must be mirrored in `SearchView`,
  `SettingsView`, `LibraryView`, `NowPlayingView`, `LithicTrackRow` and
  `LithicDownloads`.
- **Search's NavigationStack.** Search now wraps its scroll in
  `NavigationStack(path: $path)` with `.lithicPaperBackground()` and the same
  `.navigationDestination(for: BrowseRoute.self)` → `BrowseDestinationView`
  pattern as Home and Library; RootView has no outer stack around Search, so
  there is no nesting. Confirm in the simulator that (1) the registration
  sheet lines up under the masthead and does not restart at the page top;
  (2) pushing an album, artist or playlist card hides the system bar and the
  `LithicDetailBar` chevron is the way back (edge swipe-back is likely off);
  (3) an artist page's nested album/playlist cards push further and pop back
  to the card grid with the query, kind and results intact; (4) switching
  places while on a pushed page resets the stack with the view; and (5) the
  search scroll offset survives a push/pop.
- **Search lifecycle across pushes and covers.** `.onDisappear` is attached to
  Search's `NavigationStack` rather than its scroll, so pushing a detail page
  does not cancel a search or paging request in flight. If a full-screen cover
  (Now Playing) does trigger the stack's `onDisappear`, the task is cancelled
  and `isSearching` is left true with `searchTask == nil`; `.onAppear` calls
  `resumeSearchIfNeeded()`, which restarts the request for the current query
  when that state is seen. Check in the simulator: (1) typing a query, opening
  a card result before the next page lands, and coming back keeps the results;
  (2) presenting Now Playing during a search and closing it does not leave the
  working seal spinning with nothing behind it; (3) leaving Search cancels a
  pending debounce so no late answer can mutate a destroyed view's state.
- **Kind chip row.** The row is a horizontal `ScrollView` of `LithicChip`s
  using `provider.supportedSearchKinds` in order, falling back to `[.tracks]`
  for an unavailable or answerless provider. Confirm on a 375 pt screen that
  YouTube Music's four chips (Tracks / Albums / Artists / Playlists) fit or
  scroll without clipping their 44 pt hit strips, that switching source resets
  the kind to Tracks and clears old rows/cards, and that switching kind clears
  results and shows the searching slab immediately (no stale rows under the
  new chip). The `resultKind`/`resultSource` pair drives the spec strip and the
  empty copy, so a late answer from the previous kind is dropped by the
  generation guard.
- **Card grid.** `cardColumns` is a single adaptive `GridItem` (minimum 132,
  spacing 13) inside a default-inset `LithicSlab`; `LithicBrowseCard(fillsWidth:
  true)` lets the card and its square cover fill the column. Check in the
  simulator that (1) two columns fit on 375 and 393 pt screens with no empty
  gap or overflow, (2) the kind tag and busy seal still sit inside the cover
  at the filled width, (3) long titles stay at two lines and subtitles at one,
  (4) the last card's `.onAppear` triggers `loadMoreIfNeeded()` once per page
  and the footer seal / error row appears inside the slab without pushing the
  grid off the inset, and (5) tapping a card pushes the right page (album cards
  pass `isAlbum: true` through `BrowseRoute`). If the adaptive grid misbehaves
  with the fixed-width card internals, the fallback is two flexible columns
  with the same `fillsWidth` card.
- **Equalizer bindings and sliders.** `SettingsEqualizerSection` reads
  `env.equalizer.settings` in its body and passes custom `Binding`s that call
  `setEnabled`, `applyPreset`, `setBandGain(at:to:)` and `reset`; the band
  sliders snap to 0.5 dB in the binding setter and use `LithicSlider`'s new
  `step: 0.5` and `valueText:` for VoiceOver. Confirm in the simulator that
  (1) dragging a band updates the readout and the persisted preset label
  ("Custom" after a manual edit, no chip lit), (2) tapping a preset moves the
  sliders, preamp readout and selected chip together while keeping the enabled
  switch, (3) Reset returns to Flat (switch off, all bands 0 dB, "Flat" chip
  lit), (4) VoiceOver adjustable actions step 0.5 dB and read "+3 dB", and
  (5) the preset chip ScrollView scrolls horizontally inside the slab at large
  Dynamic Type sizes. The toggle uses the existing `LithicToggleStyle` with
  `.labelsHidden()` plus an explicit "Equalizer" accessibility label; check
  VoiceOver reads "Equalizer, On/Off".
- **Downloads reactivity.** `DownloadManager` is `@Observable`; `states` and
  `items` are stored properties, so reading `env.downloads.state(for:)` in
  `LithicTrackRow`'s context menu and `NowPlayingActionRow`, and
  `env.downloads.items` in `LibraryView` and `SettingsLibrarySection`, tracks
  job progress and completion. Confirm in the simulator that (1) starting a
  download from Now Playing flips the plaque to "Queued" then a percentage
  then a disabled "Downloaded" without leaving the screen, (2) tapping the
  percentage cancels back to "Download", (3) a SoundCloud track fails with the
  HLS message shown as the caption under the action row and "Retry" is
  offered, (4) a downloaded track appears under Library → Downloads and in the
  Settings Library summary at once, and (5) removing the last download hides
  the Library Downloads section and the "Remove all downloads" plaque and
  recounts the section marks. If a future manager marks its state dictionary
  `@ObservationIgnored`, the row/action views would need to read `items` too or
  an explicit revision counter.
- **Download menu and remove errors.** `LithicTrackRow` now reads
  `@Environment(LithicOverlayCenter.self)` for the remove-download failure
  dialog; every existing caller (Library, Search, PlaylistDetailView,
  ArtistDetailView, LocalPlaylistDetailView, SmartPlaylistView) sits under
  RootView's injected overlay centre. If a new caller ever renders the row
  outside that environment, the lookup would trap, so either inject the
  centre or pass an error handler. `DownloadManager.remove` and `removeAll`
  throw file/store errors; both surfaces catch, raise "Could not remove …"
  with the localized reason and "Try again.", and never crash. Removing a
  downloaded track that is currently playing is not intercepted: the file is
  deleted and playback keeps its current item until the next load.
- **Now Playing action row width.** Three small plaques (Lyrics, Add to
  playlist, Download) fit on one line at default Dynamic Type on 393+ pt
  screens; `ViewThatFits` falls back to two rows (Lyrics + download, then Add
  to playlist) and then a column on 375 pt screens and at large sizes. Check
  on an iPhone SE-class width that no plaque label truncates ("Add to
  playlist" is the widest), that the failure caption wraps to two lines under
  the row without overlapping the seek bar, and that `.disabled(true)` on
  "Downloaded" still reads its label/value/hint in VoiceOver. No new
  `fullScreenCover(item:)` or alert was added to Now Playing; the failure
  message is an inline caption only.
- **Numbering.** Settings has seven fixed sections (`01 / 07` … `07 / 07`,
  Playback 01, Equalizer 02, SoundCloud 03, TIDAL 04, YouTube Music 05,
  Library 06, About 07). Library's `sectionTotal`, `downloadsNumber`,
  `recentlyPlayedNumber`, `playlistsNumber` and `sectionStart(for:)` all
  include the optional Downloads slot (2) before Recently played; with
  downloads, recent plays, all three providers loaded and all shelves the page
  can reach `15 / 15`. Check the marks recount when downloads are added or
  removed and when Recently played appears/disappears.
- **SF Symbols added in pass 7.** `arrow.down.circle`, `arrow.down.circle.fill`,
  `arrow.counterclockwise` and `xmark.circle` are expected in iOS 17;
  `trash`, `arrow.clockwise`, `xmark`, `play.fill`, `text.badge.plus`,
  `quote.bubble` and the queue symbols are already used elsewhere. A missing
  name renders an empty glyph rather than failing the build.
- **Untouched behaviour.** Search's debounce, cancellation, queue playback,
  current-track highlight and paging trigger; Now Playing's artwork, seek,
  transport, chip, volume, queue, like plaque, lyrics cover and add-to-playlist
  picker; Settings' account slabs and About; Library's local import/delete,
  Recently played, Playlists and provider sections; and Home's shelves and
  detail pages are unchanged apart from the pass 7 additions above. Shared
  code changed: `LithicSlider` (optional `step`/`valueText` with defaults),
  `LithicBrowseCard` (`fillsWidth` default false), `LithicTrackRow` (download
  menu action and overlay environment), plus the new `LithicDownloads.swift`.

### Pass 8 risks (written without a compiler)

- **Parallel-lane APIs.** The pass 8 UI was written against the contract in
  `ios/ARCHITECTURE.md`: `LinkParser.parseYouTube` / `parseSpotify` and
  `YouTubeLink` / `SpotifyLink` (`Core/Providers/Links.swift`),
  `SearchRecents.load` / `record` / `clear` and `SearchRecents.key`,
  `PickedForYou.rank(items:recentTracks:topArtists:now:)`,
  `HistoryStore.listeningDays(days:now:)` / `listeningStats(now:)` /
  `weekRecap(now:)` and the `Core/Models/Insights.swift` structs,
  `PlaybackController.clearQueue()` / `moveInQueue(from:to:)`,
  `QueuePlaylistSaver.save(tracks:title:provider:signedIn:playlists:)` and
  `QueuePlaylistError`, `PlaylistEditor` / `AlbumSaver` / `RadioStarter` /
  `Suggesting`, `PlaylistEditError`, `Track.setVideoID`,
  `LyricsKaraoke.prepare` / `progress`, `KaraokeLine` / `KaraokeWord` and
  `LyricsLine.romanized`. Any rename in those lanes must be mirrored in
  `SearchView`, `HomeView`, `RecapView`, `NowPlayingView`,
  `PlaylistDetailView`, `LithicPlaylists`, `LithicTrackRow` and
  `UI/PlaylistActions.swift`.
- **Recent searches and suggestions lifecycle.** `SearchView` records recents
  only on an explicit submit or a tapped recent/suggestion (typing does not
  spam the list). The per-row remove rewrites the JSON array through
  `SearchRecents.key` with `SettingsStore.set`; `SearchRecents.clear` clears
  all. Suggestions debounce at 200 ms, are cancelled on every edit and on
  source change, are gated by a generation counter and `trimmedQuery ==
  trimmed`, and show only while `isSearching` (so the old results under the
  searching line do not jump when suggestions arrive). Check in the simulator
  that (1) typing on YouTube shows up to six suggestions and tapping one
  searches and records it; (2) switching to SoundCloud clears them and makes
  no suggest call; (3) results landing clears them; (4) a suggestion arriving
  after the query changed is dropped.
- **Link handling.** A pasted link is not searched as words while debounced:
  `looksLikeLink` treats any non-`not-link` parser answer as a link and shows
  "Tap Search to open this link." until the Search key runs `handleSubmit`.
  `parseYouTube` is checked first, then `parseSpotify`; a Spotify URL's
  YouTube failure is `host` (not `not-link`), so the Spotify check happens
  before showing the YouTube failure, and a Spotify-specific non-host failure
  message is preferred. The `watch && rawID.hasPrefix("RD") &&
  !rawID.hasPrefix("RDCLAK")` fallback searches normally and is recorded.
  `.playlist` clears the field and returns Search to idle behind the pushed
  playlist page; `.track` shows the "Opening link" slab, plays on success and
  shows "Could not open the link" on failure. Check the "Try again" plaque
  after a failed track lookup re-parses the link (the field still holds it).
- **Home insights freshness and ranking.** History reads are synchronous on
  the main actor in `refreshInsights` (`.task`, pull to refresh,
  `.onChange(of: path)`), and `pickedItems` is state recomputed in
  `refreshInsights` and `.onChange(of: providerStates)` (not a computed
  property, so `PickedForYou.rank` does not run on every playback tick).
  `Jump back in` hides when there are no recent tracks; local recent
  snapshots are filtered against `env.library.tracks`, and tapping a local
  card plays the library copy directly because local files have no provider.
  Section marks include the optional personal shelves and "Your listening"
  in `sectionTotal`; check they recount when plays first appear, when the
  provider shelves land and when Jump back in/Picked for you vanish. Home's
  `.onChange(of: providerStates)` requires the state dictionary to be
  Equatable (it is: `ProviderHomeState` and `ProviderID` are). If the history
  lane changes `PickedForYou.rank`'s labels or defaults, mirror the call.
- **Recap page.** `RecapView` reads `env.history.weekRecap()` synchronously in
  `.task` and on pull to refresh; `hasLoaded` keeps the empty state from
  flashing before the read. With `have == false` only the empty state shows;
  with `have == true` all five sections stay visible and empty lists get
  honest lines ("No songs counted this week yet.", "No artists counted this
  week yet.", "No new songs this week.", "Listen a little longer to see when
  you listened."). `hours` is empty under twenty minutes even when `have` is
  true, so the last line matters. The "mostly HH:00" mark is typed lowercase
  and set in capitals by `LithicSectionHead`'s `.textCase`; the "New" badge
  uses `container` and a faint `sel` stroke. Day labels parse "yyyy-MM-dd"
  with the current calendar/timezone; check around midnight and in non-US
  locales that the weekday letters and "Today" align with the ledger's local
  days.
- **Queue reorder cover and prompt.** The reorder cover nests a third
  `.fullScreenCover` on Now Playing (alongside lyrics and add-to-playlist).
  Its `List` lives in edit mode from the start, with
  `.scrollContentBackground(.hidden)` over the paper, and `.onMove` converts
  the insertion offset to the final index before calling `moveInQueue`.
  Check in the simulator that (1) the grips appear at the trailing edge and
  do not cover the duration (the same risk as the Library's reorder list);
  (2) dragging updates the queue immediately and `rows` does not fight the
  `.onChange(of: env.playback.queue)` sync; (3) moving the current row keeps
  it current; (4) "Done" closes the cover and the queue underneath matches.
  The save prompt is drawn in Now Playing's local overlay ZStack with
  `LithicPromptDialogView`; check the keyboard does not cover the panel at the
  smallest screen size (same risk as the Library's prompt). "Clear queue"
  uses the local overlay centre; after confirming, the current track clears
  and Now Playing falls to its empty state while the placard is still drawn.
- **Karaoke flow layout.** `KaraokeFlowLayout` is a custom `Layout` written
  without a compiler: it measures each word with `.unspecified`, wraps using
  `wordSpacing` for `spaceBefore` words, centres each line, places RTL lines
  from the right and proposes each word its measured size. The active line's
  karaoke view reads `env.playback.position` itself so only that child
  re-renders on each tick; `LyricsKaraoke.progress` returns 0 before a word's
  start and 1 after its end. Under reduced motion a word with progress > 0 is
  fully highlighted (no partial wipe). Check in the simulator that (1) Latin
  lines wrap centred with spaces and no leading space at a wrapped line;
  (2) CJK lines run tight and wrap per word without gaps; (3) an RTL line
  reads right-to-left and stays centred; (4) the clipped `sel` overlay lines
  up with the base text at every Dynamic Type size (both texts use
  `.lithicType(.section)`); (5) switching "Word by word" off in Settings and
  reopening lyrics shows the whole active line in `fg`. `LyricsKaraoke.prepare`
  is called on every lyrics load; if its `KaraokeLine` fields or
  `LyricsKaraoke.progress` labels differ, `KaraokeLineView` is the only place
  to update.
- **Playlist and album writes.** Remove-from-playlist is offered only when
  `track.setVideoID` is non-empty; tracks parsed without it show no item.
  `PlaylistEditor.removeFromPlaylist` receives the route's `playlistID`
  (the provider strips a leading "VL"); a success reloads silently and a
  failure keeps the row and raises the dialog. The save-album initial state
  compares ids after stripping a leading "VL"; `provider.library()` can be
  slow, so it runs in its own task after the page loads and a failure leaves
  the plaque unsaved. Check that a signed-out YouTube page shows neither the
  remove item nor the save plaque, and that a SoundCloud/TIDAL/local page is
  unchanged. `ProviderActionCopy.message` checks `ProviderError` first, then
  `LocalizedError.errorDescription`, so `PlaylistEditError`,
  `QueuePlaylistError` and `PlaylistStoreError` surface their exact copy.
- **Add-to-playlist on YouTube.** The YouTube playlist block shows only for a
  YouTube track while signed in with a `PlaylistEditor`; a SoundCloud, TIDAL,
  local or radio track still sees device playlists only, and a signed-out
  YouTube track keeps the device picker. YouTube rows are `BrowseItem`s from
  `library().playlists`; tapping one calls `addToPlaylist` with the item id
  and the track's raw video id. "New playlist…" creates on YouTube Music for
  a YouTube track and on the iPhone otherwise; a create success followed by
  an add failure reports that the playlist was created but the song could not
  be added and reloads the YouTube list. Check the loading/failed/empty
  states of the YouTube block and that the Library's picker (`onDismiss`
  reloads local sections) still updates playlist counts for device adds.
- **SF Symbols added in pass 8.** `calendar`, `play.rectangle`, `info.circle`,
  `clock`, `arrow.up.left` and `dot.radiowaves.left.and.right` (already used
  by Radio) are expected in iOS 17; `heart`, `heart.fill`, `arrow.up.arrow.down`,
  `trash`, `xmark`, `text.badge.plus`, `play.fill` and `checkmark` are already
  used elsewhere. A missing name renders an empty glyph rather than failing
  the build.
- **Untouched behaviour.** Settings (owned by its own pass 8 lane) is not
  edited here; Search's existing provider/kind chips, paging, states and
  NavigationStack; Now Playing's artwork, seek, transport, chip, volume, like
  plaque, lyrics cover layout and add-to-playlist flow; Library's import,
  delete, provider sections and playlists; ArtistDetailView's layout; and
  Home's provider shelves, error/empty states and detail pages are unchanged
  apart from the pass 8 additions above. Shared code changed:
  `LithicDetailBar` (optional provider), `LithicTrackRow` (Start radio menu
  item), `LithicAddToPlaylistPicker` (YouTube block and new-playlist rules),
  `BrowseRoute`/`BrowseDestinationView` (`.recap`), plus the new
  `LithicInsights.swift`, `UI/PlaylistActions.swift` and `UI/RecapView.swift`.

### Pass 9 risks (written without a compiler)

- **Parallel-lane APIs.** The pass 9 UI was written against the landed
  `Core/Remote/**` files, not only the contract: `RemoteController` is
  `@MainActor @Observable` with `connectionState`, `computerName`, `pairing`,
  `nowPlaying`, `isPlaying`, `position`, `duration`, `volume`, `shuffle`,
  `repeatMode`, `stopAfterCurrent`, `provider`, `queue`, `queueCurrentIndex`,
  `queueSourceName`, `lastError`, `computers`, `discoveryState`, `isConnected`,
  `isDiscovering`, `hasSavedPairing`; its actions return `Bool`
  (`@discardableResult`, async) or the optional page/feed (`search`, `home`,
  `playlist`, `album`, `artist`). `RemoteModels.swift` supplies
  `RemoteTrack`, `RemoteBrowseItem`, `RemotePlaylistPage` (`owned`,
  `sortMenu?.editable`), `RemoteArtistPage`, `RemoteSearchKind` and
  `RemoteConnectionState` / `RemoteDiscoveryState`. Any rename there must be
  mirrored in `UI/Remote*.swift` (`RemoteSupport.swift` is the shared layer).
- **Discovery lifecycle and auto-reconnect.** `RemoteView.task` runs once per
  place appearance: with a saved pairing it awaits `connectSaved()`, otherwise
  it calls `startDiscovery()`. `RemoteUnpairedView.onAppear` starts discovery
  only when the controller is `.idle` with no saved pairing (so a deliberate
  Disconnect shows the "Saved computer" slab with Reconnect instead of
  reconnecting at once); `onDisappear` stops discovery only while
  `connectionState == .discovering`. Forget clears the pairing and restarts
  discovery. Check in the simulator that (1) launch with a saved pairing
  auto-connects, (2) a failed reconnect shows "Could not connect" with
  "Try again" and "Forget computer", (3) `unauthorized` clears the pairing and
  shows the error slab plus the pairing sections, (4) switching places during
  discovery stops and restarts Bonjour without leaking, (5) Cancel while
  connecting returns to the saved section or restarts discovery, and (6) the
  pairing prompt dismisses before the connecting slab appears.
- **Pairing prompt scope.** The pairing code prompt is a local overlay on
  `RemoteUnpairedView` (`LithicPromptDialogView`), like the Library's prompt:
  its scrim covers the content column (below the masthead, above the mini
  player and bottom navigation), not the whole window. Check on the smallest
  screen that the keyboard does not cover the field/actions and that the
  prompt's `.words` capitalization does not fight the code (the computer
  normalises case, spaces and dashes; the manual form also uppercases and
  groups the code as `XXXX-XXXX`). The manual form validates host non-empty,
  port 1–65535 (default 8765, digits only) and code non-empty before enabling
  the gold "Pair and connect" plaque; `connectManual` itself still rejects a
  bad host/port with its own `.failed` message.
- **Search debounce and staleness.** `RemoteSearchSection` debounces typing
  300 ms, searches at once on submit and on kind chip change, cancels and
  bumps a generation on every edit, and drops any answer whose generation is
  stale. A successful empty answer clears `lastError` in `RemoteController`,
  so `results.isEmpty && lastError != nil` distinguishes a failed search from
  an empty one; if that controller behaviour changes, failed searches would
  show the empty state instead of the error slab. `.onDisappear` cancels the
  task and `onAppear` restarts a `.searching` phase with no task (the
  `resumeIfNeeded` guard), so pushing a detail page during a search should not
  leave a spinner without a request. The chips are `[.tracks, .albums,
  .artists, .playlists]` (the controller's `.all` kind is left unused).
- **Queue duplicates and the reorder cover.** Remote queue rows can contain
  the same `videoID` twice, so the Up next slab keys rows by index offset and
  the reorder cover wraps each track in a UUID-bearing `ReorderRemoteTrack`.
  `onMove` reports an insertion offset before removal; `moveInQueue(from:to:)`
  receives `destination > from ? destination - 1 : destination`. The local
  list updates at once and resyncs from `env.remote.queue` when the computer
  reports a different queue or refuses a move (a refusal also shows a jasper
  line under the header). Check moving the current row, duplicate songs,
  external queue changes while the cover is open, and that the system drag
  grips do not cover the duration at the trailing edge (the same risk as the
  Library and Now Playing reorder lists). The cover dismisses if the
  connection ends.
- **Clear queued semantics.** `clearUpcoming()` sends `clear_queued`, which
  in the Go queue removes manually queued rows after the current one
  (`queued` / `queuedEnd`), not context tracks from the current playlist. The
  Clear plaque is disabled unless such rows exist, and the confirm dialog says
  "Removes the songs you queued after the current one on <name>. Songs from
  the current playlist stay." If the desktop changes `ClearQueued`, update
  that copy and the `hasQueuedUpcoming` predicate.
- **Volume slider debounce.** `RemoteVolumeSlider` keeps a local `Double`,
  updates it at once while dragging and sends `setVolume(Int)` 120 ms after
  the last change, guarded by a generation so an older send cannot clear the
  newer task. Remote `volume` events sync the local value only while no send
  is pending; a failure resets the value to `env.remote.volume` and raises a
  placard. Check dragging, VoiceOver adjustable steps (5), the spoken
  "NN percent" value, and that leaving the place cancels a pending send.
- **Album save eligibility.** `RemotePlaylistPage` exposes `owned` and
  `sortMenu?.editable`, but YouTube album pages do not always mark ownership,
  so "Save album" / "Saved" appears on album pages that are owned or editable
  or whose id starts with `MPRE`, `OLAK5uy_` or `VL`; the initial saved state
  is `page.owned`. The call is best-effort through `setAlbumSaved(albumID:
  saved:)`: a refusal raises "Could not save the album" / "Could not remove
  the album" with the computer's message. If `owned` means something else for
  albums, adjust `canSaveAlbum` in `RemoteDetailViews.swift`.
- **Home browse mapping.** Shelf song cards become a minimal `RemoteTrack`
  (video id, title, artists, cover, duration, video/upload/explicit/rating
  flags; `raw` is `.null`, so `jsonValue` encodes snake_case) and call
  `play(track:)`; album, playlist/mix and artist cards push `RemoteRoute`
  pages; stations and unknown kinds raise "That item isn't available from the
  phone." The home feed loads in `.task(id: homeToken)` and reloads on the
  `provider` change event, retry and pull to refresh; a cancelled load leaves
  the phase alone via the generation guard. Check that YouTube album cards
  call `album(id:)` (not `playlist(id:)`), SoundCloud playlists call
  `playlist(id:)`, and the section ordinals recount when shelves arrive or
  disappear (01 Now playing, 02 Up next, 03 Search, 04+ shelves or the single
  Browse block, last Connection). The controller exposes no "more" RPCs, so
  feed chips, shelf `moreBrowseID`, artist section `moreBrowseID` and
  playlist/artist continuations are not paged; detail pages show the first
  page the computer returns.
- **Bottom bar with six tiles.** `LithicPlace` gains `.remote` between
  `radio` and `settings`, so the bar order is Home, Search, Library, Radio,
  Computer, Settings; ordinals stay Home 00, Library 01, Radio 02, Computer
  03, Settings 05, Search 06, and the masthead positions become `P 0x/06` with
  the ruler marker over six places. The bottom label's `minimumScaleFactor`
  drops from 0.75 to 0.65 and `allowsTightening(true)` is added; "COMPUTER"
  is the widest title (8 capitals). Check iPhone XR (414 pt) and 375 pt
  widths at default and large Dynamic Type (monoSm caps at xLarge) that no
  label truncates and the six equal tiles still meet the 44 pt target. If a
  label still clips, reduce the label tracking or `bottomItemInset` rather
  than the glyph size.
- **SF Symbols added in pass 9.** `desktopcomputer`, `wifi.slash`,
  `ellipsis`, `link`, `chevron.right`, `speaker.slash.fill`,
  `speaker.wave.1.fill`, `heart`, `heart.fill`, `arrow.up.arrow.down`,
  `trash`, `arrow.clockwise`, `xmark`, `gearshape`, `person`, `square.stack`,
  `music.note.list` and `chevron.down` are expected in iOS 17; a missing name
  renders an empty glyph rather than failing the build. `desktopcomputer` and
  `wifi.slash` are the new ones to confirm first.
- **Observation and path reset.** `RemoteView` reads
  `env.remote.connectionState` and `env.remote.isConnected`; a change to
  disconnected pops `path` (`path.removeAll()`), so detail pages cannot stay
  up over a dropped connection. `RemoteUnpairedView` reads
  `computers`/`discoveryState`/`isDiscovering` through `env.remote`'s
  computed helpers; Observation tracks the underlying `@Observable` reads
  during body evaluation. If a future change moves a read into a non-body
  helper, check that the view still refreshes on connection and discovery
  events.
- **Untouched behaviour.** No files under `Core/**`, `AppEnvironment.swift`,
  `Info.plist`, `SettingsView` or other existing screens are edited;
  `ARCHITECTURE.md` and `PERSISTENCE.md` are untouched. `RootView.swift` only
  adds the sixth place, its content case, the bottom-bar fit tweak and the
  updated place comments; `Design/**` is unchanged. The new files are
  `UI/RemoteSupport.swift`, `UI/RemoteView.swift`,
  `UI/RemoteUnpairedView.swift`, `UI/RemoteDashboardView.swift`,
  `UI/RemoteBrowseView.swift` and `UI/RemoteDetailViews.swift`. Check that the
  existing places still render at `P 0x/06` and the ruler marker spacing
  across six places matches the new count.

### Pass 10 share-card risks (written without a compiler)

- **Core/Share API.** The UI is written against the landed `Core/Share/**`:
  `ShareCardModel` (`title`, `artists`, `album`, `duration`, `position`,
  `style`, `format`, `serial`, `rarity`, `lyricLine`, `lyricNextLine`,
  `artworkURL`, `brandName`, `site`), `ShareCardStyle` (`.holo`, `.lyrics`),
  `ShareCardFormat` (`.story`, `.post`, `.square`, `.wide` with `title`,
  `hint`, `pixelSize`, `safeInsets`), `ShareCardRarity` (`.common` ... `.mythic`),
  `ShareCardBuilder.build(track:position:style:format:lyrics:plays30d:serial:)`,
  `ShareCardRequest` (`id`, `track`) and `ShareCardPresenter` (`request`,
  `present(_:)`, `dismiss()`). `HistoryStore.playCount(trackID:since:)` and
  `env.diag.error(source:target:_:)` are called from the sheet; the share
  errors use source `share`, target `card`. If the diagnostics method's
  label changes, update `ShareCardSheet.fail`.
- **`ImageRenderer` capture.** The PNG is drawn by `ImageRenderer(content:)`
  with `scale = 1`, `proposedSize = format.pixelSize` and `isOpaque = true`,
  from a `ShareCardCanvas` whose frame is the same pixel size. The canvas
  uses only SwiftUI primitives that ImageRenderer renders (shapes, gradients,
  `Canvas`, `Text`, `Image`, blur, clip shapes, `HStack`/`VStack`/
  `GeometryReader`) and no UIKit views or materials. Check in the simulator
  that the exported PNG is exactly 1080x1920 / 1080x1350 / 1080x1080 /
  1600x900, that the blurred ground and grain appear, and that the artwork
  is present (it is loaded before rendering). If a blurred `Image` or a
  `Canvas` filter does not capture on a device, the fallback is the seeded
  palette ground, which still renders.
- **Preview scale.** The preview draws `ShareCardCanvas` at the fitted size
  (same aspect as `pixelSize`) rather than scaling a full-size view with
  `scaleEffect`; safe insets, blur radius and type scale all multiply by
  `width / pixelSize.width`. Check that Story stays inside its safe band on
  a 375 pt screen, Wide keeps its horizontal layout, and that the preview
  does not redraw heavily while playback advances (the model reads
  `env.playback.position` when the card is for the current track, so the
  bars move with the song).
- **Artwork loading.** The sheet uses `ArtworkSource.resolve` +
  `ArtworkCache` (the same cache as `ArtworkView`): local files and http(s)
  URLs, with `URLSession` and the URL cache, nil on any failure. The cover
  is requested when the cover opens and again before a render if it has not
  arrived; the canvas falls back to the Lithic palette gradient when nil.
  Check a local track with a file cover, a provider track with a remote
  cover, a failed URL, and a track with no cover.
- **`UIActivityViewController` in a sheet.** "Share" writes
  `ryotunes-card-<format>-<uuid>.png` into `FileManager.default.temporaryDirectory`
  and presents `UIActivityViewController` through
  `UIViewControllerRepresentable` in a `.sheet(item:)`. On iPhone this gives
  Save Image, Copy and send targets; check that the share sheet opens from
  inside the full-screen cover, that Save Image writes the PNG to Photos,
  and that the temporary file is still present while the sheet reads it
  (each render uses a fresh name). The app is iPhone-only
  (`TARGETED_DEVICE_FAMILY = 1`), so no iPad popover source is set.
- **Observation and resets.** `RootView` uses a local `@Bindable var
  shareCards = env.shareCards` and `.fullScreenCover(item:)`; while Now
  Playing is open RootView passes a constant nil binding so it never tries to
  stack a cover on the root presenter, and `NowPlayingView` hosts the same
  `$shareCards.request` cover itself. The sheet's close calls
  `env.shareCards.dismiss()` and `dismiss()`. The sheet resets style, format,
  serial, plays, lyrics and artwork in `.task(id: request.id)`, and loads
  lyrics lazily in `.task(id:)` keyed by request id and style. If the cover
  is reused for a new request, check that the serial changes, the preview
  returns to Holo card / Story, and a Lyrics load from the previous track
  cannot land on the new one. Check that presenting from a place (track row)
  and from Now Playing both show the cover, and that closing it clears
  `env.shareCards.request` in both paths.
- **SF Symbols added in pass 10.** `square.and.arrow.up`,
  `square.on.square`, `music.note`, `chevron.down` are expected in iOS 17;
  the first two are the new ones to confirm first. A missing name renders an
  empty glyph rather than failing the build.
- **Untouched behaviour.** No files under `Core/**`, `AppEnvironment.swift`,
  `SettingsView`/`DiagnosticsView`, `ARCHITECTURE.md` or `PERSISTENCE.md` are
  edited; `Design/**` only gains the `LithicTrackRow` menu item. `RootView`
  only gains the cover; `NowPlayingView` only gains the Share card plaque,
  its wrapping fallbacks and the share cover host. Check that the existing Now Playing action row
  still wraps cleanly on iPhone XR and 375 pt at default and large Dynamic
  Type with and without the radio/download plaques, and that the track row
  menu still plays, queues, downloads and deletes as before.
