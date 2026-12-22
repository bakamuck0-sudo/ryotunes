import SwiftUI
import Foundation

/// A playlist or album page pushed from a Home shelf (or from an artist's
/// shelves): a small Lithic head with a back chevron, the cover beside the
/// title and spec strip, a gold "Play all" plaque, and the tracks as
/// `LithicTrackRow`s that play the page from the tapped row. Loading, error
/// (with retry), unavailable-provider and empty states are all honest.
struct PlaylistDetailView: View {
    let providerID: ProviderID
    let playlistID: String
    let fallbackTitle: String
    let fallbackThumbnail: URL?
    var isAlbum: Bool = false

    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var phase: Phase = .loading
    @State private var reloadToken = 0

    private enum Phase: Equatable {
        case loading
        case loaded(PlaylistPage)
        case failed(String)
        case unavailable
    }

    private var kindTitle: String { isAlbum ? "Album" : "Playlist" }
    private var kindWord: String { isAlbum ? "album" : "playlist" }
    private var providerName: String { BrowseCopy.providerName(providerID) }

    private var loadedPage: PlaylistPage? {
        if case .loaded(let page) = phase { return page }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicDetailBar(section: kindTitle, provider: providerID) {
                    dismiss()
                }
                header
                    .padding(.top, 4)
                content
                    .padding(.top, LithicMetrics.headerBottom)
                LithicColophon(pageID: isAlbum ? "album" : "playlist")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 4)
            .padding(.bottom, LithicMetrics.pageInset)
        }
        .lithicPaperBackground()
        .task(id: reloadToken) {
            await load()
        }
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: phase)
    }

    // MARK: Head

    private var header: some View {
        LithicDetailHead(
            thumbnailURL: loadedPage?.thumbnailURL ?? fallbackThumbnail,
            kicker: kindTitle,
            title: loadedPage?.title ?? fallbackTitle,
            subtitle: loadedPage?.subtitle,
            facts: headerFacts
        )
    }

    private var headerFacts: [SpecFact] {
        guard let page = loadedPage else { return [] }
        let total = page.tracks.reduce(0) { $0 + $1.duration }
        return [
            SpecFact(label: "Tracks", value: TimeFormat.count(page.tracks.count)),
            SpecFact(label: "Time", value: TimeFormat.total(total))
        ]
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            LithicLoadSlab(
                title: "Loading \(kindWord)",
                detail: "Asking \(providerName) for the track list."
            )
        case .unavailable:
            LithicErrorSlab(
                title: "\(providerName) is not available",
                message: "This iPhone has no \(providerName) source to ask. Your library still plays."
            )
        case .failed(let message):
            LithicErrorSlab(
                title: "Could not load this \(kindWord)",
                message: message,
                onRetry: { retry() }
            )
        case .loaded(let page):
            if page.tracks.isEmpty {
                EmptyState(
                    systemImage: isAlbum ? "square.stack" : "music.note.list",
                    title: "This \(kindWord) is empty",
                    message: "There are no tracks in this \(kindWord) to play yet."
                )
            } else {
                loadedContent(page)
            }
        }
    }

    @ViewBuilder
    private func loadedContent(_ page: PlaylistPage) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                LithicPlaqueButton(
                    title: "Play all",
                    systemImage: "play.fill",
                    tier: .gold,
                    size: .regular
                ) {
                    env.playback.play(tracks: page.tracks, startingAt: 0)
                    LithicHaptics.tap()
                }
                .accessibilityHint(Text("Plays every track in this \(kindWord) from the start"))
                Spacer(minLength: 0)
            }

            LithicSectionHead(title: "Tracks", mark: LithicOrdinal.mark(1, of: 1))
                .padding(.top, LithicMetrics.headerBottom)

            LithicSlab(inset: 0) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(page.tracks.enumerated()), id: \.element.id) { pair in
                        LithicTrackRow(
                            track: pair.element,
                            index: pair.offset,
                            tracks: page.tracks,
                            isLast: pair.offset == page.tracks.count - 1
                        )
                    }
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    // MARK: Load

    @MainActor
    private func load() async {
        phase = .loading
        guard let provider = env.providers.provider(for: providerID) else {
            phase = .unavailable
            return
        }
        do {
            let page = try await provider.playlist(id: playlistID)
            guard !Task.isCancelled else { return }
            phase = .loaded(page)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            phase = .failed(BrowseCopy.errorMessage(for: error, provider: providerID))
        }
    }

    @MainActor
    private func retry() {
        reloadToken &+= 1
    }
}
