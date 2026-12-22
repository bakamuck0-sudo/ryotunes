import SwiftUI
import Foundation

/// The Search place (06 検索): one field and a source switch over SoundCloud
/// and YouTube Music. Typing debounces for 300 ms and asks the chosen provider
/// for songs; the results sit in a Lithic slab of track rows that play as a
/// queue, page in more on reaching the end, and mark the current track.
/// Switching source restarts the search for the current query at once. Every
/// state is honest: an invitation before a query, a lapis working seal while
/// the first page is on its way, a plain empty state when nothing matches, and
/// a retry plaque when the request fails. Clearing the field cancels pending
/// work and returns to the invitation.
struct SearchView: View {
    let onOpenLibrary: () -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var providerID: ProviderID = .soundcloud
    @State private var query = ""
    @State private var lastRequestedQuery = ""
    @State private var phase: Phase = .idle
    @State private var results: [Track] = []
    @State private var resultQuery = ""
    @State private var resultSource: ProviderID = .soundcloud
    @State private var nextToken: String?
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var loadMoreError: String?
    @State private var generation = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var loadMoreTask: Task<Void, Never>?

    private static let debounceNanoseconds: UInt64 = 300_000_000
    private static let pageSize = 20

    /// What the results area is showing. `.results` with an empty list is the
    /// no-results state; `.searching` only appears when there is no completed
    /// result to keep on screen while the next query is on its way.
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

    var body: some View {
        let providerAvailable = env.providers.provider(for: providerID) != nil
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
        .onDisappear {
            cancelTasks()
            generation &+= 1
        }
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: phase)
    }

    // MARK: - Source switch

    /// The source chips above the field. The chosen one wears the `sel` plane
    /// with `onSel` ink (LithicChip); switching restarts the search for what is
    /// already typed.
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

    // MARK: - States

    /// The line under the field while a new query is debounced or in flight
    /// and the previous results are still on screen. Its 18 pt slot is always
    /// reserved so results never jump when the line comes and goes.
    private var searchingZone: some View {
        ZStack(alignment: .leading) {
            if isSearching && phase == .results && !results.isEmpty {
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
                if results.isEmpty {
                    emptyResultsState
                } else {
                    resultsState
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
        EmptyState(
            systemImage: "magnifyingglass",
            title: "No results for “\(resultQuery)”",
            message: "Nothing on \(providerName) matches. Try another spelling."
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
            SearchSpecStrip(count: results.count, query: resultQuery, source: resultSource)
            LithicSlab(inset: 0) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { pair in
                        LithicTrackRow(
                            track: pair.element,
                            index: pair.offset,
                            tracks: results,
                            isLast: pair.offset == results.count - 1
                        )
                        .onAppear {
                            if pair.offset == results.count - 1 {
                                loadMoreIfNeeded()
                            }
                        }
                    }
                    if showsResultsFooter {
                        resultsFooter
                    }
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private var showsResultsFooter: Bool {
        isLoadingMore || loadMoreError != nil
    }

    @ViewBuilder
    private var resultsFooter: some View {
        if isLoadingMore {
            VStack(spacing: 0) {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
                HStack(spacing: 8) {
                    WorkingSeal(size: 12, color: theme.colors.lapis)
                    LithicText("Finding more songs", role: .detail, color: theme.colors.lapis, lineLimit: 1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, LithicMetrics.contentInsetCompact)
                .frame(minHeight: 48)
                .accessibilityElement(children: .combine)
            }
        } else if let loadMoreError {
            VStack(spacing: 0) {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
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

    /// Switches the source chip. With an empty field the page simply returns
    /// to the invitation for the new source; with a query typed, the search
    /// restarts at once so results, strip and states all speak for the source
    /// now chosen.
    @MainActor
    private func selectProvider(_ newID: ProviderID) {
        guard newID != providerID else { return }
        providerID = newID
        LithicHaptics.select()
        let trimmed = trimmedQuery
        if trimmed.isEmpty {
            cancelTasks()
            generation &+= 1
            lastRequestedQuery = ""
            isSearching = false
            isLoadingMore = false
            loadMoreError = nil
            nextToken = nil
            results = []
            resultQuery = ""
            phase = .idle
        } else {
            beginSearch(trimmed, debounce: false)
        }
    }

    /// Starts (or restarts) the search for `trimmed` on the chosen source.
    /// Every query change bumps the generation and cancels the previous task,
    /// so a late answer from an older query or the other provider is dropped
    /// both by cancellation and by the generation check. Previous results stay
    /// on screen while the next query is on its way; the working slab only
    /// shows when there is nothing to keep.
    @MainActor
    private func beginSearch(_ trimmed: String, debounce: Bool) {
        lastRequestedQuery = trimmed
        cancelTasks()
        generation &+= 1
        let gen = generation
        loadMoreError = nil
        nextToken = nil
        isLoadingMore = false

        guard !trimmed.isEmpty else {
            isSearching = false
            results = []
            resultQuery = ""
            phase = .idle
            return
        }

        let source = providerID
        guard let provider = env.providers.provider(for: source) else {
            isSearching = false
            results = []
            resultQuery = trimmed
            resultSource = source
            phase = .unavailable
            return
        }

        isSearching = true
        if results.isEmpty {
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
            await performSearch(trimmed, source: source, generation: gen, provider: provider)
        }
    }

    @MainActor
    private func performSearch(_ trimmed: String, source: ProviderID, generation gen: Int, provider: any MusicProvider) async {
        do {
            let page = try await provider.search(trimmed, kind: .tracks, offset: 0, limit: Self.pageSize)
            guard !Task.isCancelled, gen == generation, trimmedQuery == trimmed else { return }
            let fresh = Self.deduped(page.tracks)
            isSearching = false
            isLoadingMore = false
            loadMoreError = nil
            results = fresh
            resultQuery = trimmed
            resultSource = source
            nextToken = fresh.isEmpty ? nil : page.next
            phase = .results
        } catch {
            guard !Task.isCancelled, gen == generation, trimmedQuery == trimmed else { return }
            isSearching = false
            isLoadingMore = false
            loadMoreError = nil
            results = []
            resultQuery = trimmed
            resultSource = source
            nextToken = nil
            phase = .failed(BrowseCopy.errorMessage(for: error, provider: source))
        }
    }

    // MARK: - Pagination

    /// Called when the last row appears. Asks for the next page only when the
    /// list is settled, has a token, and is not already fetching or showing a
    /// paging error (a failure waits for its inline Try again).
    @MainActor
    private func loadMoreIfNeeded() {
        guard phase == .results,
              !results.isEmpty,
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
                let existing = Set(results.map(\.id))
                let fresh = page.tracks.filter { !existing.contains($0.id) }
                if !fresh.isEmpty {
                    results.append(contentsOf: fresh)
                }
                // A page with nothing new, or the same token again, ends the
                // run instead of asking for the same rows forever.
                if fresh.isEmpty || page.next == token {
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
}

// MARK: - Results spec strip

/// The strip over the results: how many songs came back, the source they came
/// from, and the query they answer, set like a page head's spec strip (mono
/// capitals in `fg3`, values in `fg`, 18 apart). The first two facts hold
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
