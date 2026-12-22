import SwiftUI
import Foundation

// MARK: - Smart playlist catalog

/// One of the three history-backed smart playlists: its fixed id from
/// `HistoryStore`, the title and short card line the Library shows, the glyph
/// on its card, the lead sentence under its page title, and the honest line
/// it shows while there is nothing to list yet.
struct SmartPlaylistInfo: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let cardSubtitle: String
    let symbol: String
    let lead: String
    let emptyMessage: String
}

/// The smart playlists in display order: On Repeat, Recently Played,
/// Rediscover. Ids come from `HistoryStore` so the store and the UI cannot
/// drift apart.
enum SmartPlaylistCatalog {
    static let all: [SmartPlaylistInfo] = [
        SmartPlaylistInfo(
            id: HistoryStore.onRepeatPlaylistID,
            title: "On Repeat",
            cardSubtitle: "Top plays",
            symbol: "repeat",
            lead: "Your most played songs from the last 30 days.",
            emptyMessage: "Play songs for at least half their length and your most played ones show up here."
        ),
        SmartPlaylistInfo(
            id: HistoryStore.recentlyPlayedPlaylistID,
            title: "Recently Played",
            cardSubtitle: "Last 7 days",
            symbol: "clock.arrow.circlepath",
            lead: "Songs you played in the last 7 days, newest first.",
            emptyMessage: "Play a song for at least half its length and it will show up here."
        ),
        SmartPlaylistInfo(
            id: HistoryStore.rediscoverPlaylistID,
            title: "Rediscover",
            cardSubtitle: "1 to 2 weeks ago",
            symbol: "sparkles",
            lead: "Songs you last played one to two weeks ago, oldest first.",
            emptyMessage: "Songs you last played one to two weeks ago show up here."
        )
    ]

    static func info(for id: String) -> SmartPlaylistInfo? {
        all.first { $0.id == id }
    }
}

// MARK: - Smart playlist page

/// A smart playlist page pushed inside Library's stack: the title, lead and
/// facts from the tracks `env.history` returns for the chosen smart id, a gold
/// "Play all" plaque, and the songs as `LithicTrackRow`s that play the list
/// from the tapped row. The list is derived from play history, so there is no
/// rename, delete or reorder; the empty state says how a song gets in. The
/// read is a synchronous local SQLite query on appear.
struct SmartPlaylistView: View {
    let smartID: String
    let title: String

    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var tracks: [Track] = []
    @State private var hasLoaded = false

    private var info: SmartPlaylistInfo? {
        SmartPlaylistCatalog.info(for: smartID)
    }

    private var displayTitle: String {
        info?.title ?? title
    }

    private var lead: String {
        info?.lead ?? "Songs from your listening history."
    }

    private var emptyMessage: String {
        info?.emptyMessage ?? "Play a song for at least half its length and it will show up here."
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicDetailBar(section: "Smart playlist", provider: .local) {
                    dismiss()
                }
                header
                    .padding(.top, 4)
                if hasLoaded {
                    content
                        .padding(.top, LithicMetrics.headerBottom)
                }
                LithicColophon(pageID: "smart playlist")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 4)
            .padding(.bottom, LithicMetrics.pageInset)
        }
        .lithicPaperBackground()
        .task {
            reload()
        }
    }

    // MARK: Head

    private var header: some View {
        LithicDetailHead(
            thumbnailURL: nil,
            kicker: "Smart playlist",
            title: displayTitle,
            subtitle: lead,
            facts: headerFacts
        )
    }

    private var headerFacts: [SpecFact] {
        guard hasLoaded else { return [] }
        let total = tracks.reduce(0) { $0 + $1.duration }
        return [
            SpecFact(label: "Songs", value: TimeFormat.count(tracks.count)),
            SpecFact(label: "Time", value: TimeFormat.total(total))
        ]
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        if tracks.isEmpty {
            EmptyState(
                systemImage: info?.symbol ?? "sparkles",
                title: "Nothing here yet",
                message: emptyMessage
            )
            .padding(.top, LithicMetrics.sectionTitleGap)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    LithicPlaqueButton(
                        title: "Play all",
                        systemImage: "play.fill",
                        tier: .gold,
                        size: .regular
                    ) {
                        env.playback.play(tracks: tracks, startingAt: 0)
                        LithicHaptics.tap()
                    }
                    .accessibilityHint(Text("Plays every song in \(displayTitle) from the start"))
                    Spacer(minLength: 0)
                }
                LithicSectionHead(title: "Songs", mark: LithicOrdinal.mark(1, of: 1))
                    .padding(.top, LithicMetrics.headerBottom)
                LithicSlab(inset: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.offset) { pair in
                            LithicTrackRow(
                                track: pair.element,
                                index: pair.offset,
                                tracks: tracks,
                                isLast: pair.offset == tracks.count - 1
                            )
                        }
                    }
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            }
        }
    }

    // MARK: Load

    @MainActor
    private func reload() {
        tracks = env.history.tracks(forSmartID: smartID) ?? []
        hasLoaded = true
    }
}
