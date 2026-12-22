import SwiftUI
import Foundation

/// An artist page pushed from a Home shelf: the artist's picture and name, a
/// gold "Play top songs" plaque, the top tracks as `LithicTrackRow`s, and
/// albums and playlists as shelves of `LithicBrowseCard`s that push their own
/// page through `onOpen`. Loading, error (with retry), unavailable-provider
/// and empty states are honest.
struct ArtistDetailView: View {
    let providerID: ProviderID
    let artistID: String
    let fallbackName: String
    let fallbackThumbnail: URL?
    let onOpen: (BrowseItem) -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var phase: Phase = .loading
    @State private var reloadToken = 0

    private enum Phase: Equatable {
        case loading
        case loaded(ArtistPage)
        case failed(String)
        case unavailable
    }

    private enum ArtistSection: Identifiable {
        case topSongs([Track])
        case albums([BrowseItem])
        case playlists([BrowseItem])

        var id: String {
            switch self {
            case .topSongs: return "topSongs"
            case .albums: return "albums"
            case .playlists: return "playlists"
            }
        }
    }

    private var providerName: String { BrowseCopy.providerName(providerID) }

    private var loadedPage: ArtistPage? {
        if case .loaded(let page) = phase { return page }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicDetailBar(section: "Artist", provider: providerID) {
                    dismiss()
                }
                header
                    .padding(.top, 4)
                content
                    .padding(.top, LithicMetrics.headerBottom)
                LithicColophon(pageID: "artist")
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
            kicker: "Artist",
            title: loadedPage?.name ?? fallbackName,
            facts: headerFacts
        )
    }

    private var headerFacts: [SpecFact] {
        guard let page = loadedPage else { return [] }
        return [
            SpecFact(label: "Top songs", value: TimeFormat.count(page.topTracks.count)),
            SpecFact(label: "Albums", value: TimeFormat.count(page.albums.count)),
            SpecFact(label: "Playlists", value: TimeFormat.count(page.playlists.count))
        ]
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            LithicLoadSlab(
                title: "Loading artist",
                detail: "Asking \(providerName) for songs, albums and playlists."
            )
        case .unavailable:
            LithicErrorSlab(
                title: "\(providerName) is not available",
                message: "This iPhone has no \(providerName) source to ask. Your library still plays."
            )
        case .failed(let message):
            LithicErrorSlab(
                title: "Could not load this artist",
                message: message,
                onRetry: { retry() }
            )
        case .loaded(let page):
            loadedBody(page)
        }
    }

    @ViewBuilder
    private func loadedBody(_ page: ArtistPage) -> some View {
        let artistSections = sections(for: page)
        if artistSections.isEmpty {
            EmptyState(
                systemImage: "person",
                title: "Nothing here yet",
                message: "\(page.name) has no songs, albums or playlists on \(providerName) right now."
            )
        } else {
            loadedContent(page: page, sections: artistSections)
        }
    }

    private func sections(for page: ArtistPage) -> [ArtistSection] {
        var result: [ArtistSection] = []
        if !page.topTracks.isEmpty { result.append(.topSongs(page.topTracks)) }
        if !page.albums.isEmpty { result.append(.albums(page.albums)) }
        if !page.playlists.isEmpty { result.append(.playlists(page.playlists)) }
        return result
    }

    @ViewBuilder
    private func loadedContent(page: ArtistPage, sections: [ArtistSection]) -> some View {
        let total = sections.count
        VStack(alignment: .leading, spacing: 0) {
            if !page.topTracks.isEmpty {
                HStack(spacing: 8) {
                    LithicPlaqueButton(
                        title: "Play top songs",
                        systemImage: "play.fill",
                        tier: .gold,
                        size: .regular
                    ) {
                        env.playback.play(tracks: page.topTracks, startingAt: 0)
                        LithicHaptics.tap()
                    }
                    .accessibilityHint(Text("Plays the top songs of \(page.name) from the start"))
                    Spacer(minLength: 0)
                }
                .padding(.bottom, LithicMetrics.headerBottom)
            }
            ForEach(Array(sections.enumerated()), id: \.element.id) { pair in
                sectionView(pair.element, mark: LithicOrdinal.mark(pair.offset + 1, of: total))
                    .padding(.top, pair.offset == 0 ? 0 : LithicMetrics.headerBottom)
            }
        }
    }

    @ViewBuilder
    private func sectionView(_ section: ArtistSection, mark: String) -> some View {
        switch section {
        case .topSongs(let tracks):
            VStack(alignment: .leading, spacing: 0) {
                LithicSectionHead(title: "Top songs", mark: mark)
                LithicSlab(inset: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { pair in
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
        case .albums(let items):
            LithicBrowseShelf(title: "Albums", mark: mark, items: items, onSelect: { item in onOpen(item) })
        case .playlists(let items):
            LithicBrowseShelf(title: "Playlists", mark: mark, items: items, onSelect: { item in onOpen(item) })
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
            let page = try await provider.artist(id: artistID)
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
