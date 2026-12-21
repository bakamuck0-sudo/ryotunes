import SwiftUI

/// Settings for pass 1: only what is real. Volume bound to the playback
/// controller, the library's actual counts, and the app's own facts with a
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
                    lead: "How Ryotunes plays, what it keeps on this iPhone, and which Ryotunes this is.",
                    facts: [
                        SpecFact(label: "Version", value: version),
                        SpecFact(label: "Songs", value: TimeFormat.count(tracks.count))
                    ]
                )
                .lithicReveal(0)

                // MARK: Playback

                LithicSectionHead(title: "Playback", mark: "01 / 03")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(1)
                LithicSlab {
                    SettingsPlaybackSection(playback: env.playback)
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
                .lithicReveal(1)

                // MARK: Library

                LithicSectionHead(title: "Library", mark: "02 / 03")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(2)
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
                .lithicReveal(2)

                // MARK: About

                LithicSectionHead(title: "About", mark: "03 / 03")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(3)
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
                .lithicReveal(3)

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
