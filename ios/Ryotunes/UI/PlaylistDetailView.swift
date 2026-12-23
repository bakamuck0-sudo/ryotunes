import SwiftUI
import Foundation

/// A playlist or album page pushed from a Home shelf (or from an artist's
/// shelves): a small Lithic head with a back chevron, the cover beside the
/// title and spec strip, a gold "Play all" plaque, and the tracks as
/// `LithicTrackRow`s that play the page from the tapped row. Loading, error
/// (with retry), unavailable-provider and empty states are all honest.
///
/// Pass 8 adds the YouTube Music actions: a signed-in YouTube playlist's rows
/// offer "Remove from playlist" (when the row carries a `setVideoID`), and a
/// signed-in YouTube album's page offers a "Save album" / "Saved" plaque that
/// toggles `AlbumSaver.setAlbumSaved`. The saved state starts from
/// `provider.library()` best-effort.
struct PlaylistDetailView: View {
    let providerID: ProviderID
    let playlistID: String
    let fallbackTitle: String
    let fallbackThumbnail: URL?
    var isAlbum: Bool = false

    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var phase: Phase = .loading
    @State private var reloadToken = 0
    @State private var removingTrackIDs: Set<String> = []
    @State private var albumSaved = false
    @State private var savingAlbum = false
    @State private var albumSaveTouched = false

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

    private var youtubeEditor: (any PlaylistEditor)? {
        env.providers.provider(for: .youtube) as? any PlaylistEditor
    }

    private var canEditYouTubePlaylist: Bool {
        providerID == .youtube && env.youtubeAuth.isSignedIn && !isAlbum
    }

    private var canSaveAlbum: Bool {
        guard isAlbum, providerID == .youtube, env.youtubeAuth.isSignedIn else { return false }
        return (env.providers.provider(for: .youtube) as? any AlbumSaver) != nil
    }

    private func canRemove(_ track: Track) -> Bool {
        guard canEditYouTubePlaylist, youtubeEditor != nil else { return false }
        guard let setVideoID = track.setVideoID, !setVideoID.isEmpty else { return false }
        return true
    }

    private func removeAction(for track: Track) -> (() -> Void)? {
        guard canRemove(track) else { return nil }
        return { removeFromPlaylist(track) }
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
            HStack(spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        playAllButton(page)
                        if canSaveAlbum {
                            saveAlbumButton
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        playAllButton(page)
                        if canSaveAlbum {
                            saveAlbumButton
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            LithicSectionHead(title: "Tracks", mark: LithicOrdinal.mark(1, of: 1))
                .padding(.top, LithicMetrics.headerBottom)

            LithicSlab(inset: 0) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(page.tracks.enumerated()), id: \.offset) { pair in
                        LithicTrackRow(
                            track: pair.element,
                            index: pair.offset,
                            tracks: page.tracks,
                            isLast: pair.offset == page.tracks.count - 1,
                            onRemoveFromPlaylist: removeAction(for: pair.element)
                        )
                    }
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private func playAllButton(_ page: PlaylistPage) -> some View {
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
    }

    private var saveAlbumButton: some View {
        LithicPlaqueButton(
            title: albumSaved ? "Saved" : "Save album",
            systemImage: albumSaved ? "heart.fill" : "heart",
            tier: albumSaved ? .on : .line,
            size: .small,
            busy: savingAlbum
        ) {
            toggleAlbumSaved()
        }
        .accessibilityLabel(Text(albumSaved ? "Saved" : "Save album"))
        .accessibilityValue(Text(albumSaved ? "In your YouTube Music library" : ""))
        .accessibilityHint(Text(albumSaveHint))
    }

    private var albumSaveHint: String {
        if albumSaved {
            return "Removes this album from your YouTube Music library"
        }
        return "Adds this album to your YouTube Music library"
    }

    // MARK: Actions

    @MainActor
    private func removeFromPlaylist(_ track: Track) {
        guard !removingTrackIDs.contains(track.id) else { return }
        guard let editor = youtubeEditor, let setVideoID = track.setVideoID, !setVideoID.isEmpty else { return }
        removingTrackIDs.insert(track.id)
        let title = track.title
        let playlist = playlistID
        let overlayCenter = overlays
        Task { @MainActor in
            defer { removingTrackIDs.remove(track.id) }
            do {
                try await editor.removeFromPlaylist(
                    playlistID: playlist,
                    trackID: track.id,
                    setVideoID: setVideoID
                )
                guard !Task.isCancelled else { return }
                overlayCenter.showPlacard("Removed “\(title)” from the playlist")
                await reloadPageSilently()
            } catch {
                if error is CancellationError { return }
                overlayCenter.present(LithicDialogModel(
                    title: "Could not remove “\(title)”",
                    message: ProviderActionCopy.message(for: error, provider: .youtube),
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
        }
    }

    @MainActor
    private func reloadPageSilently() async {
        guard let provider = env.providers.provider(for: providerID) else { return }
        do {
            let page = try await provider.playlist(id: playlistID)
            guard !Task.isCancelled else { return }
            phase = .loaded(page)
        } catch {
            // Leave the page as it stands; reopening asks the provider again.
        }
    }

    @MainActor
    private func refreshAlbumSavedState() async {
        guard canSaveAlbum,
              !albumSaveTouched,
              !savingAlbum,
              let provider = env.providers.provider(for: .youtube),
              (provider as? any AlbumSaver) != nil else { return }
        guard let snapshot = try? await provider.library() else { return }
        guard !Task.isCancelled, !albumSaveTouched, !savingAlbum else { return }
        let target = Self.normalizedPlaylistID(playlistID)
        albumSaved = snapshot.albums.contains { item in
            Self.normalizedPlaylistID(item.id) == target
        }
    }

    @MainActor
    private func toggleAlbumSaved() {
        guard !savingAlbum else { return }
        guard let saver = env.providers.provider(for: .youtube) as? any AlbumSaver else { return }
        let next = !albumSaved
        albumSaveTouched = true
        savingAlbum = true
        LithicHaptics.select()
        let overlayCenter = overlays
        let albumID = playlistID
        Task { @MainActor in
            defer { savingAlbum = false }
            do {
                try await saver.setAlbumSaved(albumID: albumID, saved: next)
                guard !Task.isCancelled else { return }
                albumSaved = next
                overlayCenter.showPlacard(next ? "Saved to library" : "Removed from your library")
            } catch {
                if error is CancellationError { return }
                overlayCenter.present(LithicDialogModel(
                    title: next ? "Could not save the album" : "Could not remove the album",
                    message: ProviderActionCopy.message(for: error, provider: .youtube),
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
        }
    }

    private static func normalizedPlaylistID(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("VL") {
            return String(trimmed.dropFirst(2))
        }
        return trimmed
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
            if canSaveAlbum {
                Task { @MainActor in
                    await refreshAlbumSavedState()
                }
            }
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
