import SwiftUI
import Foundation

/// The Search place (06 検索): one field, a source switch over SoundCloud and
/// YouTube Music and a kind chip row for the kinds the chosen provider
/// supports (Tracks, Albums, Artists, Playlists). Typing debounces for 300 ms
/// and asks the chosen provider for the chosen kind; tracks render as a Lithic
/// slab of track rows that play as a queue, while albums, artists and
/// playlists render as browse cards in a responsive grid that push their own
/// pages inside Search's NavigationStack. Both kinds page in more on reaching
/// the end; track results mark the current track. Switching source resets the
/// kind to the
/// source's first supported kind, clears results and paging and restarts the
/// search for the current query at once; switching kind does the same for the
/// new kind. Every state is honest: an invitation before a query, a lapis
/// working seal while the first page is on its way, a plain empty state naming
/// the kind and source when nothing matches, and a retry plaque when the
/// request fails. Clearing the field cancels pending work and returns to the
/// invitation.
struct SearchView: View {
    let onOpenLibrary: () -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var providerID: ProviderID = .soundcloud
    @State private var kind: SearchKind = .tracks
    @State private var query = ""
    @State private var lastRequestedQuery = ""
    @State private var phase: Phase = .idle
    @State private var tracks: [Track] = []
    @State private var items: [BrowseItem] = []
    @State private var resultQuery = ""
    @State private var resultSource: ProviderID = .soundcloud
    @State private var resultKind: SearchKind = .tracks
    @State private var nextToken: String?
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var loadMoreError: String?
    @State private var generation = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var loadMoreTask: Task<Void, Never>?
    @State private var path: [BrowseRoute] = []

    private static let debounceNanoseconds: UInt64 = 300_000_000
    private static let pageSize = 20

    /// What the results area is showing. `.results` with nothing in the active
    /// list is the no-results state; `.searching` only appears when there is
    /// no completed result to keep on screen while the next query is on its
    /// way.
    private enum Phase: Equatable {
        case idle
        case searching
        case results
        case failed(String)
        case unavailable
    }

    private var providerName: String {
        BrowseCopy.providerName(providerID)
    }

    /// The kinds the chosen source supports, in the order it gives them. A
    /// source with no answer falls back to Tracks so the chip row is never
    /// empty.
    private var supportedKinds: [SearchKind] {
        let kinds = env.providers.provider(for: providerID)?.supportedSearchKinds ?? [.tracks]
        return kinds.isEmpty ? [.tracks] : kinds
    }

    /// Whether the settled results hold rows or cards for the result kind.
    private var hasResults: Bool {
        resultKind == .tracks ? !tracks.isEmpty : !items.isEmpty
    }

    private var resultCount: Int {
        resultKind == .tracks ? tracks.count : items.count
    }

    private var moreResultsNoun: String {
        resultKind == .tracks ? "songs" : resultKind.title.lowercased()
    }

    var body: some View {
        let providerAvailable = env.providers.provider(for: providerID) != nil
        NavigationStack(path: $path) {
            searchScroll(providerAvailable: providerAvailable)
                .lithicPaperBackground()
                .navigationDestination(for: BrowseRoute.self) { route in
                    BrowseDestinationView(route: route, onOpen: { item in open(item) })
                }
                .toolbar(.hidden, for: .navigationBar)
        }
        .onAppear {
            resumeSearchIfNeeded()
        }
        .onDisappear {
            cancelTasks()
            generation &+= 1
        }
    }

    // MARK: - Page

    private func searchScroll(providerAvailable: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicPageHead(
                    title: "Search",
                    lead: "Find any song on \(providerName) and play it here.",
                    facts: providerAvailable ? [SpecFact(label: "Source", value: providerName)] : []
                )
                .lithicReveal(0)

                providerSwitch
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(1)

                kindSwitch
                    .padding(.top, 4)
                    .lithicReveal(1)

                LithicSearchField(
                    text: $query,
                    prompt: "Search \(providerName)",
                    isEnabled: providerAvailable,
                    accessibilityLabel: "Search \(providerName)",
                    onSubmit: { submitSearch() }
                )
                .padding(.top, 4)
                .lithicReveal(1)

                searchingZone
                    .padding(.top, 8)

                stateContent(providerAvailable: providerAvailable)
                    .padding(.top, 8)

                LithicColophon(pageID: "search")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 8)
            .padding(.bottom, LithicMetrics.pageInset)
        }
        .scrollDismissesKeyboard(.immediately)
        .onChange(of: query) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            // Whitespace-only edits leave the trimmed query unchanged: keep the
            // current results (or in-flight search) instead of restarting it.
            guard trimmed != lastRequestedQuery else { return }
            beginSearch(trimmed, debounce: true)
        }
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: phase)
    }

    // MARK: - Source and kind switches

    /// The source chips above the kind row. The chosen one wears the `sel`
    /// plane with `onSel` ink (LithicChip); switching restarts the search for
    /// what is already typed.
    private var providerSwitch: some View {
        HStack(spacing: LithicMetrics.chipGap) {
            ForEach(BrowseCopy.catalogProviders, id: \.self) { id in
                LithicChip(title: BrowseCopy.providerName(id), isOn: id == providerID) {
                    selectProvider(id)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: LithicMetrics.hitTarget)
        .accessibilityElement(children: .contain)
    }

    /// The kind chips under the source switch: the chosen source's supported
    /// kinds in its own order, in a horizontal run so small screens and large
    /// Dynamic Type scroll instead of wrapping. The chosen kind wears the
    /// `sel` plane like the source chips.
    private var kindSwitch: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: LithicMetrics.chipGap) {
                ForEach(supportedKinds) { option in
                    LithicChip(title: option.title, isOn: option == kind) {
                        selectKind(option)
                    }
                }
            }
        }
        .frame(minHeight: LithicMetrics.hitTarget)
        .accessibilityElement(children: .contain)
    }

    // MARK: - States

    /// The line under the field while a new query is debounced or in flight
    /// and the previous results are still on screen. Its 18 pt slot is always
    /// reserved so results never jump when the line comes and goes.
    private var searchingZone: some View {
        ZStack(alignment: .leading) {
            if isSearching && phase == .results && hasResults {
                HStack(spacing: 8) {
                    WorkingSeal(size: 12, color: theme.colors.lapis)
                    LithicText("Searching \(providerName)", role: .detail, color: theme.colors.lapis, lineLimit: 1)
                    Spacer(minLength: 0)
                }
                .transition(.opacity)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: isSearching)
    }

    @ViewBuilder
    private func stateContent(providerAvailable: Bool) -> some View {
        if !providerAvailable {
            unavailableState
        } else {
            switch phase {
            case .idle:
                idleState
            case .searching:
                searchingState
            case .results:
                if hasResults {
                    resultsState
                } else {
                    emptyResultsState
                }
            case .failed(let message):
                errorState(message)
            case .unavailable:
                unavailableState
            }
        }
    }

    private var idleState: some View {
        EmptyState(
            systemImage: "magnifyingglass",
            title: "Search \(providerName)",
            message: BrowseCopy.searchIdleMessage(providerID)
        ) {
            LithicPlaqueButton(
                title: "Open library",
                systemImage: "music.note.list",
                tier: .quiet,
                size: .regular,
                action: onOpenLibrary
            )
        }
    }

    private var unavailableState: some View {
        EmptyState(
            systemImage: "cloud.slash",
            title: "\(providerName) is not available",
            message: "Search has no \(providerName) source to ask. Your library still plays on this iPhone."
        ) {
            LithicPlaqueButton(
                title: "Open library",
                systemImage: "music.note.list",
                tier: .quiet,
                size: .regular,
                action: onOpenLibrary
            )
        }
    }

    private var searchingState: some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    WorkingSeal(size: 16, color: theme.colors.lapis)
                    LithicText("Searching \(providerName)", role: .row, color: theme.colors.fg, lineLimit: 1)
                    Spacer(minLength: 0)
                }
                LithicText("Looking for “\(trimmedQuery)”", role: .detail, color: theme.colors.fg2, lineLimit: 2)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Searching \(providerName) for \(trimmedQuery)"))
    }

    private var emptyResultsState: some View {
        let sourceName = BrowseCopy.providerName(resultSource)
        let noun = resultKind.title.lowercased()
        return EmptyState(
            systemImage: "magnifyingglass",
            title: "No \(noun) for “\(resultQuery)” on \(sourceName)",
            message: "Nothing on \(sourceName) matches. Try another spelling."
        )
    }

    private func errorState(_ message: String) -> some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(theme.colors.jasper)
                        .accessibilityHidden(true)
                    LithicText("Search did not finish", role: .row, color: theme.colors.fg, lineLimit: 2)
                }
                LithicText(message, role: .detail, color: theme.colors.fg2)
                    .padding(.top, 4)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    LithicPlaqueButton(
                        title: "Try again",
                        systemImage: "arrow.clockwise",
                        tier: .line,
                        size: .small
                    ) {
                        submitSearch()
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var resultsState: some View {
        VStack(alignment: .leading, spacing: 0) {
            SearchSpecStrip(count: resultCount, query: resultQuery, source: resultSource)
            if resultKind == .tracks {
                trackResults
            } else {
                cardResults
            }
        }
    }

    // MARK: - Track results

    private var trackResults: some View {
        LithicSlab(inset: 0) {
            LazyVStack(spacing: 0) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { pair in
                    LithicTrackRow(
                        track: pair.element,
                        index: pair.offset,
                        tracks: tracks,
                        isLast: pair.offset == tracks.count - 1
                    )
                    .onAppear {
                        if pair.offset == tracks.count - 1 {
                            loadMoreIfNeeded()
                        }
                    }
                }
                if showsResultsFooter {
                    resultsFooter(horizontalInset: LithicMetrics.contentInsetCompact)
                }
            }
        }
        .padding(.top, LithicMetrics.sectionTitleGap)
    }

    // MARK: - Card results

    /// Albums, artists and playlists as browse cards in a two-column (or
    /// wider) adaptive grid inside a slab. Cards fill their column so the grid
    /// has no empty gaps; the last card appearing asks for the next page.
    private var cardColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 132), spacing: LithicMetrics.sectionTitleGap, alignment: .top)]
    }

    private var cardResults: some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: 0) {
                LazyVGrid(columns: cardColumns, alignment: .leading, spacing: LithicMetrics.sectionBelow) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { pair in
                        Button {
                            open(pair.element)
                        } label: {
                            LithicBrowseCard(item: pair.element, fillsWidth: true)
                        }
                        .buttonStyle(LithicBrowseCardButtonStyle())
                        .onAppear {
                            if pair.offset == items.count - 1 {
                                loadMoreIfNeeded()
                            }
                        }
                    }
                }
                if showsResultsFooter {
                    resultsFooter(horizontalInset: 0)
                        .padding(.top, LithicMetrics.sectionTitleGap)
                }
            }
        }
        .padding(.top, LithicMetrics.sectionTitleGap)
    }

    private var showsResultsFooter: Bool {
        isLoadingMore || loadMoreError != nil
    }

    @ViewBuilder
    private func resultsFooter(horizontalInset: CGFloat) -> some View {
        if isLoadingMore {
            VStack(spacing: 0) {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, horizontalInset)
                HStack(spacing: 8) {
                    WorkingSeal(size: 12, color: theme.colors.lapis)
                    LithicText("Finding more \(moreResultsNoun)", role: .detail, color: theme.colors.lapis, lineLimit: 1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, LithicMetrics.contentInsetCompact)
                .frame(minHeight: 48)
                .accessibilityElement(children: .combine)
            }
        } else if let loadMoreError {
            VStack(spacing: 0) {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, horizontalInset)
                HStack(spacing: 8) {
                    LithicText(loadMoreError, role: .detail, color: theme.colors.fg2, lineLimit: 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    LithicPlaqueButton(
                        title: "Try again",
                        systemImage: "arrow.clockwise",
                        tier: .quiet,
                        size: .small
                    ) {
                        loadMore()
                    }
                }
                .padding(.horizontal, LithicMetrics.contentInsetCompact)
                .padding(.vertical, 4)
                .frame(minHeight: 48)
            }
        }
    }

    // MARK: - Search

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The keyboard's Search key: skip the debounce and ask right away.
    @MainActor
    private func submitSearch() {
        let trimmed = trimmedQuery
        guard !trimmed.isEmpty else { return }
        beginSearch(trimmed, debounce: false)
    }

    /// Switches the source chip. The kind resets to the new source's first
    /// supported kind, pending work is cancelled and results/paging are
    /// cleared. With an empty field the page returns to the invitation for the
    /// new source; with a query typed, the search restarts at once so results,
    /// strip and states all speak for the source and kind now chosen.
    @MainActor
    private func selectProvider(_ newID: ProviderID) {
        guard newID != providerID else { return }
        providerID = newID
        let kinds = env.providers.provider(for: newID)?.supportedSearchKinds ?? [.tracks]
        kind = (kinds.isEmpty ? [.tracks] : kinds).first ?? .tracks
        LithicHaptics.select()
        let trimmed = trimmedQuery
        if trimmed.isEmpty {
            resetToIdle()
        } else {
            beginSearch(trimmed, debounce: false, clearResults: true)
        }
    }

    /// Switches the kind chip. Pending work is cancelled, results and paging
    /// are cleared, and the current query is searched at once for the new kind;
    /// an empty field simply returns to the invitation.
    @MainActor
    private func selectKind(_ newKind: SearchKind) {
        guard newKind != kind else { return }
        guard supportedKinds.contains(newKind) else { return }
        kind = newKind
        LithicHaptics.select()
        let trimmed = trimmedQuery
        if trimmed.isEmpty {
            resetToIdle()
        } else {
            beginSearch(trimmed, debounce: false, clearResults: true)
        }
    }

    /// Returning to the page after a cover cancelled a search in flight puts
    /// the request back on its feet instead of leaving the working seal up
    /// with no task behind it.
    @MainActor
    private func resumeSearchIfNeeded() {
        guard isSearching, searchTask == nil else { return }
        let trimmed = trimmedQuery
        if trimmed.isEmpty {
            resetToIdle()
        } else {
            beginSearch(trimmed, debounce: false)
        }
    }

    /// Clears results, paging and pending work and returns to the invitation
    /// for the current source and kind.
    @MainActor
    private func resetToIdle() {
        cancelTasks()
        generation &+= 1
        lastRequestedQuery = ""
        isSearching = false
        isLoadingMore = false
        loadMoreError = nil
        nextToken = nil
        tracks = []
        items = []
        resultQuery = ""
        resultSource = providerID
        resultKind = kind
        phase = .idle
    }

    /// Starts (or restarts) the search for `trimmed` on the chosen source and
    /// kind. Every query change bumps the generation and cancels the previous
    /// task, so a late answer from an older query, kind or source is dropped
    /// both by cancellation and by the generation check. Previous results stay
    /// on screen while a typed query is on its way; a source or kind change
    /// passes `clearResults` so stale rows or cards never sit under the new
    /// chips. The working slab only shows when there is nothing to keep.
    @MainActor
    private func beginSearch(_ trimmed: String, debounce: Bool, clearResults: Bool = false) {
        lastRequestedQuery = trimmed
        cancelTasks()
        generation &+= 1
        let gen = generation
        loadMoreError = nil
        nextToken = nil
        isLoadingMore = false

        guard !trimmed.isEmpty else {
            isSearching = false
            tracks = []
            items = []
            resultQuery = ""
            resultSource = providerID
            resultKind = kind
            phase = .idle
            return
        }

        if clearResults {
            tracks = []
            items = []
        }

        let source = providerID
        let searchKind = kind
        guard let provider = env.providers.provider(for: source) else {
            isSearching = false
            tracks = []
            items = []
            resultQuery = trimmed
            resultSource = source
            resultKind = searchKind
            phase = .unavailable
            return
        }

        isSearching = true
        if tracks.isEmpty && items.isEmpty {
            phase = .searching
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
            await performSearch(
                trimmed,
                source: source,
                kind: searchKind,
                generation: gen,
                provider: provider
            )
        }
    }

    @MainActor
    private func performSearch(
        _ trimmed: String,
        source: ProviderID,
        kind searchKind: SearchKind,
        generation gen: Int,
        provider: any MusicProvider
    ) async {
        do {
            let page = try await provider.search(trimmed, kind: searchKind, offset: 0, limit: Self.pageSize)
            guard !Task.isCancelled, gen == generation, trimmedQuery == trimmed else { return }
            let freshTracks = searchKind == .tracks ? Self.deduped(page.tracks) : []
            let freshItems = searchKind == .tracks ? [] : Self.deduped(page.items)
            let hasFresh = searchKind == .tracks ? !freshTracks.isEmpty : !freshItems.isEmpty
            isSearching = false
            isLoadingMore = false
            loadMoreError = nil
            tracks = freshTracks
            items = freshItems
            resultQuery = trimmed
            resultSource = source
            resultKind = searchKind
            nextToken = hasFresh ? page.next : nil
            phase = .results
        } catch {
            guard !Task.isCancelled, gen == generation, trimmedQuery == trimmed else { return }
            isSearching = false
            isLoadingMore = false
            loadMoreError = nil
            tracks = []
            items = []
            resultQuery = trimmed
            resultSource = source
            resultKind = searchKind
            nextToken = nil
            phase = .failed(BrowseCopy.errorMessage(for: error, provider: source))
        }
    }

    // MARK: - Pagination

    /// Called when the last row or card appears. Asks for the next page only
    /// when the list is settled, has a token, and is not already fetching or
    /// showing a paging error (a failure waits for its inline Try again).
    @MainActor
    private func loadMoreIfNeeded() {
        guard phase == .results,
              hasResults,
              !isSearching,
              !isLoadingMore,
              loadMoreError == nil,
              nextToken != nil else { return }
        loadMore()
    }

    @MainActor
    private func loadMore() {
        guard !isLoadingMore, let token = nextToken else { return }
        let source = providerID
        let searchKind = resultKind
        guard let provider = env.providers.provider(for: source) else { return }
        let gen = generation
        isLoadingMore = true
        loadMoreError = nil
        loadMoreTask?.cancel()
        loadMoreTask = Task { @MainActor in
            do {
                let page = try await provider.searchMore(token)
                guard !Task.isCancelled, gen == generation else { return }
                isLoadingMore = false
                let freshCount: Int
                if searchKind == .tracks {
                    let existing = Set(tracks.map(\.id))
                    let fresh = page.tracks.filter { !existing.contains($0.id) }
                    freshCount = fresh.count
                    if !fresh.isEmpty {
                        tracks.append(contentsOf: fresh)
                    }
                } else {
                    let existing = Set(items.map(\.id))
                    let fresh = page.items.filter { !existing.contains($0.id) }
                    freshCount = fresh.count
                    if !fresh.isEmpty {
                        items.append(contentsOf: fresh)
                    }
                }
                // A page with nothing new, or the same token again, ends the
                // run instead of asking for the same rows forever.
                if freshCount == 0 || page.next == token {
                    nextToken = nil
                } else {
                    nextToken = page.next
                }
            } catch {
                guard !Task.isCancelled, gen == generation else { return }
                isLoadingMore = false
                loadMoreError = BrowseCopy.errorMessage(for: error, provider: source)
            }
        }
    }

    // MARK: - Navigation

    @MainActor
    private func open(_ item: BrowseItem) {
        guard let route = BrowseRoute(item: item) else { return }
        LithicHaptics.select()
        path.append(route)
    }

    // MARK: - Helpers

    @MainActor
    private func cancelTasks() {
        searchTask?.cancel()
        searchTask = nil
        loadMoreTask?.cancel()
        loadMoreTask = nil
    }

    private static func deduped(_ tracks: [Track]) -> [Track] {
        var seen = Set<String>()
        var unique: [Track] = []
        unique.reserveCapacity(tracks.count)
        for track in tracks where seen.insert(track.id).inserted {
            unique.append(track)
        }
        return unique
    }

    private static func deduped(_ items: [BrowseItem]) -> [BrowseItem] {
        var seen = Set<String>()
        var unique: [BrowseItem] = []
        unique.reserveCapacity(items.count)
        for item in items where seen.insert(item.id).inserted {
            unique.append(item)
        }
        return unique
    }
}

// MARK: - Results spec strip

/// The strip over the results: how many results came back, the source they
/// came from, and the query they answer, set like a page head's spec strip
/// (mono capitals in `fg3`, values in `fg`, 18 apart). The first two facts hold
/// their width and the query takes what is left, truncating at the tail when
/// it is long.
private struct SearchSpecStrip: View {
    let count: Int
    let query: String
    let source: ProviderID

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            fact(label: "Results", value: TimeFormat.count(count))
                .fixedSize(horizontal: true, vertical: false)
            fact(label: "Source", value: BrowseCopy.providerName(source))
                .fixedSize(horizontal: true, vertical: false)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                LithicText("Query", role: .monoSm, color: theme.colors.fg3, tracking: 1.2, uppercase: true, lineLimit: 1)
                    .fixedSize(horizontal: true, vertical: false)
                LithicText(query, role: .monoSm, color: theme.colors.fg, tracking: 1.2, lineLimit: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilitySummary))
    }

    private var accessibilitySummary: String {
        let noun = count == 1 ? "1 result" : "\(count) results"
        return "\(noun) from \(BrowseCopy.providerName(source)) for \(query)"
    }

    private func fact(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            LithicText(label, role: .monoSm, color: theme.colors.fg3, tracking: 1.2, uppercase: true, lineLimit: 1)
            LithicText(value, role: .monoSm, color: theme.colors.fg, tracking: 1.2, lineLimit: 1)
        }
    }
}
