import SwiftUI

/// The Home cover: the name, what is playing (or an honest note that nothing
/// is), and what lives on this iPhone. Everything shown is read from the
/// environment; nothing is invented.
struct HomeView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    let onOpenNowPlaying: () -> Void
    let onOpenLibrary: () -> Void

    var body: some View {
        let tracks = env.library.tracks
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicPageHead(
                    title: "Ryotunes",
                    lead: "Your music on this iPhone, ready when you are.",
                    facts: [
                        SpecFact(label: "Songs", value: TimeFormat.count(tracks.count)),
                        SpecFact(label: "Queue", value: TimeFormat.count(env.playback.queue.count)),
                        SpecFact(label: "Source", value: "Local")
                    ]
                )
                .lithicReveal(0)

                LithicSectionHead(title: "Now playing", mark: "01 / 02")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(1)
                HomeNowPlayingCard(onOpen: onOpenNowPlaying, onOpenLibrary: onOpenLibrary)
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(1)

                LithicSectionHead(title: "On this iPhone", mark: "02 / 02")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(2)
                LithicSlab {
                    VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                        LithicFacts(rows: [
                            LithicFact(label: "Songs", value: TimeFormat.count(tracks.count)),
                            LithicFact(label: "Listening time", value: TimeFormat.total(tracks.reduce(0) { $0 + $1.duration })),
                            LithicFact(label: "Kept on", value: "This iPhone"),
                            LithicFact(label: "Sources", value: "Local files")
                        ])
                        LithicHairline(color: theme.colors.vein)
                        HStack {
                            LithicPlaqueButton(
                                title: "Open library",
                                systemImage: "music.note.list",
                                tier: .quiet,
                                size: .small,
                                action: onOpenLibrary
                            )
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
                .lithicReveal(2)

                LithicColophon(pageID: "home")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 8)
            .padding(.bottom, LithicMetrics.pageInset)
        }
    }
}

/// The Home card: a slab holding the loaded track with its cover, title,
/// artists, a gold play/pause plaque and a 2 pt progress blade at its foot,
/// or, when nothing is loaded, a plain note with a way into the library.
private struct HomeNowPlayingCard: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    let onOpen: () -> Void
    let onOpenLibrary: () -> Void

    var body: some View {
        if let track = env.playback.current {
            let duration = env.playback.duration > 0 ? env.playback.duration : track.duration
            let fraction: CGFloat = duration > 0 ? CGFloat(min(max(env.playback.position / duration, 0), 1)) : 0
            LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                    HStack(spacing: LithicMetrics.sectionTitleGap) {
                        Button(action: onOpen) {
                            HStack(spacing: LithicMetrics.sectionTitleGap) {
                                ArtworkView(thumbnailURL: track.thumbnailURL, side: 56, cut: LithicCut.mid)
                                VStack(alignment: .leading, spacing: 2) {
                                    LithicText(track.title, role: .row, color: theme.colors.fg, lineLimit: 1)
                                    LithicText(track.artistLine, role: .detail, color: theme.colors.fg2, lineLimit: 1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Open now playing for \(track.title)"))

                        PlayPauseButton(isPlaying: env.playback.isPlaying, side: 44, glyphSize: 17) {
                            env.playback.togglePlayPause()
                            LithicHaptics.tap()
                        }
                    }
                    BladeBar(
                        fraction: fraction,
                        height: LithicMetrics.bladeThickness,
                        trackColor: theme.colors.field,
                        bladeColor: theme.colors.sel
                    )
                }
            }
        } else {
            LithicSlab {
                VStack(alignment: .leading, spacing: 0) {
                    LithicText("Nothing playing yet", role: .row, color: theme.colors.fg)
                    LithicText("Choose a song in your library and it plays here.", role: .detail, color: theme.colors.fg2)
                        .padding(.top, 2)
                    HStack {
                        LithicPlaqueButton(
                            title: "Open library",
                            systemImage: "music.note.list",
                            tier: .line,
                            size: .small,
                            action: onOpenLibrary
                        )
                        Spacer(minLength: 0)
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                }
            }
        }
    }
}
