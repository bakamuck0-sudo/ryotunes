import SwiftUI
import UIKit

/// Settings: only what is real. Volume, autoplay, loudness normalization and
/// lyrics bound to the playback and settings stores, the parametric equalizer
/// with saved presets and profile import/export, the SoundCloud, TIDAL and
/// YouTube Music accounts, the library's actual counts and downloads, data and
/// diagnostics with storage facts and clear actions, and the app's own facts
/// with a colophon in the Lithic voice. No switches that do nothing.
struct SettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var savePresetPrompt: EqualizerSavePrompt?
    @State private var showImportProfile = false
    @State private var showDiagnostics = false
    @State private var storageUsage: StorageUsage?
    @State private var storageCounts: StorageCounts?

    private var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }

    var body: some View {
        let tracks = env.library.tracks
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicPageHead(
                    title: "Settings",
                    lead: "How Ryotunes plays, lyrics, the equalizer, your SoundCloud, TIDAL and YouTube Music accounts, what it keeps on this iPhone, and which Ryotunes this is.",
                    facts: [
                        SpecFact(label: "Version", value: version),
                        SpecFact(label: "Songs", value: TimeFormat.count(tracks.count))
                    ]
                )
                .lithicReveal(0)

                // MARK: Playback

                LithicSectionHead(title: "Playback", mark: "01 / 09")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(1)
                LithicSlab {
                    SettingsPlaybackSection(playback: env.playback)
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
                .lithicReveal(1)

                // MARK: Lyrics

                LithicSectionHead(title: "Lyrics", mark: "02 / 09")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(2)
                SettingsLyricsSection()
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(2)

                // MARK: Equalizer

                LithicSectionHead(title: "Equalizer", mark: "03 / 09")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(3)
                SettingsEqualizerSection(
                    onSavePreset: { presentSavePreset() },
                    onImportProfile: { showImportProfile = true }
                )
                .padding(.top, LithicMetrics.sectionTitleGap)
                .lithicReveal(3)

                // MARK: SoundCloud

                LithicSectionHead(title: "SoundCloud", mark: "04 / 09")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(4)
                SettingsSoundCloudSection()
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(4)

                // MARK: TIDAL

                LithicSectionHead(title: "TIDAL", mark: "05 / 09")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(4)
                SettingsTidalSection()
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(4)

                // MARK: YouTube Music

                LithicSectionHead(title: "YouTube Music", mark: "06 / 09")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(4)
                SettingsYouTubeSection()
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(4)

                // MARK: Library

                LithicSectionHead(title: "Library", mark: "07 / 09")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(4)
                SettingsLibrarySection(tracks: tracks)
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(4)

                // MARK: Data & diagnostics

                LithicSectionHead(title: "Data & diagnostics", mark: "08 / 09")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(4)
                SettingsDataSection(
                    usage: storageUsage,
                    counts: storageCounts,
                    onOpenDiagnostics: { showDiagnostics = true },
                    onRefresh: { refreshStorage() }
                )
                .padding(.top, LithicMetrics.sectionTitleGap)
                .lithicReveal(4)

                // MARK: About

                LithicSectionHead(title: "About", mark: "09 / 09")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(4)
                LithicSlab {
                    VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                        LithicFacts(rows: [
                            LithicFact(label: "App", value: "Ryotunes"),
                            LithicFact(label: "Version", value: version),
                            LithicFact(label: "Design", value: "Lithic")
                        ])
                        LithicHairline(color: theme.colors.vein)
                        VStack(alignment: .leading, spacing: 2) {
                            LithicText("For the sake of power and beauty.", role: .proof, color: theme.colors.fg2)
                            LithicText("力と美のために", role: .caption, color: theme.colors.fg3, tracking: 2)
                        }
                        LithicText(
                            "Ryotunes draws its pages with Lithic, the design language of Ryoku. Imported music is kept on this iPhone.",
                            role: .caption,
                            color: theme.colors.fg3
                        )
                    }
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
                .lithicReveal(4)

                LithicColophon(pageID: "settings")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 8)
            .padding(.bottom, LithicMetrics.pageInset)
        }
        .overlay {
            ZStack {
                if let prompt = savePresetPrompt {
                    EqualizerSavePromptView(prompt: prompt, onDismiss: { savePresetPrompt = nil })
                        .id(prompt.id)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : LithicMotion.dialogInAnimation, value: savePresetPrompt?.id)
        }
        .fullScreenCover(isPresented: $showImportProfile) {
            EqualizerImportSheet(onImported: { parsed in
                overlays.showPlacard(EqualizerCopy.importMessage(parsed))
                LithicHaptics.select()
            })
            .environment(env)
            .environment(\.lithicTheme, theme)
        }
        .fullScreenCover(isPresented: $showDiagnostics, onDismiss: { refreshStorage() }) {
            DiagnosticsView()
                .environment(env)
                .environment(\.lithicTheme, theme)
        }
        .onAppear {
            refreshStorage()
        }
        .onChange(of: env.downloads.items.count) { _, _ in
            refreshStorage()
        }
    }

    // MARK: Actions

    @MainActor
    private func refreshStorage() {
        storageUsage = env.storageUsage()
        storageCounts = env.storageCounts()
    }

    @MainActor
    private func presentSavePreset() {
        let equalizer = env.equalizer
        let overlayCenter = overlays
        savePresetPrompt = EqualizerSavePrompt(
            onSave: { name in
                try equalizer.savePreset(named: name)
            },
            onSaved: {
                overlayCenter.showPlacard("Preset saved")
                LithicHaptics.select()
            }
        )
    }
}

/// Volume, autoplay and loudness normalization, bound straight to
/// `PlaybackController`: volume is 0...1 (persisted by the controller) and the
/// percentage in `label` uses tabular figures; autoplay persists the `autoplay`
/// setting and keeps the queue going with similar songs at its end; loudness
/// normalization persists `loudness_normalization` and evens out YouTube Music
/// tracks without changing the base volume.
private struct SettingsPlaybackSection: View {
    @Bindable var playback: PlaybackController

    @Environment(\.lithicTheme) private var theme

    private var percentText: String {
        let clamped = min(max(playback.volume, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
            LithicSettingRow(title: "Volume", detail: "How loud music plays on this iPhone") {
                LithicText(percentText, role: .label, color: theme.colors.fg2)
            }
            LithicSlider(value: $playback.volume, label: "Volume")
            LithicHairline(color: theme.colors.vein)
            LithicSettingRow(
                title: "Autoplay",
                detail: "Keep playing similar songs when the queue ends"
            ) {
                Toggle("Autoplay", isOn: $playback.autoplayEnabled)
                    .labelsHidden()
                    .toggleStyle(LithicToggleStyle())
                    .accessibilityLabel(Text("Autoplay"))
                    .accessibilityHint(Text("Keep playing similar songs when the queue ends"))
            }
            LithicHairline(color: theme.colors.vein)
            LithicSettingRow(
                title: "Loudness normalization",
                detail: "Even out loudness across YouTube Music tracks."
            ) {
                Toggle("Loudness normalization", isOn: $playback.loudnessNormalizationEnabled)
                    .labelsHidden()
                    .toggleStyle(LithicToggleStyle())
                    .accessibilityLabel(Text("Loudness normalization"))
                    .accessibilityHint(Text("Even out loudness across YouTube Music tracks."))
            }
        }
    }
}

/// The lyrics switches: romanized readings under each line when the lyrics
/// service can supply them (off by default) and word-by-word highlighting in
/// Now Playing (on by default; words are estimated when the lyrics only time
/// each line). Both persist immediately in the settings table.
private struct SettingsLyricsSection: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    var body: some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                SettingsToggleRow(
                    title: "Romanized lyrics",
                    detail: "Show romanized readings when the lyrics service provides them.",
                    isOn: env.settings.bool("lyrics_romanize") ?? false
                ) { newValue in
                    try? env.settings.setBool(newValue, for: "lyrics_romanize")
                }
                LithicHairline(color: theme.colors.vein)
                SettingsToggleRow(
                    title: "Word by word",
                    detail: "Highlight each word as it's sung, estimated when the lyrics only time each line",
                    isOn: env.settings.bool("lyrics_word_by_word") ?? true
                ) { newValue in
                    try? env.settings.setBool(newValue, for: "lyrics_word_by_word")
                }
            }
        }
    }
}

/// One persisted settings switch: title and detail in a Lithic setting row,
/// the Lithic toggle at the trailing edge, and the stored value written on
/// every change.
private struct SettingsToggleRow: View {
    let title: String
    let detail: String
    let onChange: (Bool) -> Void

    @State private var isOn: Bool

    init(title: String, detail: String, isOn: Bool, onChange: @escaping (Bool) -> Void) {
        self.title = title
        self.detail = detail
        self.onChange = onChange
        self._isOn = State(initialValue: isOn)
    }

    var body: some View {
        LithicSettingRow(title: title, detail: detail) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(LithicToggleStyle())
                .accessibilityLabel(Text(title))
                .accessibilityHint(Text(detail))
        }
        .onChange(of: isOn) { _, newValue in
            onChange(newValue)
        }
    }
}

/// The Library slab: real song count, total time, the downloads summary
/// ("3 tracks · 24.1 MB" or "No downloads yet"), where files live, and the
/// note that imported files and downloads stay on this iPhone. Removing
/// downloads lives in the Data & diagnostics slab below.
private struct SettingsLibrarySection: View {
    let tracks: [Track]

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    private var downloads: [DownloadedTrack] {
        env.downloads.items
    }

    private var downloadBytes: Int64 {
        downloads.reduce(Int64(0)) { $0 + $1.fileSize }
    }

    var body: some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                LithicFacts(rows: [
                    LithicFact(label: "Songs", value: TimeFormat.count(tracks.count)),
                    LithicFact(label: "Time", value: TimeFormat.total(tracks.reduce(0) { $0 + $1.duration })),
                    LithicFact(
                        label: "Downloads",
                        value: DownloadCopy.summary(count: downloads.count, bytes: downloadBytes)
                    ),
                    LithicFact(label: "Kept on", value: "This iPhone"),
                    LithicFact(label: "Sources", value: "Local files")
                ])
                LithicHairline(color: theme.colors.vein)
                LithicText(
                    "Imported files are copied into Ryotunes' own folder on this iPhone. Downloads are kept here for offline listening.",
                    role: .caption,
                    color: theme.colors.fg3
                )
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The Data & diagnostics slab: storage used and counts measured on this
/// iPhone, a "Diagnostics" plaque that opens the log cover, and the clear
/// actions. Every clear asks in a Lithic confirm first, raises a placard,
/// gives a selection haptic and refreshes the facts; a failed download removal
/// raises a Lithic dialog with the reason. "Remove all downloads" appears only
/// while there is something to remove.
private struct SettingsDataSection: View {
    let usage: StorageUsage?
    let counts: StorageCounts?
    let onOpenDiagnostics: () -> Void
    let onRefresh: () -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme

    private var downloadCount: Int {
        env.downloads.items.count
    }

    var body: some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                LithicFacts(rows: [
                    LithicFact(
                        label: "Storage used",
                        value: usage.map { DownloadCopy.size($0.totalBytes) } ?? "…"
                    ),
                    LithicFact(label: "Songs", value: counts.map { TimeFormat.count($0.songs) } ?? "…"),
                    LithicFact(label: "Downloads", value: counts.map { TimeFormat.count($0.downloads) } ?? "…"),
                    LithicFact(label: "Plays", value: counts.map { TimeFormat.count($0.plays) } ?? "…")
                ])
                LithicHairline(color: theme.colors.vein)
                LithicText(
                    "Storage is measured on this iPhone. Clearing removes the chosen data from this iPhone.",
                    role: .caption,
                    color: theme.colors.fg3
                )
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    LithicPlaqueButton(
                        title: "Diagnostics",
                        systemImage: "doc.text.magnifyingglass",
                        tier: .line,
                        size: .small
                    ) {
                        onOpenDiagnostics()
                    }
                    .accessibilityHint(Text("Opens recent log entries and storage details"))
                    Spacer(minLength: 0)
                }
                LithicHairline(color: theme.colors.vein)
                VStack(alignment: .leading, spacing: 8) {
                    actionRow(
                        title: "Clear lyrics cache",
                        hint: "Removes cached lyrics from this iPhone"
                    ) {
                        confirmClearLyricsCache()
                    }
                    actionRow(
                        title: "Clear play history",
                        hint: "Removes recorded plays, the weekly recap and listening insights"
                    ) {
                        confirmClearPlayHistory()
                    }
                    actionRow(
                        title: "Clear search recents",
                        hint: "Removes recent search queries saved on this iPhone"
                    ) {
                        confirmClearSearchRecents()
                    }
                    if downloadCount > 0 {
                        actionRow(
                            title: "Remove all downloads",
                            hint: "Removes all downloaded files from this iPhone"
                        ) {
                            confirmRemoveAllDownloads()
                        }
                    }
                }
            }
        }
    }

    private func actionRow(
        title: String,
        hint: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            LithicPlaqueButton(
                title: title,
                systemImage: "trash",
                tier: .dangerLine,
                size: .small,
                action: action
            )
            .accessibilityHint(Text(hint))
            Spacer(minLength: 0)
        }
    }

    // MARK: Actions

    @MainActor
    private func confirmClearLyricsCache() {
        let appEnv = env
        let refresh = onRefresh
        let overlayCenter = overlays
        overlayCenter.present(LithicDialogModel(
            title: "Clear lyrics cache?",
            message: "Cached lyrics on this iPhone are removed. They load again from the lyrics service the next time you open a song.",
            actions: [
                LithicDialogAction(title: "Cancel", kind: .quiet, action: {}),
                LithicDialogAction(title: "Clear", kind: .danger) {
                    appEnv.clearLyricsCache()
                    refresh()
                    overlayCenter.showPlacard("Cleared lyrics cache")
                    LithicHaptics.select()
                }
            ]
        ))
    }

    @MainActor
    private func confirmClearPlayHistory() {
        let appEnv = env
        let refresh = onRefresh
        let overlayCenter = overlays
        overlayCenter.present(LithicDialogModel(
            title: "Clear play history?",
            message: "Recorded plays, the weekly recap and listening insights on this iPhone are removed. Your library, downloads and playlists stay as they are.",
            actions: [
                LithicDialogAction(title: "Cancel", kind: .quiet, action: {}),
                LithicDialogAction(title: "Clear", kind: .danger) {
                    appEnv.clearPlayHistory()
                    refresh()
                    overlayCenter.showPlacard("Cleared play history")
                    LithicHaptics.select()
                }
            ]
        ))
    }

    @MainActor
    private func confirmClearSearchRecents() {
        let appEnv = env
        let refresh = onRefresh
        let overlayCenter = overlays
        overlayCenter.present(LithicDialogModel(
            title: "Clear search recents?",
            message: "Recent search queries saved on this iPhone are removed. Your library and accounts stay as they are.",
            actions: [
                LithicDialogAction(title: "Cancel", kind: .quiet, action: {}),
                LithicDialogAction(title: "Clear", kind: .danger) {
                    appEnv.clearSearchRecents()
                    refresh()
                    overlayCenter.showPlacard("Cleared search recents")
                    LithicHaptics.select()
                }
            ]
        ))
    }

    @MainActor
    private func confirmRemoveAllDownloads() {
        let count = downloadCount
        guard count > 0 else { return }
        let downloadsManager = env.downloads
        let refresh = onRefresh
        let overlayCenter = overlays
        let subject = count == 1 ? "The downloaded track is" : "All \(count) downloaded tracks are"
        overlayCenter.present(LithicDialogModel(
            title: "Remove all downloads?",
            message: "\(subject) removed from this iPhone. They stay in your library and can be downloaded again.",
            actions: [
                LithicDialogAction(title: "Cancel", kind: .quiet, action: {}),
                LithicDialogAction(title: "Remove all", kind: .danger) {
                    do {
                        try downloadsManager.removeAll()
                        refresh()
                        overlayCenter.showPlacard("Removed all downloads")
                        LithicHaptics.select()
                    } catch {
                        let message = error.localizedDescription
                        overlayCenter.present(LithicDialogModel(
                            title: "Could not remove downloads",
                            message: "\(message) Try again.",
                            actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                        ))
                    }
                }
            ]
        ))
    }
}

/// The SoundCloud account slab: signed out, a gold "Sign in to SoundCloud"
/// plaque that opens SoundCloud's own sign-in sheet (the plaque shows the
/// working seal and says it is waiting while the sheet is up); signed in, the
/// account name and a "Sign out" plaque. Every outcome is told: a placard on
/// success, a Lithic dialog on failure, and silence when the sheet was simply
/// closed without finishing.
private struct SettingsSoundCloudSection: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme

    @State private var isSigningIn = false

    var body: some View {
        LithicSlab {
            if env.soundCloudAuth.isSignedIn {
                signedIn
            } else {
                signedOut
            }
        }
    }

    private var accountName: String {
        let name = env.soundCloudAuth.username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Signed in" : name
    }

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
            VStack(alignment: .leading, spacing: 2) {
                LithicText("Not signed in", role: .row, color: theme.colors.fg)
                LithicText(
                    "Sign in to reach your likes and private playlists, with high quality streams. Guest listening works without an account.",
                    role: .detail,
                    color: theme.colors.fg2
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                LithicPlaqueButton(
                    title: isSigningIn ? "Waiting for SoundCloud" : "Sign in to SoundCloud",
                    systemImage: "person.crop.circle",
                    tier: .gold,
                    size: .regular,
                    busy: isSigningIn
                ) {
                    signIn()
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var signedIn: some View {
        VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
            LithicFacts(rows: [
                LithicFact(label: "Account", value: accountName),
                LithicFact(label: "Source", value: "SoundCloud")
            ])
            LithicHairline(color: theme.colors.vein)
            LithicText(
                "Likes and private playlists are read from this account. Sign out to listen as a guest.",
                role: .caption,
                color: theme.colors.fg3
            )
            HStack(spacing: 8) {
                LithicPlaqueButton(
                    title: "Sign out",
                    systemImage: "rectangle.portrait.and.arrow.right",
                    tier: .dangerLine,
                    size: .small
                ) {
                    signOut()
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Actions

    @MainActor
    private func signIn() {
        guard !isSigningIn else { return }
        isSigningIn = true
        let auth = env.soundCloudAuth
        let overlayCenter = overlays
        Task { @MainActor in
            defer { isSigningIn = false }
            do {
                try await auth.signIn()
                let name = auth.username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if name.isEmpty {
                    overlayCenter.showPlacard("Signed in to SoundCloud")
                } else {
                    overlayCenter.showPlacard("Signed in as \(name)")
                }
                LithicHaptics.select()
            } catch is CancellationError {
                // The sheet was closed without finishing: nothing to report.
            } catch {
                let message: String
                if let providerError = error as? ProviderError {
                    message = providerError.userMessage
                } else {
                    message = "Sign-in did not finish. Check your connection and try again."
                }
                overlayCenter.present(LithicDialogModel(
                    title: "Could not sign in to SoundCloud",
                    message: message,
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
        }
    }

    @MainActor
    private func signOut() {
        env.soundCloudAuth.signOut()
        overlays.showPlacard("Signed out of SoundCloud")
        LithicHaptics.select()
    }
}

/// The TIDAL account slab. TIDAL has no guest catalogue, so signing in runs
/// TIDAL's device-code flow: "Sign in to TIDAL" asks for a short code, the
/// slab shows that code with a way to open TIDAL's page and waits for the
/// token, and "Cancel" stops the wait. Signed in, the slab lists the account,
/// country and quality ceiling, with a quiet Sign out. Every outcome is told:
/// a placard on success, a Lithic dialog on failure, and silence when the
/// reader cancels or leaves the page.
private struct SettingsTidalSection: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme

    @State private var isStarting = false
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        LithicSlab {
            if env.tidalAuth.isSignedIn {
                signedIn
            } else if let code = env.tidalAuth.pendingCode {
                waiting(code)
            } else {
                signedOut
            }
        }
        .onChange(of: env.tidalAuth.pendingCode?.deviceCode, initial: true) { _, newCode in
            syncPolling(deviceCode: newCode)
        }
        .onDisappear {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    // MARK: States

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
            VStack(alignment: .leading, spacing: 2) {
                LithicText("Not signed in", role: .row, color: theme.colors.fg)
                LithicText(
                    "TIDAL has no guest catalogue. Sign in to browse, search and play from your TIDAL account.",
                    role: .detail,
                    color: theme.colors.fg2
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                LithicPlaqueButton(
                    title: isStarting ? "Starting sign-in…" : "Sign in to TIDAL",
                    systemImage: "person.crop.circle",
                    tier: .gold,
                    size: .regular,
                    busy: isStarting
                ) {
                    startSignIn()
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func waiting(_ code: TidalDeviceCode) -> some View {
        TidalDeviceCodePanel(
            code: code,
            link: signInURL(for: code),
            onOpen: { url in openTidal(url) },
            onCancel: { cancelWaiting() }
        )
    }

    private var signedIn: some View {
        VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
            LithicFacts(rows: accountFacts)
            LithicHairline(color: theme.colors.vein)
            LithicText(
                "Likes, playlists and mixes are read from this account. Sign out to disconnect TIDAL on this iPhone.",
                role: .caption,
                color: theme.colors.fg3
            )
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                LithicPlaqueButton(
                    title: "Sign out",
                    systemImage: "rectangle.portrait.and.arrow.right",
                    tier: .dangerLine,
                    size: .small
                ) {
                    signOut()
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Facts

    private var accountFacts: [LithicFact] {
        var rows: [LithicFact] = [LithicFact(label: "Account", value: accountName)]
        if let country = countryLabel {
            rows.append(LithicFact(label: "Country", value: country))
        }
        rows.append(LithicFact(label: "Quality", value: qualityLabel))
        return rows
    }

    private var accountName: String {
        let name = env.tidalAuth.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Signed in" : name
    }

    private var countryLabel: String? {
        let code = env.tidalAuth.auth?.countryCode.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return code.isEmpty ? nil : code.uppercased()
    }

    /// The account's quality ceiling, as TIDAL's entitlements name it: a
    /// `hires` account reaches HiRes Lossless, anything else stops at Lossless.
    private var qualityLabel: String {
        let entitlement = env.tidalAuth.auth?.entitlement.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return entitlement == "hires" ? "HiRes Lossless" : "Lossless"
    }

    // MARK: Actions

    @MainActor
    private func startSignIn() {
        guard !isStarting, env.tidalAuth.pendingCode == nil else { return }
        isStarting = true
        let auth = env.tidalAuth
        let overlayCenter = overlays
        Task { @MainActor in
            defer { isStarting = false }
            do {
                try await auth.startSignIn()
                // `pendingCode` is set now; the change handler starts polling.
            } catch is CancellationError {
                // Cancelled before a code arrived: nothing to report.
            } catch {
                let message: String
                if let providerError = error as? ProviderError {
                    message = providerError.userMessage
                } else {
                    message = "TIDAL did not answer. Check your connection and try again."
                }
                overlayCenter.present(LithicDialogModel(
                    title: "Could not start TIDAL sign-in",
                    message: message,
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
        }
    }

    /// Starts the token poll for the code on screen, cancelling any earlier
    /// poll first so a code change or a return to Settings never runs two.
    @MainActor
    private func syncPolling(deviceCode: String?) {
        pollTask?.cancel()
        pollTask = nil
        guard deviceCode != nil, !env.tidalAuth.isSignedIn else { return }
        let auth = env.tidalAuth
        let overlayCenter = overlays
        pollTask = Task { @MainActor in
            do {
                try await auth.pollForToken()
                pollTask = nil
                guard auth.isSignedIn else { return }
                let name = auth.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if name.isEmpty {
                    overlayCenter.showPlacard("Signed in to TIDAL")
                } else {
                    overlayCenter.showPlacard("Signed in as \(name)")
                }
                LithicHaptics.select()
            } catch is CancellationError {
                // Cancelled, signed out, or left Settings: stay quiet.
            } catch {
                guard !Task.isCancelled else { return }
                pollTask = nil
                auth.cancelSignIn()
                let message: String
                if let providerError = error as? ProviderError {
                    message = providerError.userMessage
                } else {
                    message = "TIDAL did not finish signing in. Start again for a new code, or check your connection and try again."
                }
                overlayCenter.present(LithicDialogModel(
                    title: "Could not sign in to TIDAL",
                    message: message,
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
        }
    }

    @MainActor
    private func cancelWaiting() {
        pollTask?.cancel()
        pollTask = nil
        env.tidalAuth.cancelSignIn()
        LithicHaptics.select()
    }

    @MainActor
    private func openTidal(_ url: URL) {
        let overlayCenter = overlays
        UIApplication.shared.open(url, options: [:]) { accepted in
            guard !accepted else { return }
            Task { @MainActor in
                overlayCenter.present(LithicDialogModel(
                    title: "Could not open TIDAL",
                    message: "Open TIDAL on another device and enter the code shown here.",
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
        }
    }

    @MainActor
    private func signOut() {
        pollTask?.cancel()
        pollTask = nil
        env.tidalAuth.signOut()
        overlays.showPlacard("Signed out of TIDAL")
        LithicHaptics.select()
    }

    /// The TIDAL page to open for this code: the complete link when TIDAL sent
    /// one, otherwise the plain verification page. Only http(s) URLs with a
    /// host are accepted, so a malformed answer leaves the plaque disabled.
    private func signInURL(for code: TidalDeviceCode) -> URL? {
        let complete = code.verificationURIComplete?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = code.verificationURI.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = complete.isEmpty ? base : complete
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else {
            return nil
        }
        return url
    }
}

/// The device-code step of TIDAL sign-in: the code to enter on TIDAL in the
/// `code` type role on a field plate (selectable, so it can be copied), a
/// lapis seal that says Ryotunes is listening, a gold "Open TIDAL" plaque for
/// the verification page, and a quiet Cancel.
private struct TidalDeviceCodePanel: View {
    let code: TidalDeviceCode
    let link: URL?
    let onOpen: (URL) -> Void
    let onCancel: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
            VStack(alignment: .leading, spacing: 2) {
                LithicText("Finish signing in on TIDAL", role: .row, color: theme.colors.fg)
                LithicText(
                    "Enter this code on TIDAL to finish signing in.",
                    role: .detail,
                    color: theme.colors.fg2
                )
                .fixedSize(horizontal: false, vertical: true)
            }

            codePlate

            HStack(spacing: 8) {
                WorkingSeal(size: 12, color: theme.colors.lapis)
                LithicText("Waiting for TIDAL…", role: .detail, color: theme.colors.lapis, lineLimit: 1)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    LithicPlaqueButton(
                        title: "Open TIDAL",
                        systemImage: "arrow.up.right.square",
                        tier: .gold,
                        size: .regular,
                        isEnabled: link != nil
                    ) {
                        if let link { onOpen(link) }
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    LithicPlaqueButton(
                        title: "Cancel",
                        systemImage: "xmark",
                        tier: .quiet,
                        size: .small
                    ) {
                        onCancel()
                    }
                    Spacer(minLength: 0)
                }
            }

            LithicText(
                "Keep this screen open until sign-in finishes.",
                role: .caption,
                color: theme.colors.fg3
            )
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var codePlate: some View {
        VStack(alignment: .leading, spacing: 4) {
            LithicText(
                "Your code",
                role: .monoSm,
                color: theme.colors.fg3,
                tracking: 1.2,
                uppercase: true,
                lineLimit: 1
            )
            LithicText(code.userCode, role: .code, color: theme.colors.fg, tracking: 3, lineLimit: 1)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            CutRect(cut: LithicCut.mid)
                .fill(theme.colors.field)
        }
        .overlay {
            CutRect(cut: LithicCut.mid)
                .strokeBorder(theme.colors.vein, lineWidth: LithicMetrics.hairline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Your TIDAL code: \(code.userCode)"))
    }
}

/// The YouTube Music account slab: signed out, a gold "Sign in to YouTube
/// Music" plaque that opens YouTube Music's own page in a sheet (the plaque
/// shows the working seal and says it is waiting while the sheet is up);
/// signed in, the account name, email and channel when YouTube sent them, and
/// a "Sign out" plaque. Every outcome is told: a placard on success, a Lithic
/// dialog on failure, and silence when the sheet was simply closed without
/// finishing. Guest listening, Home and Search need no account; likes, the
/// Library and the like plaque in Now Playing do.
private struct SettingsYouTubeSection: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme

    @State private var isSigningIn = false

    var body: some View {
        LithicSlab {
            if env.youtubeAuth.isSignedIn {
                signedIn
            } else {
                signedOut
            }
        }
    }

    // MARK: States

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
            VStack(alignment: .leading, spacing: 2) {
                LithicText("Not signed in", role: .row, color: theme.colors.fg)
                LithicText(
                    "Sign in to reach your liked music, playlists and albums on YouTube Music. Guest listening and search work without an account.",
                    role: .detail,
                    color: theme.colors.fg2
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                LithicPlaqueButton(
                    title: isSigningIn ? "Waiting for YouTube Music…" : "Sign in to YouTube Music",
                    systemImage: "person.crop.circle",
                    tier: .gold,
                    size: .regular,
                    busy: isSigningIn
                ) {
                    signIn()
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var signedIn: some View {
        VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
            LithicFacts(rows: accountFacts)
            LithicHairline(color: theme.colors.vein)
            LithicText(
                "Likes, playlists and albums are read from this account. Sign out to browse YouTube Music as a guest.",
                role: .caption,
                color: theme.colors.fg3
            )
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                LithicPlaqueButton(
                    title: "Sign out",
                    systemImage: "rectangle.portrait.and.arrow.right",
                    tier: .dangerLine,
                    size: .small
                ) {
                    signOut()
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Facts

    private var accountFacts: [LithicFact] {
        var rows: [LithicFact] = [LithicFact(label: "Account", value: accountName)]
        if let email = emailLabel {
            rows.append(LithicFact(label: "Email", value: email))
        }
        if let channel = channelLabel {
            rows.append(LithicFact(label: "Channel", value: channel))
        }
        return rows
    }

    private var accountName: String {
        let name = env.youtubeAuth.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Signed in" : name
    }

    private var emailLabel: String? {
        let email = env.youtubeAuth.auth?.email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return email.isEmpty ? nil : email
    }

    /// The `UC…` channel id from the account menu. The stored session carries
    /// the id rather than the handle, so that is what the slab names.
    private var channelLabel: String? {
        let channel = env.youtubeAuth.auth?.channelID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return channel.isEmpty ? nil : channel
    }

    // MARK: Actions

    @MainActor
    private func signIn() {
        guard !isSigningIn else { return }
        isSigningIn = true
        let auth = env.youtubeAuth
        let overlayCenter = overlays
        Task { @MainActor in
            defer { isSigningIn = false }
            do {
                try await auth.signIn()
                let name = auth.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if name.isEmpty {
                    overlayCenter.showPlacard("Signed in to YouTube Music")
                } else {
                    overlayCenter.showPlacard("Signed in as \(name)")
                }
                LithicHaptics.select()
            } catch is CancellationError {
                // The sheet was closed without finishing: nothing to report.
            } catch {
                overlayCenter.present(LithicDialogModel(
                    title: "Could not sign in to YouTube Music",
                    message: failureMessage(for: error),
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
        }
    }

    @MainActor
    private func signOut() {
        env.youtubeAuth.signOut()
        overlays.showPlacard("Signed out of YouTube Music")
        LithicHaptics.select()
    }

    /// A short honest line for a failed sign-in. `ProviderError.http(403)` is
    /// YouTube's bot/network gate on the account proof, so it names Google's
    /// block plainly; `ProviderError.offline` is the five-minute timeout;
    /// `ProviderError.unavailable` from `signIn()` means no sheet could be
    /// presented, so the provider's "isn't available to play" line is not used.
    private func failureMessage(for error: Error) -> String {
        guard let providerError = error as? ProviderError else {
            return "Sign-in did not finish. Check your connection and try again."
        }
        switch providerError {
        case .http(let status) where status == 403:
            return "Google blocked sign-in from this network (403). Try again later or on another network."
        case .offline:
            return "Sign-in did not finish in time. Check your connection and try again. Google also blocks sign-in on some networks."
        case .unavailable:
            return "Sign-in could not open its page. Close any open sheet and try again."
        default:
            return providerError.userMessage
        }
    }
}
