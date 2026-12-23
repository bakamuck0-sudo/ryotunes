import SwiftUI
import UIKit

/// Settings: only what is real. Volume bound to the playback controller, the
/// five-band equalizer, the SoundCloud, TIDAL and YouTube Music accounts, the
/// library's actual counts and downloads, and the app's own facts with a
/// colophon in the Lithic voice. No switches that do nothing.
struct SettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    private var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }

    var body: some View {
        let tracks = env.library.tracks
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicPageHead(
                    title: "Settings",
                    lead: "How Ryotunes plays, your equalizer, your SoundCloud, TIDAL and YouTube Music accounts, what it keeps on this iPhone, and which Ryotunes this is.",
                    facts: [
                        SpecFact(label: "Version", value: version),
                        SpecFact(label: "Songs", value: TimeFormat.count(tracks.count))
                    ]
                )
                .lithicReveal(0)

                // MARK: Playback

                LithicSectionHead(title: "Playback", mark: "01 / 07")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(1)
                LithicSlab {
                    SettingsPlaybackSection(playback: env.playback)
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
                .lithicReveal(1)

                // MARK: Equalizer

                LithicSectionHead(title: "Equalizer", mark: "02 / 07")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(2)
                SettingsEqualizerSection()
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(2)

                // MARK: SoundCloud

                LithicSectionHead(title: "SoundCloud", mark: "03 / 07")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(3)
                SettingsSoundCloudSection()
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(3)

                // MARK: TIDAL

                LithicSectionHead(title: "TIDAL", mark: "04 / 07")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(4)
                SettingsTidalSection()
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(4)

                // MARK: YouTube Music

                LithicSectionHead(title: "YouTube Music", mark: "05 / 07")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(4)
                SettingsYouTubeSection()
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(4)

                // MARK: Library

                LithicSectionHead(title: "Library", mark: "06 / 07")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(4)
                SettingsLibrarySection(tracks: tracks)
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(4)

                // MARK: About

                LithicSectionHead(title: "About", mark: "07 / 07")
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
    }
}

/// Volume, bound straight to `PlaybackController.volume` (0...1, persisted by
/// the controller). The percentage in `label` uses tabular figures.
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
        }
    }
}

/// The five-band equalizer: an enable toggle, the ten built-in presets as a
/// horizontal chip run, one slider per band (60 Hz to 12 kHz, -12...12 dB in
/// half-step moves) with its live gain readout, the preamp readout computed by
/// the active preset, and Reset back to flat. Every edit goes straight to
/// `EqualizerController`, so the sound changes while the thumb moves and the
/// choice is persisted. The caption says honestly where the equalizer applies:
/// local files and progressive streams, while HLS streams play flat on iOS 17.
private struct SettingsEqualizerSection: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    private var settings: EqualizerSettings {
        env.equalizer.settings
    }

    private var bands: [EQBand] {
        Array(settings.bands.prefix(5))
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { env.equalizer.settings.enabled },
            set: { newValue in env.equalizer.setEnabled(newValue) }
        )
    }

    private var currentPresetName: String {
        let name = settings.preset.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Custom" : name
    }

    var body: some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                LithicSettingRow(
                    title: "Equalizer",
                    detail: "Five bands with ten presets."
                ) {
                    Toggle("Equalizer", isOn: enabledBinding)
                        .labelsHidden()
                        .toggleStyle(LithicToggleStyle())
                        .accessibilityLabel(Text("Equalizer"))
                }
                LithicHairline(color: theme.colors.vein)
                presetRow
                bandSliders
                preampRow
                LithicHairline(color: theme.colors.vein)
                LithicText(
                    "Equalizer applies to local files and progressive streams. HLS streams play flat on iOS 17.",
                    role: .caption,
                    color: theme.colors.fg3
                )
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Presets

    private var presetRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText("Preset", role: .monoSm, color: theme.colors.fg3, tracking: 1.2, uppercase: true, lineLimit: 1)
                Spacer(minLength: 8)
                LithicText(currentPresetName, role: .monoSm, color: theme.colors.fg2, tracking: 1.0, lineLimit: 1)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LithicMetrics.chipGap) {
                    ForEach(EqualizerSettings.builtInPresets, id: \.name) { preset in
                        LithicChip(title: preset.name, isOn: settings.preset == preset.name) {
                            env.equalizer.applyPreset(preset.name)
                            LithicHaptics.select()
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    // MARK: Bands

    private var bandSliders: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(bands.enumerated()), id: \.offset) { pair in
                EqualizerBandRow(index: pair.offset, band: pair.element)
                    .padding(.top, pair.offset == 0 ? 0 : 4)
            }
        }
    }

    // MARK: Preamp and reset

    private var preampRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                preampReadout
                Spacer(minLength: 8)
                resetButton
            }
            VStack(alignment: .leading, spacing: 4) {
                preampReadout
                resetButton
            }
        }
    }

    private var preampReadout: some View {
        LithicText(EqualizerFormat.preamp(settings.preamp), role: .label, color: theme.colors.fg2, lineLimit: 1)
    }

    private var resetButton: some View {
        LithicPlaqueButton(
            title: "Reset",
            systemImage: "arrow.counterclockwise",
            tier: .line,
            size: .small
        ) {
            env.equalizer.reset()
            LithicHaptics.select()
        }
        .accessibilityHint(Text("Returns the equalizer to flat and turns it off"))
    }
}

/// One equalizer band: its frequency label and live gain readout over a
/// `LithicSlider` from -12 to +12 dB. Moves snap to half decibels and go
/// straight to `EqualizerController.setBandGain(at:to:)`; VoiceOver reads the
/// gain ("+3 dB") instead of a percentage.
private struct EqualizerBandRow: View {
    let index: Int
    let band: EQBand

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    private var frequencyText: String {
        EqualizerFormat.frequency(band.frequency)
    }

    private var gainBinding: Binding<Double> {
        Binding(
            get: {
                let all = env.equalizer.settings.bands
                return index < all.count ? all[index].gain : band.gain
            },
            set: { newValue in
                let stepped = (newValue * 2).rounded() / 2
                env.equalizer.setBandGain(at: index, to: min(max(stepped, -12), 12))
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText(frequencyText, role: .label, color: theme.colors.fg2, lineLimit: 1)
                Spacer(minLength: 8)
                LithicText(EqualizerFormat.gain(band.gain), role: .mono, color: theme.colors.fg3, tracking: 0.4, lineLimit: 1)
            }
            LithicSlider(
                value: gainBinding,
                range: -12...12,
                label: "\(frequencyText) gain",
                step: 0.5,
                valueText: { gain in EqualizerFormat.gain(gain) }
            )
        }
    }
}

/// Number formatting for the equalizer controls: frequencies as "60 Hz",
/// "250 Hz", "1 kHz", "4 kHz" or "12 kHz"; gains as "+3 dB", "-3.5 dB" or
/// "0 dB" (with a typographic minus); the preamp as "Preamp −6.0 dB".
private enum EqualizerFormat {
    static func frequency(_ hz: Double) -> String {
        guard hz.isFinite, hz > 0 else { return "0 Hz" }
        if hz >= 1000 {
            let khz = hz / 1000
            if abs(khz - khz.rounded()) < 0.05 {
                return "\(Int(khz.rounded())) kHz"
            }
            return String(format: "%.1f kHz", khz)
        }
        return "\(Int(hz.rounded())) Hz"
    }

    static func gain(_ gain: Double) -> String {
        guard gain.isFinite else { return "0 dB" }
        let value = (gain * 10).rounded() / 10
        if abs(value) < 0.05 { return "0 dB" }
        let sign = value > 0 ? "+" : "−"
        let magnitude = abs(value)
        if abs(magnitude - magnitude.rounded()) < 0.05 {
            return "\(sign)\(Int(magnitude.rounded())) dB"
        }
        return String(format: "%@%.1f dB", sign, magnitude)
    }

    static func preamp(_ value: Double) -> String {
        guard value.isFinite else { return "Preamp 0.0 dB" }
        let rounded = (value * 10).rounded() / 10
        if abs(rounded) < 0.05 { return "Preamp 0.0 dB" }
        let sign = rounded > 0 ? "+" : "−"
        return String(format: "Preamp %@%.1f dB", sign, abs(rounded))
    }
}

/// The Library slab: real song count, total time, the downloads summary
/// ("3 tracks · 24.1 MB" or "No downloads yet"), where files live, and a
/// dangerLine "Remove all downloads" plaque that asks in a Lithic confirm
/// before clearing the downloaded files. A failure raises a Lithic dialog;
/// success raises a placard. The plaque only shows while there is something
/// to remove.
private struct SettingsLibrarySection: View {
    let tracks: [Track]

    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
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
                if !downloads.isEmpty {
                    HStack(spacing: 8) {
                        LithicPlaqueButton(
                            title: "Remove all downloads",
                            systemImage: "trash",
                            tier: .dangerLine,
                            size: .small
                        ) {
                            confirmRemoveAll()
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    @MainActor
    private func confirmRemoveAll() {
        let count = downloads.count
        guard count > 0 else { return }
        let downloadsManager = env.downloads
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
