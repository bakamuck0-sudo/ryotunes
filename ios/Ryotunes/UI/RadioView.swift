import SwiftUI
import Foundation

// MARK: - State

/// What the top-stations request has produced so far.
private enum RadioHomeState: Equatable {
    case loading
    case loaded([Shelf])
    case failed(String)
    case unavailable
}

/// The outcome of one `home()` call, carried back to the main actor.
private enum RadioHomeOutcome: Sendable {
    case loaded([Shelf])
    case failed(String)
    case unavailable
    case cancelled
}

/// What the stations search is showing. `.results` with an empty list is the
/// "no stations found" state.
private enum RadioSearchPhase: Equatable {
    case idle
    case searching
    case results
    case failed(String)
}

/// The outcome of one `search(_:kind:offset:limit:)` call, carried back to the
/// main actor.
private enum RadioSearchOutcome: Sendable {
    case loaded([Track])
    case failed(String)
    case cancelled
}

/// What a tap or a context-menu action asks of a station.
private enum StationIntent {
    case play
    case playNext
    case addToQueue

    func failureTitle(for title: String) -> String {
        switch self {
        case .play: return "Could not play “\(title)”"
        case .playNext, .addToQueue: return "Could not queue “\(title)”"
        }
    }
}

// MARK: - Radio

/// The Radio place (02 放送): live stations from the Radio Browser directory.
/// The page opens on the most voted stations from `provider(.radio).home()`
/// and swaps to a search over the directory while the field holds at least
/// two characters (debounced 300 ms, like Search). Every station is a row in a
/// Lithic slab with its favicon, its country and stream facts, and a small
/// `sel` "Live" chip; the station that is playing wears the selection wash and
/// now-playing bars. Tapping a top station resolves it to a track with a
/// working seal on that row, then plays it; search results already carry their
/// track and play at once. Long press offers Play, Play next and Add to queue.
/// Pull to refresh reloads the top stations and repeats any active search.
struct RadioView: View {
    let onOpenLibrary: () -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var homeState: RadioHomeState = .loading
    @State private var hasStartedLoad = false
    @State private var loadGeneration = 0

    @State private var query = ""
    @State private var lastRequestedQuery = ""
    @State private var searchPhase: RadioSearchPhase = .idle
    @State private var results: [Track] = []
    @State private var resultQuery = ""
    @State private var isSearching = false
    @State private var generation = 0
    @State private var searchTask: Task<Void, Never>?

    /// The top-station item whose track is being resolved (one at a time);
    /// its row shows a working seal in place of the Live chip.
    @State private var pendingStationID: String?

    private static let debounceNanoseconds: UInt64 = 300_000_000
    private static let pageSize = 20
    private static let minimumQueryLength = 2

    var body: some View {
        let providerAvailable = env.providers.provider(for: .radio) != nil
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicPageHead(
                    title: "Radio",
                    lead: "Live stations from the Radio Browser directory.",
                    facts: providerAvailable ? pageFacts : []
                )
                .lithicReveal(0)

                LithicSearchField(
                    text: $query,
                    prompt: "Search stations",
                    isEnabled: providerAvailable,
                    accessibilityLabel: "Search stations",
                    onSubmit: { submitSearch() }
                )
                .padding(.top, LithicMetrics.headerBottom)
                .lithicReveal(1)

                searchingZone
                    .padding(.top, 8)

                content(providerAvailable: providerAvailable)
                    .padding(.top, 8)

                LithicColophon(pageID: "radio")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 8)
            .padding(.bottom, LithicMetrics.pageInset)
        }
        .scrollDismissesKeyboard(.immediately)
        .refreshable {
            await refresh()
        }
        .task {
            await startLoadIfNeeded()
        }
        .onChange(of: query) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            // Whitespace-only edits leave the trimmed query unchanged: keep the
            // current results (or in-flight search) instead of restarting it.
            guard trimmed != lastRequestedQuery else { return }
            beginSearch(trimmed, debounce: true)
        }
        .onDisappear {
            let wasSearching = isSearching
            searchTask?.cancel()
            searchTask = nil
            generation &+= 1
            isSearching = false
            // A search that was still debouncing or in flight was cancelled:
            // clear the searching state so returning to the tab can start it
            // again from `startLoadIfNeeded` instead of staying stuck.
            if searchPhase == .searching || wasSearching {
                searchPhase = .idle
            }
        }
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: homeState)
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: searchPhase)
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: isSearching)
    }

    // MARK: - Page head facts

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearchActive: Bool {
        trimmedQuery.count >= Self.minimumQueryLength
    }

    private var pageFacts: [SpecFact] {
        [
            SpecFact(label: "Stations", value: TimeFormat.count(displayedStationCount)),
            SpecFact(label: "Source", value: "Radio Browser")
        ]
    }

    /// How many stations the page is showing right now: the top list while the
    /// field is quiet, the results once a search has landed.
    private var displayedStationCount: Int {
        if isSearchActive {
            return searchPhase == .results ? results.count : 0
        }
        if case .loaded(let shelves) = homeState {
            return shelves.reduce(0) { $0 + $1.items.count }
        }
        return 0
    }

    // MARK: - Searching line

    /// The line under the field while a new query is debounced or in flight
    /// and earlier results are still on screen, and the one-character hint. Its
    /// 18 pt slot is always reserved so the list never jumps when it appears.
    private var searchingZone: some View {
        ZStack(alignment: .leading) {
            if isSearchActive {
                if isSearching && searchPhase == .results && !results.isEmpty {
                    HStack(spacing: 8) {
                        WorkingSeal(size: 12, color: theme.colors.lapis)
                        LithicText("Searching stations…", role: .detail, color: theme.colors.lapis, lineLimit: 1)
                        Spacer(minLength: 0)
                    }
                    .transition(.opacity)
                    .accessibilityElement(children: .combine)
                }
            } else if trimmedQuery.count == 1 {
                LithicText("Type one more character to search stations.", role: .detail, color: theme.colors.fg3, lineLimit: 1)
                    .minimumScaleFactor(0.85)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: isSearching)
    }

    // MARK: - Content

    @ViewBuilder
    private func content(providerAvailable: Bool) -> some View {
        if !providerAvailable {
            unavailableState
        } else if isSearchActive {
            searchContent
        } else {
            homeContent
        }
    }

    @ViewBuilder
    private var homeContent: some View {
        switch homeState {
        case .loading:
            LithicLoadSlab(
                title: "Loading stations",
                detail: "Asking Radio Browser for the most voted stations."
            )
        case .failed(let message):
            LithicErrorSlab(
                title: "Could not load stations",
                message: message,
                onRetry: { retryHome() }
            )
        case .unavailable:
            unavailableState
        case .loaded(let shelves):
            if shelves.isEmpty {
                emptyHomeState
            } else {
                topShelves(shelves)
            }
        }
    }

    @ViewBuilder
    private var searchContent: some View {
        switch searchPhase {
        case .idle, .searching:
            LithicLoadSlab(
                title: "Searching stations…",
                detail: "Looking for “\(trimmedQuery)” in the Radio Browser directory."
            )
        case .failed(let message):
            LithicErrorSlab(
                title: "Could not search stations",
                message: message,
                onRetry: { submitSearch() }
            )
        case .results:
            if results.isEmpty {
                emptySearchState
            } else {
                searchResultsList
            }
        }
    }

    private var unavailableState: some View {
        EmptyState(
            systemImage: "dot.radiowaves.left.and.right",
            title: "Radio directory is not available",
            message: "This iPhone has no radio source to ask. Your library still plays on this iPhone."
        ) {
            openLibraryPlaque
        }
    }

    private var emptyHomeState: some View {
        EmptyState(
            systemImage: "dot.radiowaves.left.and.right",
            title: "No stations right now",
            message: "Radio Browser has no stations to show right now. Pull down to ask again, or open your library."
        ) {
            openLibraryPlaque
        }
    }

    private var emptySearchState: some View {
        EmptyState(
            systemImage: "magnifyingglass",
            title: "No stations found for “\(resultQuery)”",
            message: "Nothing in the Radio Browser directory matches. Try another name or a shorter search."
        )
    }

    private var openLibraryPlaque: some View {
        LithicPlaqueButton(
            title: "Open library",
            systemImage: "music.note.list",
            tier: .quiet,
            size: .regular,
            action: onOpenLibrary
        )
    }

    // MARK: - Top stations

    private func topShelves(_ shelves: [Shelf]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shelves.enumerated()), id: \.element.id) { pair in
                topShelf(pair.element, index: pair.offset, total: shelves.count)
                    .padding(.top, pair.offset == 0 ? 0 : LithicMetrics.sectionBelow)
            }
        }
    }

    private func topShelf(_ shelf: Shelf, index: Int, total: Int) -> some View {
        let items = shelf.items
        return VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(
                title: shelfTitle(shelf.title),
                mark: LithicOrdinal.mark(index + 1, of: total)
            )
            LithicSlab(inset: 0) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { pair in
                        topStationRow(pair.element, index: pair.offset, isLast: pair.offset == items.count - 1)
                    }
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private func shelfTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Top stations" : trimmed
    }

    private func topStationRow(_ item: BrowseItem, index: Int, isLast: Bool) -> some View {
        StationRow(
            title: item.title,
            subtitle: item.subtitle,
            thumbnailURL: item.thumbnailURL?.absoluteString,
            index: index,
            isCurrent: env.playback.current?.id == item.id,
            isPlaying: env.playback.isPlaying,
            isBusy: pendingStationID == item.id,
            isLast: isLast,
            onPlay: { handleBrowseStation(item, intent: .play) },
            onPlayNext: { handleBrowseStation(item, intent: .playNext) },
            onAddToQueue: { handleBrowseStation(item, intent: .addToQueue) }
        )
    }

    // MARK: - Search results

    private var searchResultsList: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Stations", mark: LithicOrdinal.mark(1, of: 1))
            LithicSlab(inset: 0) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(results.enumerated()), id: \.offset) { pair in
                        searchStationRow(pair.element, index: pair.offset, isLast: pair.offset == results.count - 1)
                    }
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private func searchStationRow(_ track: Track, index: Int, isLast: Bool) -> some View {
        StationRow(
            title: track.title,
            subtitle: track.artistLine,
            thumbnailURL: track.thumbnailURL,
            index: index,
            isCurrent: env.playback.current?.id == track.id,
            isPlaying: env.playback.isPlaying,
            isBusy: false,
            isLast: isLast,
            onPlay: { handleTrack(track, intent: .play) },
            onPlayNext: { handleTrack(track, intent: .playNext) },
            onAddToQueue: { handleTrack(track, intent: .addToQueue) }
        )
    }

    // MARK: - Station actions

    /// A top-station card carries only a `BrowseItem`; the provider resolves
    /// it to a `Track` first (one at a time, with the row's seal showing), then
    /// plays, queues or reports why it could not.
    @MainActor
    private func handleBrowseStation(_ item: BrowseItem, intent: StationIntent) {
        guard pendingStationID == nil else { return }
        guard let provider = env.providers.provider(for: .radio) else {
            overlays.present(LithicDialogModel(
                title: intent.failureTitle(for: item.title),
                message: "Radio is not available on this iPhone. Your library still plays.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            ))
            return
        }
        pendingStationID = item.id
        let playback = env.playback
        let overlayCenter = overlays
        let title = item.title
        let trackID = item.id
        Task { @MainActor in
            defer { pendingStationID = nil }
            do {
                let track = try await provider.track(id: trackID)
                switch intent {
                case .play:
                    playback.play(tracks: [track], startingAt: 0)
                    LithicHaptics.tap()
                case .playNext:
                    playback.playNext(track)
                    overlayCenter.showPlacard("Playing next “\(title)”")
                case .addToQueue:
                    playback.addToQueue(track)
                    overlayCenter.showPlacard("Added “\(title)” to the queue")
                }
            } catch {
                if error is CancellationError { return }
                overlayCenter.present(LithicDialogModel(
                    title: intent.failureTitle(for: title),
                    message: BrowseCopy.errorMessage(for: error, provider: .radio),
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
        }
    }

    /// A search result is already a `Track`, so it plays or queues at once.
    @MainActor
    private func handleTrack(_ track: Track, intent: StationIntent) {
        switch intent {
        case .play:
            env.playback.play(tracks: [track], startingAt: 0)
            LithicHaptics.tap()
        case .playNext:
            env.playback.playNext(track)
            overlays.showPlacard("Playing next “\(track.title)”")
        case .addToQueue:
            env.playback.addToQueue(track)
            overlays.showPlacard("Added “\(track.title)” to the queue")
        }
    }

    // MARK: - Search

    /// The keyboard's Search key: skip the debounce and ask right away.
    @MainActor
    private func submitSearch() {
        let trimmed = trimmedQuery
        guard trimmed.count >= Self.minimumQueryLength else { return }
        beginSearch(trimmed, debounce: false)
    }

    /// Starts (or clears) the search for `trimmed`. A query shorter than two
    /// characters returns to the top stations. Every change bumps the
    /// generation and cancels the previous task, so a late answer from an
    /// older query is dropped by both checks. Earlier results stay on screen
    /// while the next query is on its way; the working slab shows only when
    /// there is nothing to keep.
    @MainActor
    private func beginSearch(_ trimmed: String, debounce: Bool) {
        lastRequestedQuery = trimmed
        searchTask?.cancel()
        searchTask = nil
        generation &+= 1
        let gen = generation

        guard trimmed.count >= Self.minimumQueryLength else {
            isSearching = false
            results = []
            resultQuery = ""
            searchPhase = .idle
            return
        }

        guard let provider = env.providers.provider(for: .radio) else {
            isSearching = false
            results = []
            resultQuery = trimmed
            searchPhase = .idle
            return
        }

        isSearching = true
        if results.isEmpty {
            searchPhase = .searching
        }

        searchTask = Task { @MainActor in
            if debounce {
                do {
                    try await Task.sleep(nanoseconds: Self.debounceNanoseconds)
                } catch {
                    return
                }
                guard !Task.isCancelled, gen == generation else { return }
            }
            let outcome = await RadioView.fetchSearch(provider: provider, query: trimmed, limit: Self.pageSize)
            guard !Task.isCancelled, gen == generation, trimmedQuery == trimmed else { return }
            applySearch(outcome, query: trimmed)
        }
    }

    @MainActor
    private func applySearch(_ outcome: RadioSearchOutcome, query trimmed: String) {
        switch outcome {
        case .cancelled:
            return
        case .loaded(let tracks):
            isSearching = false
            results = tracks
            resultQuery = trimmed
            searchPhase = .results
        case .failed(let message):
            isSearching = false
            results = []
            resultQuery = trimmed
            searchPhase = .failed(message)
        }
    }

    nonisolated private static func fetchSearch(
        provider: any MusicProvider,
        query: String,
        limit: Int
    ) async -> RadioSearchOutcome {
        do {
            let page = try await provider.search(query, kind: .tracks, offset: 0, limit: limit)
            if Task.isCancelled { return .cancelled }
            return .loaded(deduped(page.tracks))
        } catch {
            if Task.isCancelled || error is CancellationError { return .cancelled }
            return .failed(BrowseCopy.errorMessage(for: error, provider: .radio))
        }
    }

    nonisolated private static func deduped(_ tracks: [Track]) -> [Track] {
        var seen = Set<String>()
        var unique: [Track] = []
        unique.reserveCapacity(tracks.count)
        for track in tracks where seen.insert(track.id).inserted {
            unique.append(track)
        }
        return unique
    }

    // MARK: - Loading

    @MainActor
    private func startLoadIfNeeded() async {
        if !hasStartedLoad {
            hasStartedLoad = true
            loadGeneration &+= 1
            let gen = loadGeneration
            let provider = env.providers.provider(for: .radio)
            homeState = .loading
            let outcome = await RadioView.fetchHome(provider: provider)
            guard gen == loadGeneration else { return }
            if case .cancelled = outcome {
                // The view disappeared mid-load: let the next appearance try
                // again instead of leaving the loading slab up forever.
                hasStartedLoad = false
                return
            }
            applyHome(outcome)
        }
        resumeSearchIfNeeded()
    }

    /// Re-runs an active query whose search was cancelled when the view
    /// disappeared (its phase was reset to `.idle`). A search showing results
    /// or a failure is left alone so returning to the tab keeps what was on
    /// screen.
    @MainActor
    private func resumeSearchIfNeeded() {
        let trimmed = trimmedQuery
        guard trimmed.count >= Self.minimumQueryLength else { return }
        guard searchPhase == .idle else { return }
        beginSearch(trimmed, debounce: false)
    }

    @MainActor
    private func retryHome() {
        loadGeneration &+= 1
        let gen = loadGeneration
        let provider = env.providers.provider(for: .radio)
        homeState = .loading
        Task { @MainActor in
            let outcome = await RadioView.fetchHome(provider: provider)
            guard gen == loadGeneration else { return }
            applyHome(outcome)
        }
    }

    /// Pull to refresh: reloads the top stations without flashing the loading
    /// slab, then repeats the search on screen so its rows are just as fresh.
    @MainActor
    private func refresh() async {
        guard let provider = env.providers.provider(for: .radio) else {
            homeState = .unavailable
            return
        }
        loadGeneration &+= 1
        let gen = loadGeneration
        let homeOutcome = await RadioView.fetchHome(provider: provider)
        guard gen == loadGeneration else { return }
        applyHome(homeOutcome)

        let trimmed = trimmedQuery
        guard trimmed.count >= Self.minimumQueryLength else { return }
        lastRequestedQuery = trimmed
        searchTask?.cancel()
        searchTask = nil
        generation &+= 1
        let searchGen = generation
        isSearching = true
        if results.isEmpty {
            searchPhase = .searching
        }
        let searchOutcome = await RadioView.fetchSearch(provider: provider, query: trimmed, limit: Self.pageSize)
        guard searchGen == generation, trimmedQuery == trimmed else { return }
        applySearch(searchOutcome, query: trimmed)
    }

    @MainActor
    private func applyHome(_ outcome: RadioHomeOutcome) {
        switch outcome {
        case .loaded(let shelves):
            homeState = .loaded(shelves)
        case .failed(let message):
            homeState = .failed(message)
        case .unavailable:
            homeState = .unavailable
        case .cancelled:
            break
        }
    }

    nonisolated private static func fetchHome(provider: (any MusicProvider)?) async -> RadioHomeOutcome {
        guard let provider else { return .unavailable }
        do {
            let shelves = try await provider.home()
            if Task.isCancelled { return .cancelled }
            return .loaded(shelves.filter { !$0.items.isEmpty })
        } catch {
            if Task.isCancelled || error is CancellationError { return .cancelled }
            return .failed(BrowseCopy.errorMessage(for: error, provider: .radio))
        }
    }
}

// MARK: - Station row

/// One station in the Radio list: the ordinal in mono (or the now-playing
/// bars for the station that is on), a 44 pt favicon cut 6, the station name
/// over its country and stream facts, and a small `sel` "Live" chip at the far
/// edge. While a top station's track is being resolved the chip becomes a
/// working seal. Tapping plays the station; a long press offers Play, Play
/// next and Add to queue.
private struct StationRow: View {
    @Environment(\.lithicTheme) private var theme

    let title: String
    let subtitle: String?
    let thumbnailURL: String?
    let index: Int
    let isCurrent: Bool
    let isPlaying: Bool
    let isBusy: Bool
    let isLast: Bool
    let onPlay: () -> Void
    let onPlayNext: () -> Void
    let onAddToQueue: () -> Void

    private var trimmedSubtitle: String? {
        guard let subtitle = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !subtitle.isEmpty else {
            return nil
        }
        return subtitle
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onPlay) {
                rowContent
            }
            .buttonStyle(LithicRowButtonStyle(selected: isCurrent, cut: LithicCut.small))
            .disabled(isBusy)
            .contextMenu {
                Button {
                    onPlay()
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                Button {
                    onPlayNext()
                } label: {
                    Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                Button {
                    onAddToQueue()
                } label: {
                    Label("Add to queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(accessibilityLabel))
            .accessibilityValue(Text(accessibilityState))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text("Plays this station now"))

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }

    private var rowContent: some View {
        HStack(spacing: 0) {
            Group {
                if isCurrent {
                    NowPlayingBars(isPlaying: isPlaying)
                        .frame(width: 22, height: 14, alignment: .leading)
                } else {
                    LithicText(String(format: "%02d", index + 1), role: .mono, color: theme.colors.fg3, tracking: 0.4)
                }
            }
            .frame(width: 26, alignment: .leading)

            ArtworkView(thumbnailURL: thumbnailURL, side: 44, cut: LithicCut.artThumb)

            VStack(alignment: .leading, spacing: 2) {
                LithicText(title, role: .row, color: theme.colors.fg, lineLimit: 2)
                if let trimmedSubtitle {
                    LithicText(trimmedSubtitle, role: .detail, color: theme.colors.fg2, lineLimit: 1)
                }
            }
            .padding(.leading, LithicMetrics.sectionTitleGap)

            Spacer(minLength: 8)

            trailingMark
        }
        .padding(.horizontal, LithicMetrics.contentInsetCompact)
        .padding(.vertical, 8)
        .frame(minHeight: 60)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// The Live chip, or a working seal over its footprint while the station's
    /// track is being resolved, so the row's words never reflow.
    private var trailingMark: some View {
        liveChip
            .opacity(isBusy ? 0 : 1)
            .overlay {
                if isBusy {
                    WorkingSeal(size: 14, color: theme.colors.sel)
                }
            }
    }

    private var liveChip: some View {
        HStack(spacing: 4) {
            CutRect(cut: 1)
                .fill(theme.colors.sel)
                .frame(width: 5, height: 5)
            LithicText("Live", role: .monoSm, color: theme.colors.sel, tracking: 1.0, uppercase: true, lineLimit: 1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background {
            CutRect(cut: LithicCut.tooltip)
                .fill(theme.colors.container)
        }
        .overlay {
            CutRect(cut: LithicCut.tooltip)
                .strokeBorder(theme.colors.sel.opacity(0.35), lineWidth: LithicMetrics.hairline)
        }
    }

    private var accessibilityLabel: String {
        var parts: [String] = [title, "Station"]
        if let trimmedSubtitle { parts.append(trimmedSubtitle) }
        return parts.joined(separator: ", ")
    }

    private var accessibilityState: String {
        if isBusy { return "Loading station" }
        guard isCurrent else { return "" }
        return isPlaying ? "Now playing" : "Paused"
    }
}
