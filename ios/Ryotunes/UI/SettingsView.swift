import SwiftUI

/// Settings: only what is real. Volume bound to the playback controller, the
/// SoundCloud account that unlocks likes and personal playlists, the library's
/// actual counts, and the app's own facts with a colophon in the Lithic voice.
/// No switches that do nothing.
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
                    lead: "How Ryotunes plays, your SoundCloud account, what it keeps on this iPhone, and which Ryotunes this is.",
                    facts: [
                        SpecFact(label: "Version", value: version),
                        SpecFact(label: "Songs", value: TimeFormat.count(tracks.count))
                    ]
                )
                .lithicReveal(0)

                // MARK: Playback

                LithicSectionHead(title: "Playback", mark: "01 / 04")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(1)
                LithicSlab {
                    SettingsPlaybackSection(playback: env.playback)
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
                .lithicReveal(1)

                // MARK: SoundCloud

                LithicSectionHead(title: "SoundCloud", mark: "02 / 04")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(2)
                SettingsSoundCloudSection()
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(2)

                // MARK: Library

                LithicSectionHead(title: "Library", mark: "03 / 04")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(3)
                LithicSlab {
                    VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                        LithicFacts(rows: [
                            LithicFact(label: "Songs", value: TimeFormat.count(tracks.count)),
                            LithicFact(label: "Time", value: TimeFormat.total(tracks.reduce(0) { $0 + $1.duration })),
                            LithicFact(label: "Kept on", value: "This iPhone"),
                            LithicFact(label: "Sources", value: "Local files")
                        ])
                        LithicHairline(color: theme.colors.vein)
                        LithicText(
                            "Imported files are copied into Ryotunes' own folder on this iPhone.",
                            role: .caption,
                            color: theme.colors.fg3
                        )
                    }
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
                .lithicReveal(3)

                // MARK: About

                LithicSectionHead(title: "About", mark: "04 / 04")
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
