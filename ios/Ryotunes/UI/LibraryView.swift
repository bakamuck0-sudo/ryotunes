import SwiftUI
import Foundation
import UniformTypeIdentifiers

/// What one provider's `library()` call has produced so far. `.signedOut`
/// means the provider answered that it needs an account (the controller also
/// clears the session), so the group shows the quiet sign-in line rather than
/// an error or a loading seal.
private enum ProviderLibraryState: Equatable {
    case idle
    case loading
    case loaded(LibrarySnapshot)
    case failed(String)
    case unavailable
    case signedOut
}

/// The outcome of one `library()` call, carried back to the main actor.
private enum LibraryFetchOutcome: Sendable {
    case signedOut
    case loaded(LibrarySnapshot)
    case failed(String)
    case unavailable
    case cancelled
}

/// One shelf of a provider's library: its playlists, albums or artists under a
/// ruled section head.
private struct ProviderLibraryShelf: Identifiable {
    let id: String
    let title: String
    let items: [BrowseItem]
}

/// The Library place: every imported local track as a Lithic slab of ruled
/// rows, then what the signed-in providers keep for the reader (SoundCloud
/// likes and playlists, TIDAL favorites and playlists, YouTube Music liked
/// songs with playlists, albums and artists). The page lives in its
/// own NavigationStack so playlist, album and artist cards push their pages
/// inside the place; import, delete, pull to refresh and the local empty state
/// keep working as before, and each provider keeps its own loading, error and
/// retry state so one failing never hides the rest.
struct LibraryView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showImporter = false
    @State private var path: [BrowseRoute] = []
    @State private var providerStates: [ProviderID: ProviderLibraryState] = [:]
    @State private var hasStartedLoad = false
    @State private var loadGeneration = 0
    @State private var retryGenerations: [ProviderID: Int] = [:]
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        NavigationStack(path: $path) {
            libraryScroll
                .lithicPaperBackground()
                .navigationDestination(for: BrowseRoute.self) { route in
                    BrowseDestinationView(route: route, onOpen: { item in open(item) })
                }
                .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: Page

    private var libraryScroll: some View {
        let tracks = env.library.tracks
        let importing = env.library.isImporting
        let library = env.library
        let overlayCenter = overlays
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                pageHead(tracks: tracks, importing: importing)

                if importing {
                    importingLine
                        .padding(.top, 8)
                }

                LithicSectionHead(title: "Local music", mark: LithicOrdinal.mark(1, of: sectionTotal))
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(1)

                localSection(tracks: tracks, importing: importing)
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(2)

                ForEach(BrowseCopy.libraryProviders, id: \.self) { provider in
                    providerGroup(provider)
                        .padding(.top, LithicMetrics.headerBottom)
                }

                LithicColophon(pageID: "library")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 8)
            .padding(.bottom, LithicMetrics.pageInset)
        }
        .refreshable {
            await reloadAll()
        }
        .task {
            await startLoadIfNeeded()
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: LocalScanner.supportedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            LibraryView.handleImportSelection(result, library: library, overlayCenter: overlayCenter)
        }
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: providerStates)
    }

    private func pageHead(tracks: [Track], importing: Bool) -> some View {
        LithicPageHead(
            title: "Library",
            lead: "Your music on this iPhone, and your likes on SoundCloud, TIDAL and YouTube Music.",
            facts: [
                SpecFact(label: "Songs", value: TimeFormat.count(tracks.count)),
                SpecFact(label: "Time", value: TimeFormat.clock(tracks.reduce(0) { $0 + $1.duration }))
            ]
        ) {
            LithicPlaqueButton(
                title: importing ? "Importing" : "Import",
                systemImage: "plus",
                tier: tracks.isEmpty ? .quiet : .gold,
                size: .small,
                busy: importing
            ) {
                showImporter = true
            }
            .accessibilityHint(Text("Choose audio files or folders from Files"))
        }
        .lithicReveal(0)
    }

    private var importingLine: some View {
        HStack(spacing: 8) {
            WorkingSeal(size: 12, color: theme.colors.lapis)
            LithicText("Importing files", role: .detail, color: theme.colors.lapis, lineLimit: 1)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Local music

    @ViewBuilder
    private func localSection(tracks: [Track], importing: Bool) -> some View {
        if !tracks.isEmpty {
            LithicSlab(inset: 0) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { pair in
                        LithicTrackRow(
                            track: pair.element,
                            index: pair.offset,
                            tracks: tracks,
                            isLast: pair.offset == tracks.count - 1,
                            onDelete: { requestDelete(pair.element) }
                        )
                    }
                }
            }
        } else if hasSignedInProvider {
            // A provider account is filling the page: keep the local note
            // compact so the provider's likes are not pushed below the fold.
            localEmptyNote(importing: importing)
        } else {
            EmptyState(
                systemImage: "music.note.list",
                title: "No local music yet",
                message: "Add the audio files you keep on this iPhone. They are copied into Ryotunes and stay here, ready to play."
            ) {
                LithicPlaqueButton(
                    title: importing ? "Importing" : "Import music",
                    systemImage: "plus",
                    tier: .gold,
                    size: .regular,
                    busy: importing
                ) {
                    showImporter = true
                }
                .accessibilityHint(Text("Choose audio files or folders from Files"))
            }
        }
    }

    private func localEmptyNote(importing: Bool) -> some View {
        LithicSlab(inset: LithicMetrics.contentInsetCompact) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    LithicText("No local music yet", role: .row, color: theme.colors.fg)
                    LithicText(
                        "Files you import are copied into Ryotunes and stay on this iPhone, ready to play.",
                        role: .detail,
                        color: theme.colors.fg2
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    LithicPlaqueButton(
                        title: importing ? "Importing" : "Import music",
                        systemImage: "plus",
                        tier: .line,
                        size: .small,
                        busy: importing
                    ) {
                        showImporter = true
                    }
                    .accessibilityHint(Text("Choose audio files or folders from Files"))
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: Provider libraries

    private func providerGroup(_ provider: ProviderID) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                LithicProviderMark(provider: provider)
                Rectangle()
                    .fill(theme.colors.lineWash)
                    .frame(height: LithicMetrics.hairline)
                    .accessibilityHidden(true)
            }
            providerContent(for: provider)
                .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    @ViewBuilder
    private func providerContent(for provider: ProviderID) -> some View {
        let name = BrowseCopy.providerName(provider)
        let current = state(for: provider)
        if !isSignedIn(provider) || current == .signedOut {
            signedOutLine(name)
        } else {
            switch current {
            case .idle, .loading:
                LithicLoadSlab(
                    title: "Loading \(name) library",
                    detail: loadingDetail(for: provider, name: name)
                )
            case .unavailable:
                LithicErrorSlab(
                    title: "\(name) is not available",
                    message: "This iPhone has no \(name) source to ask. Your library still plays."
                )
            case .failed(let message):
                LithicErrorSlab(
                    title: "Could not load your \(name) library",
                    message: message,
                    onRetry: { retry(provider) }
                )
            case .loaded(let snapshot):
                loadedProvider(provider, name: name, snapshot: snapshot)
            case .signedOut:
                signedOutLine(name)
            }
        }
    }

    /// What the loading slab says the provider is fetching. YouTube Music's
    /// library call reads liked songs plus three collections, so its line
    /// names them; SoundCloud and TIDAL keep the shorter line.
    private func loadingDetail(for provider: ProviderID, name: String) -> String {
        switch provider {
        case .youtube: return "Fetching your liked songs, playlists and albums from \(name)."
        default: return "Fetching your likes and playlists from \(name)."
        }
    }

    private func signedOutLine(_ providerName: String) -> some View {
        LithicSlab(inset: LithicMetrics.contentInsetCompact) {
            LithicText(
                "Sign in to \(providerName) in Settings to see your likes.",
                role: .detail,
                color: theme.colors.fg2
            )
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func loadedProvider(_ provider: ProviderID, name: String, snapshot: LibrarySnapshot) -> some View {
        let shelves = shelves(for: snapshot)
        let start = sectionStart(for: provider)
        let total = sectionTotal
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Liked on \(name)", mark: LithicOrdinal.mark(start, of: total))
            likedBody(tracks: snapshot.likedTracks, providerName: name, showsLibraryDetail: shelves.isEmpty)
                .padding(.top, LithicMetrics.sectionTitleGap)
            ForEach(Array(shelves.enumerated()), id: \.element.id) { pair in
                LithicBrowseShelf(
                    title: pair.element.title,
                    mark: LithicOrdinal.mark(start + 1 + pair.offset, of: total),
                    items: pair.element.items,
                    onSelect: { item in open(item) }
                )
                .padding(.top, LithicMetrics.sectionBelow)
            }
        }
    }

    @ViewBuilder
    private func likedBody(tracks: [Track], providerName: String, showsLibraryDetail: Bool) -> some View {
        if tracks.isEmpty {
            LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                VStack(alignment: .leading, spacing: 2) {
                    LithicText("Nothing liked on \(providerName) yet.", role: .row, color: theme.colors.fg)
                    if showsLibraryDetail {
                        LithicText(
                            "Songs, albums and playlists you like on \(providerName) show up here.",
                            role: .detail,
                            color: theme.colors.fg2
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } else {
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
        }
    }

    private func shelves(for snapshot: LibrarySnapshot) -> [ProviderLibraryShelf] {
        var result: [ProviderLibraryShelf] = []
        if !snapshot.playlists.isEmpty {
            result.append(ProviderLibraryShelf(id: "playlists", title: "Playlists", items: snapshot.playlists))
        }
        if !snapshot.albums.isEmpty {
            result.append(ProviderLibraryShelf(id: "albums", title: "Albums", items: snapshot.albums))
        }
        if !snapshot.artists.isEmpty {
            result.append(ProviderLibraryShelf(id: "artists", title: "Artists", items: snapshot.artists))
        }
        return result
    }

    // MARK: Section numbering

    private func state(for provider: ProviderID) -> ProviderLibraryState {
        providerStates[provider] ?? .idle
    }

    private func isSignedIn(_ provider: ProviderID) -> Bool {
        switch provider {
        case .soundcloud: return env.soundCloudAuth.isSignedIn
        case .tidal: return env.tidalAuth.isSignedIn
        case .youtube: return env.youtubeAuth.isSignedIn
        default: return false
        }
    }

    private var hasSignedInProvider: Bool {
        BrowseCopy.libraryProviders.contains { isSignedIn($0) }
    }

    private func loadedSnapshot(for provider: ProviderID) -> LibrarySnapshot? {
        guard isSignedIn(provider), case .loaded(let snapshot) = state(for: provider) else { return nil }
        return snapshot
    }

    /// One numbered section for the liked tracks plus one for each non-empty
    /// shelf of a provider that is signed in and loaded. Providers that are
    /// signed out, loading or failed add no numbered sections, like Home.
    private func sectionCount(for provider: ProviderID) -> Int {
        guard let snapshot = loadedSnapshot(for: provider) else { return 0 }
        return 1 + shelves(for: snapshot).count
    }

    /// Local music is 1, then each loaded provider's sections in order.
    private var sectionTotal: Int {
        1 + BrowseCopy.libraryProviders.reduce(0) { partial, provider in
            partial + sectionCount(for: provider)
        }
    }

    private func sectionStart(for provider: ProviderID) -> Int {
        var index = 2
        for id in BrowseCopy.libraryProviders {
            if id == provider { break }
            index += sectionCount(for: id)
        }
        return index
    }

    // MARK: Navigation

    @MainActor
    private func open(_ item: BrowseItem) {
        guard let route = BrowseRoute(item: item) else { return }
        LithicHaptics.select()
        path.append(route)
    }

    // MARK: Loading

    /// First appearance starts the provider loads; coming back from a pushed
    /// page keeps what is already in state (the task outlives the push, so a
    /// provider still in flight lands instead of sticking on its seal).
    @MainActor
    private func startLoadIfNeeded() async {
        guard !hasStartedLoad else { return }
        hasStartedLoad = true
        loadProviders()
    }

    @MainActor
    private func loadProviders() {
        loadGeneration &+= 1
        let gen = loadGeneration
        let registry = env.providers
        let signedIn = signedInProviders()
        for provider in BrowseCopy.libraryProviders {
            let next: ProviderLibraryState = signedIn.contains(provider) ? .loading : .idle
            providerStates[provider] = next
        }
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            await runLoad(registry: registry, signedIn: signedIn, generation: gen)
        }
    }

    /// Pull to refresh: reloads the local library from disk, then every
    /// signed-in provider's library without flashing the loading slabs.
    @MainActor
    private func reloadAll() async {
        reloadLocal()
        loadGeneration &+= 1
        let gen = loadGeneration
        let registry = env.providers
        let signedIn = signedInProviders()
        for provider in BrowseCopy.libraryProviders where !signedIn.contains(provider) {
            providerStates[provider] = .idle
        }
        loadTask?.cancel()
        loadTask = nil
        await runLoad(registry: registry, signedIn: signedIn, generation: gen)
    }

    private func signedInProviders() -> Set<ProviderID> {
        Set(BrowseCopy.libraryProviders.filter { isSignedIn($0) })
    }

    @MainActor
    private func runLoad(registry: ProviderRegistry, signedIn: Set<ProviderID>, generation gen: Int) async {
        async let soundCloud = LibraryView.fetchLibrary(
            providerID: .soundcloud,
            registry: registry,
            isSignedIn: signedIn.contains(.soundcloud)
        )
        async let tidal = LibraryView.fetchLibrary(
            providerID: .tidal,
            registry: registry,
            isSignedIn: signedIn.contains(.tidal)
        )
        async let youtube = LibraryView.fetchLibrary(
            providerID: .youtube,
            registry: registry,
            isSignedIn: signedIn.contains(.youtube)
        )
        let (soundCloudOutcome, tidalOutcome, youtubeOutcome) = await (soundCloud, tidal, youtube)
        guard !Task.isCancelled, gen == loadGeneration else { return }
        apply(soundCloudOutcome, to: .soundcloud)
        apply(tidalOutcome, to: .tidal)
        apply(youtubeOutcome, to: .youtube)
    }

    @MainActor
    private func retry(_ provider: ProviderID) {
        // Per-provider generation: a second retry for the same provider
        // supersedes the first (out-of-order results are dropped), while a
        // retry for the other provider does not invalidate this one. Full
        // loads still invalidate every retry through `loadGeneration`.
        let token = (retryGenerations[provider] ?? 0) &+ 1
        retryGenerations[provider] = token
        let signedIn = isSignedIn(provider)
        let next: ProviderLibraryState = signedIn ? .loading : .idle
        providerStates[provider] = next
        let registry = env.providers
        let gen = loadGeneration
        Task { @MainActor in
            let outcome = await LibraryView.fetchLibrary(providerID: provider, registry: registry, isSignedIn: signedIn)
            guard !Task.isCancelled,
                  gen == loadGeneration,
                  retryGenerations[provider] == token else { return }
            apply(outcome, to: provider)
        }
    }

    @MainActor
    private func apply(_ outcome: LibraryFetchOutcome, to provider: ProviderID) {
        switch outcome {
        case .signedOut:
            providerStates[provider] = .signedOut
        case .loaded(let snapshot):
            providerStates[provider] = .loaded(snapshot)
        case .failed(let message):
            providerStates[provider] = .failed(message)
        case .unavailable:
            providerStates[provider] = .unavailable
        case .cancelled:
            break
        }
    }

    /// One provider's `library()` call off the main actor. A provider that
    /// turns out to need sign-in (the account was rejected while the call was
    /// in flight) lands as `.signedOut`, so the page shows the quiet sign-in
    /// line instead of an error.
    nonisolated private static func fetchLibrary(
        providerID: ProviderID,
        registry: ProviderRegistry,
        isSignedIn: Bool
    ) async -> LibraryFetchOutcome {
        guard isSignedIn else { return .signedOut }
        guard let provider = registry.provider(for: providerID) else {
            return .unavailable
        }
        do {
            let snapshot = try await provider.library()
            if Task.isCancelled { return .cancelled }
            return .loaded(snapshot)
        } catch {
            if Task.isCancelled || error is CancellationError { return .cancelled }
            if let providerError = error as? ProviderError, providerError == .signInRequired {
                return .signedOut
            }
            return .failed(BrowseCopy.errorMessage(for: error, provider: providerID))
        }
    }

    // MARK: Import

    @MainActor
    static func handleImportSelection(_ result: Result<[URL], Error>, library: LibraryStore, overlayCenter: LithicOverlayCenter) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            Task { @MainActor in
                let outcome = await library.importURLs(urls)
                LibraryView.report(outcome: outcome, requested: urls.count, overlayCenter: overlayCenter)
            }
        case .failure(let error):
            let nsError = error as NSError
            guard nsError.code != NSUserCancelledError else { return }
            let message = error.localizedDescription
            overlayCenter.present(LithicDialogModel(
                title: "Could not open the files",
                message: "\(message) Try again, or pick another file.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            ))
        }
    }

    /// Surfaces an import's outcome: a placard for the songs that landed, and
    /// one dialog naming every file that did not, with the reason the store
    /// gave for it.
    @MainActor
    static func report(outcome: ImportResult, requested: Int, overlayCenter: LithicOverlayCenter) {
        if outcome.failures.isEmpty {
            if outcome.imported > 0 {
                overlayCenter.showPlacard(outcome.imported == 1 ? "Imported 1 song" : "Imported \(outcome.imported) songs")
            } else {
                overlayCenter.showPlacard("Nothing new was imported")
            }
            return
        }

        if outcome.imported > 0 {
            overlayCenter.showPlacard(outcome.imported == 1 ? "Imported 1 song" : "Imported \(outcome.imported) songs")
        }

        let shown = Array(outcome.failures.prefix(4))
        let extra = outcome.failures.count - shown.count
        var lines = shown.map { "- \($0)" }
        if extra > 0 {
            lines.append("and \(extra) more")
        }

        let title = outcome.imported > 0 ? "Some files could not be imported" : "Could not import the files"
        let head = outcome.imported > 0
            ? "Imported \(outcome.imported) of \(requested) files. These could not be imported:"
            : "No files were imported. These could not be imported:"
        overlayCenter.present(LithicDialogModel(
            title: title,
            message: head + "\n\n" + lines.joined(separator: "\n"),
            actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
        ))
    }

    // MARK: Refresh

    @MainActor
    private func reloadLocal() {
        do {
            try env.library.reload()
        } catch {
            let message = error.localizedDescription
            overlays.present(LithicDialogModel(
                title: "Could not refresh the library",
                message: "\(message) Try again.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            ))
        }
    }

    // MARK: Delete

    @MainActor
    private func requestDelete(_ track: Track) {
        let library = env.library
        let playback = env.playback
        let overlayCenter = overlays
        let title = track.title
        overlayCenter.present(LithicDialogModel(
            title: "Delete “\(title)”?",
            message: "The song is removed from your library, along with its imported copy on this iPhone. You can import it again from Files if you want it back.",
            actions: [
                LithicDialogAction(title: "Cancel", kind: .quiet, action: {}),
                LithicDialogAction(title: "Delete", kind: .danger) {
                    do {
                        try library.delete(track)
                        playback.removeTracks(ids: [track.id])
                        overlayCenter.showPlacard("Deleted “\(title)”")
                    } catch {
                        let message = error.localizedDescription
                        overlayCenter.present(LithicDialogModel(
                            title: "Could not delete “\(title)”",
                            message: "\(message) Try again.",
                            actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                        ))
                    }
                }
            ]
        ))
    }
}
