import SwiftUI
import Foundation

// MARK: - Route destination

/// The page a `RemoteRoute` pushes inside the Computer place's stack: a
/// remote playlist or album page, or a remote artist page whose section cards
/// route back through `onOpen`. The system navigation bar is hidden; each
/// page draws `LithicDetailBar` as its own chrome and calls `dismiss()`.
struct RemoteRouteDestination: View {
    let route: RemoteRoute
    let onOpen: (RemoteRoute) -> Void

    var body: some View {
        switch route {
        case .playlist(let id, let title, let thumbnail, let isAlbum):
            RemotePlaylistDetailView(
                playlistID: id,
                fallbackTitle: title,
                fallbackThumbnail: thumbnail,
                isAlbum: isAlbum
            )
            .toolbar(.hidden, for: .navigationBar)
        case .artist(let id, let title, let thumbnail):
            RemoteArtistDetailView(
                artistID: id,
                fallbackName: title,
                fallbackThumbnail: thumbnail,
                onOpen: onOpen
            )
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

// MARK: - Remote playlist and album page

/// A playlist or album page on the computer: the cover beside the title and
/// spec strip, a gold "Play all" plaque, and the tracks as `RemoteTrackRow`s
/// that play on the computer from the tapped row. Album pages also offer the
/// best-effort "Save album" / "Saved" plaque via `setAlbumSaved` when the page
/// or its id marks it as a library-editable album. Loading, error (with
/// retry) and empty states are honest.
struct RemotePlaylistDetailView: View {
    let playlistID: String
    let fallbackTitle: String
    let fallbackThumbnail: String?
    let isAlbum: Bool

    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var phase: Phase = .loading
    @State private var reloadToken = 0
    @State private var playingAll = false
    @State private var albumSaved = false
    @State private var savingAlbum = false
    @State private var albumSaveTouched = false

    private enum Phase: Equatable {
        case loading
        case loaded(RemotePlaylistPage)
        case failed(String)
    }

    private var kindTitle: String { isAlbum ? "Album" : "Playlist" }
    private var kindWord: String { isAlbum ? "album" : "playlist" }

    private var computerName: String {
        RemoteCopy.computerName(env.remote.computerName)
    }

    private var loadedPage: RemotePlaylistPage? {
        if case .loaded(let page) = phase { return page }
        return nil
    }

    private var headerTitle: String {
        if let page = loadedPage {
            if let title = page.title, !title.isEmpty { return title }
            return kindTitle
        }
        return fallbackTitle
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicDetailBar(section: kindTitle, provider: nil) {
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
        let page = loadedPage
        let thumbnail = page?.artworkURL
            ?? RemoteCopy.thumbnailURL(page?.displayThumbnail ?? fallbackThumbnail)
        return LithicDetailHead(
            thumbnailURL: thumbnail,
            kicker: kindTitle,
            title: headerTitle,
            subtitle: page?.displaySubtitle,
            facts: headerFacts
        )
    }

    private var headerFacts: [SpecFact] {
        guard let page = loadedPage else { return [] }
        let total = page.items.reduce(0) { $0 + $1.durationSeconds }
        return [
            SpecFact(label: "Tracks", value: TimeFormat.count(page.items.count)),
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
                detail: "Asking \(computerName) for the track list."
            )
        case .failed(let message):
            LithicErrorSlab(
                title: "Could not load this \(kindWord)",
                message: message,
                onRetry: { reloadToken &+= 1 }
            )
        case .loaded(let page):
            if page.items.isEmpty {
                EmptyState(
                    systemImage: isAlbum ? "square.stack" : "music.note.list",
                    title: "This \(kindWord) is empty",
                    message: "There are no tracks in this \(kindWord) to play on \(computerName) yet."
                )
            } else {
                loadedContent(page)
            }
        }
    }

    @ViewBuilder
    private func loadedContent(_ page: RemotePlaylistPage) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        playAllButton(page)
                        if canSaveAlbum(page) {
                            saveAlbumButton
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        playAllButton(page)
                        if canSaveAlbum(page) {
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
                    ForEach(Array(page.items.enumerated()), id: \.offset) { pair in
                        RemoteTrackRow(
                            track: pair.element,
                            index: pair.offset,
                            isLast: pair.offset == page.items.count - 1,
                            onPlay: { playFrom(page, at: pair.offset) },
                            onPlayNext: {
                                Task { @MainActor in
                                    await RemoteActions.playNext(
                                        env: env,
                                        overlays: overlays,
                                        track: pair.element,
                                        computerName: computerName
                                    )
                                }
                            },
                            onAddToQueue: {
                                Task { @MainActor in
                                    await RemoteActions.addToQueue(
                                        env: env,
                                        overlays: overlays,
                                        track: pair.element,
                                        computerName: computerName
                                    )
                                }
                            },
                            onStartRadio: {
                                Task { @MainActor in
                                    await RemoteActions.startRadio(
                                        env: env,
                                        overlays: overlays,
                                        track: pair.element,
                                        computerName: computerName
                                    )
                                }
                            }
                        )
                    }
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private func playAllButton(_ page: RemotePlaylistPage) -> some View {
        LithicPlaqueButton(
            title: "Play all",
            systemImage: "play.fill",
            tier: .gold,
            size: .regular,
            busy: playingAll
        ) {
            playAll(page)
        }
        .accessibilityHint(Text("Plays every track in this \(kindWord) on \(computerName) from the start"))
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
        .accessibilityValue(Text(albumSaved ? "In the computer's library" : ""))
        .accessibilityHint(Text(albumSaved ? "Removes this album from the computer's library" : "Adds this album to the computer's library"))
    }

    // MARK: Album save eligibility

    /// Albums expose the save toggle when the page marks the account's access
    /// (`owned` or an editable sort menu) or when the id is a YouTube Music
    /// album (where YouTube does not always state ownership). The call is
    /// best-effort: the computer's error is shown if it cannot save.
    private func canSaveAlbum(_ page: RemotePlaylistPage) -> Bool {
        guard isAlbum else { return false }
        if page.owned || (page.sortMenu?.editable ?? false) { return true }
        let id = playlistID
        return id.hasPrefix("MPRE") || id.hasPrefix("OLAK5uy_") || id.hasPrefix("VL")
    }

    // MARK: Load and actions

    @MainActor
    private func load() async {
        phase = .loading
        let page: RemotePlaylistPage?
        if isAlbum {
            page = await env.remote.album(id: playlistID)
        } else {
            page = await env.remote.playlist(id: playlistID)
        }
        guard !Task.isCancelled else { return }
        if let page {
            phase = .loaded(page)
            if !albumSaveTouched {
                albumSaved = page.owned
            }
        } else {
            phase = .failed(env.remote.lastError ?? "The computer did not send this \(kindWord).")
        }
    }

    @MainActor
    private func playAll(_ page: RemotePlaylistPage) {
        guard !playingAll else { return }
        playingAll = true
        let tracks = page.items
        let sourceName = page.displayTitle
        Task { @MainActor in
            defer { playingAll = false }
            await RemoteActions.playQueue(
                env: env,
                overlays: overlays,
                tracks: tracks,
                startIndex: 0,
                sourceName: sourceName,
                failureTitle: "Could not play this \(kindWord)"
            )
        }
    }

    @MainActor
    private func playFrom(_ page: RemotePlaylistPage, at index: Int) {
        guard page.items.indices.contains(index) else { return }
        let tracks = page.items
        let title = tracks[index].displayTitle
        let sourceName = page.displayTitle
        Task { @MainActor in
            await RemoteActions.playQueue(
                env: env,
                overlays: overlays,
                tracks: tracks,
                startIndex: index,
                sourceName: sourceName,
                failureTitle: "Could not play “\(title)”"
            )
        }
    }

    @MainActor
    private func toggleAlbumSaved() {
        guard !savingAlbum else { return }
        let next = !albumSaved
        albumSaveTouched = true
        savingAlbum = true
        LithicHaptics.select()
        let albumID = playlistID
        Task { @MainActor in
            defer { savingAlbum = false }
            let ok = await env.remote.setAlbumSaved(albumID: albumID, saved: next)
            if ok {
                albumSaved = next
                overlays.showPlacard(next ? "Saved to library" : "Removed from your library")
            } else {
                RemoteFeedback.presentFailure(
                    overlays,
                    env: env,
                    title: next ? "Could not save the album" : "Could not remove the album",
                    fallback: "The computer did not accept that change."
                )
            }
        }
    }
}

// MARK: - Remote artist page

/// A remote artist page: the picture, name and listener line, a gold "Play
/// top songs" plaque, the top songs as `RemoteTrackRow`s playing from the
/// tapped row, and the artist's sections as browse shelves whose cards play
/// songs or push remote playlist, album and artist pages through `onOpen`.
struct RemoteArtistDetailView: View {
    let artistID: String
    let fallbackName: String
    let fallbackThumbnail: String?
    let onOpen: (RemoteRoute) -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var phase: Phase = .loading
    @State private var reloadToken = 0
    @State private var playingTop = false
    @State private var pendingSongID: String?

    private enum Phase: Equatable {
        case loading
        case loaded(RemoteArtistPage)
        case failed(String)
    }

    private var computerName: String {
        RemoteCopy.computerName(env.remote.computerName)
    }

    private var loadedPage: RemoteArtistPage? {
        if case .loaded(let page) = phase { return page }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicDetailBar(section: "Artist", provider: nil) {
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
        let page = loadedPage
        let thumbnail = page?.artworkURL
            ?? RemoteCopy.thumbnailURL(page?.thumbnail ?? fallbackThumbnail)
        return LithicDetailHead(
            thumbnailURL: thumbnail,
            kicker: "Artist",
            title: page?.displayName ?? fallbackName,
            subtitle: artistSubtitle(page),
            facts: headerFacts
        )
    }

    private func artistSubtitle(_ page: RemoteArtistPage?) -> String? {
        guard let page else { return nil }
        if let monthly = page.monthlyListeners?.trimmingCharacters(in: .whitespacesAndNewlines), !monthly.isEmpty {
            if monthly.lowercased().contains("listener") { return monthly }
            return "\(monthly) monthly listeners"
        }
        if let subscribers = page.subscribers?.trimmingCharacters(in: .whitespacesAndNewlines), !subscribers.isEmpty {
            let lower = subscribers.lowercased()
            if lower.contains("subscriber") || lower.contains("follower") { return subscribers }
            return "\(subscribers) followers"
        }
        if let description = page.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
            return description
        }
        return nil
    }

    private var headerFacts: [SpecFact] {
        guard let page = loadedPage else { return [] }
        var facts: [SpecFact] = [SpecFact(label: "Top songs", value: TimeFormat.count(page.topSongs.count))]
        let allItems = page.sections.flatMap(\.items)
        let albums = allItems.filter { $0.browseKind == .album }.count
        let playlists = allItems.filter { $0.browseKind == .playlist || $0.browseKind == .mix }.count
        if albums > 0 {
            facts.append(SpecFact(label: "Albums", value: TimeFormat.count(albums)))
        }
        if playlists > 0 {
            facts.append(SpecFact(label: "Playlists", value: TimeFormat.count(playlists)))
        }
        return facts
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            LithicLoadSlab(
                title: "Loading artist",
                detail: "Asking \(computerName) for songs, albums and playlists."
            )
        case .failed(let message):
            LithicErrorSlab(
                title: "Could not load this artist",
                message: message,
                onRetry: { reloadToken &+= 1 }
            )
        case .loaded(let page):
            loadedBody(page)
        }
    }

    @ViewBuilder
    private func loadedBody(_ page: RemoteArtistPage) -> some View {
        let sections = page.sections.filter { !$0.items.isEmpty }
        if page.topSongs.isEmpty && sections.isEmpty {
            EmptyState(
                systemImage: "person",
                title: "Nothing here yet",
                message: "\(page.displayName) has no songs, albums or playlists on \(computerName) right now."
            )
        } else {
            loadedContent(page: page, sections: sections)
        }
    }

    @ViewBuilder
    private func loadedContent(page: RemoteArtistPage, sections: [RemoteArtistSection]) -> some View {
        let hasTop = !page.topSongs.isEmpty
        let total = (hasTop ? 1 : 0) + sections.count
        VStack(alignment: .leading, spacing: 0) {
            if hasTop {
                HStack(spacing: 8) {
                    LithicPlaqueButton(
                        title: "Play top songs",
                        systemImage: "play.fill",
                        tier: .gold,
                        size: .regular,
                        busy: playingTop
                    ) {
                        playTopSongs(page)
                    }
                    .accessibilityHint(Text("Plays the top songs of \(page.displayName) on \(computerName) from the start"))
                    Spacer(minLength: 0)
                }
                .padding(.bottom, LithicMetrics.headerBottom)

                VStack(alignment: .leading, spacing: 0) {
                    LithicSectionHead(title: "Top songs", mark: LithicOrdinal.mark(1, of: total))
                    LithicSlab(inset: 0) {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(page.topSongs.enumerated()), id: \.offset) { pair in
                                RemoteTrackRow(
                                    track: pair.element,
                                    index: pair.offset,
                                    isLast: pair.offset == page.topSongs.count - 1,
                                    onPlay: { playTopSong(page, at: pair.offset) },
                                    onPlayNext: {
                                        Task { @MainActor in
                                            await RemoteActions.playNext(
                                                env: env,
                                                overlays: overlays,
                                                track: pair.element,
                                                computerName: computerName
                                            )
                                        }
                                    },
                                    onAddToQueue: {
                                        Task { @MainActor in
                                            await RemoteActions.addToQueue(
                                                env: env,
                                                overlays: overlays,
                                                track: pair.element,
                                                computerName: computerName
                                            )
                                        }
                                    },
                                    onStartRadio: {
                                        Task { @MainActor in
                                            await RemoteActions.startRadio(
                                                env: env,
                                                overlays: overlays,
                                                track: pair.element,
                                                computerName: computerName
                                            )
                                        }
                                    }
                                )
                            }
                        }
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                }
            }

            ForEach(Array(sections.enumerated()), id: \.offset) { pair in
                LithicBrowseShelf(
                    title: pair.element.title,
                    mark: LithicOrdinal.mark((hasTop ? 1 : 0) + pair.offset + 1, of: total),
                    items: pair.element.items.map(RemoteBrowseMap.browseItem),
                    busyItemID: pendingSongID,
                    onSelect: { item in handleBrowseSelection(item, in: pair.element) }
                )
                .padding(.top, (pair.offset == 0 && !hasTop) ? 0 : LithicMetrics.headerBottom)
            }
        }
    }

    // MARK: Load and actions

    @MainActor
    private func load() async {
        phase = .loading
        let page = await env.remote.artist(id: artistID)
        guard !Task.isCancelled else { return }
        if let page {
            phase = .loaded(page)
        } else {
            phase = .failed(env.remote.lastError ?? "The computer did not send this artist.")
        }
    }

    @MainActor
    private func playTopSongs(_ page: RemoteArtistPage) {
        guard !playingTop else { return }
        playingTop = true
        let tracks = page.topSongs
        let sourceName = page.displayName
        Task { @MainActor in
            defer { playingTop = false }
            await RemoteActions.playQueue(
                env: env,
                overlays: overlays,
                tracks: tracks,
                startIndex: 0,
                sourceName: sourceName,
                failureTitle: "Could not play \(page.displayName)"
            )
        }
    }

    @MainActor
    private func playTopSong(_ page: RemoteArtistPage, at index: Int) {
        guard page.topSongs.indices.contains(index) else { return }
        let tracks = page.topSongs
        let title = tracks[index].displayTitle
        let sourceName = page.displayName
        Task { @MainActor in
            await RemoteActions.playQueue(
                env: env,
                overlays: overlays,
                tracks: tracks,
                startIndex: index,
                sourceName: sourceName,
                failureTitle: "Could not play “\(title)”"
            )
        }
    }

    @MainActor
    private func handleBrowseSelection(_ item: BrowseItem, in section: RemoteArtistSection) {
        let remote = section.items.first(where: { $0.id == item.id }) ?? RemoteBrowseItem(
            kind: item.kind.rawValue,
            id: item.id,
            title: item.title,
            subtitle: item.subtitle,
            thumbnail: item.thumbnailURL?.absoluteString
        )
        switch remote.browseKind {
        case .album:
            LithicHaptics.select()
            onOpen(.playlist(
                id: remote.id,
                title: remote.displayTitle,
                thumbnail: RemoteBrowseMap.artworkString(remote.artworkURL, raw: remote.thumbnail),
                isAlbum: true
            ))
        case .playlist, .mix:
            LithicHaptics.select()
            onOpen(.playlist(
                id: remote.id,
                title: remote.displayTitle,
                thumbnail: RemoteBrowseMap.artworkString(remote.artworkURL, raw: remote.thumbnail),
                isAlbum: false
            ))
        case .artist:
            LithicHaptics.select()
            onOpen(.artist(
                id: remote.id,
                title: remote.displayTitle,
                thumbnail: RemoteBrowseMap.artworkString(remote.artworkURL, raw: remote.thumbnail)
            ))
        case .song, .video:
            playBrowseSong(remote)
        case .station, .other:
            overlays.showPlacard("That item isn't available from the phone.")
        }
    }

    @MainActor
    private func playBrowseSong(_ item: RemoteBrowseItem) {
        guard pendingSongID == nil else { return }
        pendingSongID = item.id
        let track = RemoteBrowseMap.track(from: item)
        let title = item.displayTitle
        Task { @MainActor in
            defer { pendingSongID = nil }
            await RemoteActions.play(
                env: env,
                overlays: overlays,
                track: track,
                failureTitle: "Could not play “\(title)”"
            )
        }
    }
}
