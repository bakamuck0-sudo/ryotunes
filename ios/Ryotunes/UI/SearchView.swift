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
/// new kind. Every state is honest: an invitation (or recent searches) before
/// a query, a lapis working seal while the first page is on its way, a plain
/// empty state naming the kind and source when nothing matches, and a retry
/// plaque when the request fails. Clearing the field cancels pending work and
/// returns to the invitation.
///
/// Pass 8 adds recent searches (while the field is empty, up to 8, tap to
/// search again, remove one or clear all), YouTube Music suggestions while
/// typing (debounced 200 ms, up to 6, tap to search), and pasted links: a
/// YouTube playlist link pushes its playlist page, a YouTube video link
/// resolves and plays the track, and a Spotify link says inline that Spotify
/// isn't available on this iPhone. Plain queries are recorded in the recent
/// list when submitted.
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
    @State private var recents: [String] = []
    @State private var suggestions: [String] = []
    @State private var suggestionTask: Task<Void, Never>?
    @State private var suggestionGeneration = 0
    @State private var linkTask: Task<Void, Never>?
    @State private var isResolvingLink = false

    private static let debounceNanoseconds: UInt64 = 300_000_000
    private static let suggestionDebounceNanoseconds: UInt64 = 200_000_000
    private static let pageSize = 20
    private static let maxSuggestions = 6

    /// What the results area is showing. `.results` with nothing in the active
    /// list is the no-results state; `.searching` only appears when there is
    /// no completed result to keep on screen while the next query is on its
    /// way.
    private enum Phase: Equatable {
        case idle
        case searching
        case results
        case failed(String)
        case linkFailed(String)
        case notice(String)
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
            recents = SearchRecents.load(from: env.settings)
            resumeSearchIfNeeded()
        }
        .onDisappear {
            cancelTasks()
            cancelSuggestionTask()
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

                if showsSuggestions {
                    suggestionSection
                        .padding(.top, 8)
                        .transition(.opacity)
                }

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
            scheduleSuggestions(for: trimmed)
            beginSearch(trimmed, debounce: true)
        }
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: phase)
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: suggestions)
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

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showsSuggestions: Bool {
        isSearching && !suggestions.isEmpty && !trimmedQuery.isEmpty
    }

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
        if isResolvingLink {
            linkResolvingState
        } else if !providerAvailable {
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
                errorState(title: "Search did not finish", message: message)
            case .linkFailed(let message):
                errorState(title: "Could not open the link", message: message)
            case .notice(let message):
                noticeState(message)
            case .unavailable:
                unavailableState
            }
        }
    }

    private var linkResolvingState: some View {
        LithicLoadSlab(
            title: "Opening link",
            detail: "Looking up this video on YouTube Music."
        )
    }

    @ViewBuilder
    private var idleState: some View {
        if recents.isEmpty {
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
        } else {
            recentSearchesSection
        }
    }

    private var recentSearchesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 13) {
                LithicText("Recent searches", role: .section, color: theme.colors.fg, lineLimit: 1)
                    .layoutPriority(1)
                Rectangle()
                    .fill(theme.colors.vein)
                    .frame(height: LithicMetrics.hairline)
                    .frame(maxWidth: .infinity)
                LithicPlaqueButton(
                    title: "Clear",
                    systemImage: "xmark",
                    tier: .quiet,
                    size: .small
                ) {
                    clearRecents()
                }
                .accessibilityLabel(Text("Clear recent searches"))
                .accessibilityHint(Text("Removes every recent search"))
            }
            .frame(minHeight: 28)
            .accessibilityElement(children: .contain)

            LithicSlab(inset: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(recents.enumerated()), id: \.offset) { pair in
                        RecentSearchRow(
                            query: pair.element,
                            isLast: pair.offset == recents.count - 1,
                            onSelect: { runQuery(pair.element) },
                            onRemove: { removeRecent(pair.element) }
                        )
                    }
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private var suggestionSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Suggestions", mark: TimeFormat.count(suggestions.count))
            LithicSlab(inset: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.offset) { pair in
                        SuggestionRow(
                            text: pair.element,
                            isLast: pair.offset == suggestions.count - 1
                        ) {
                            runQuery(pair.element)
                        }
                    }
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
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

    private func errorState(title: String, message: String) -> some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(theme.colors.jasper)
                        .accessibilityHidden(true)
                    LithicText(title, role: .row, color: theme.colors.fg, lineLimit: 2)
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

    /// An inline notice under the field: a Spotify link's honest "not on this
    /// iPhone" line, a malformed link's reason, or the hint that a pasted link
    /// opens when Search is pressed.
    private func noticeState(_ message: String) -> some View {
        LithicSlab {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.colors.lapis)
                    .accessibilityHidden(true)
                LithicText(message, role: .row, color: theme.colors.fg)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(message))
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

    /// The keyboard's Search key (and the error slab's "Try again"): links
    /// open or explain themselves; plain queries skip the debounce, are
    /// recorded in the recent list and search at once.
    @MainActor
    private func submitSearch() {
        let trimmed = trimmedQuery
        guard !trimmed.isEmpty else { return }
        handleSubmit(trimmed)
    }

    @MainActor
    private func handleSubmit(_ raw: String) {
        let youtubeLink = LinkParser.parseYouTube(raw)
        switch youtubeLink {
        case .playlist(let id, let rawID, let watch):
            if watch && rawID.hasPrefix("RD") && !rawID.hasPrefix("RDCLAK") {
                // Watch-only radios and mixes have no browseable playlist page;
                // let them fall through to a normal search, as the desktop does.
                beginNormalSubmit(raw)
            } else {
                openPlaylistLink(id: id)
            }
            return
        case .track(let videoID):
            resolveTrackLink(videoID: videoID, rawQuery: raw)
            return
        case .failure:
            break
        }
        let spotifyLink = LinkParser.parseSpotify(raw)
        switch spotifyLink {
        case .item(_, _):
            showLinkNotice("Spotify isn't available on this iPhone.")
            return
        case .failure:
            break
        }
        // Only a link-shaped input gets a parser message; plain query text
        // (even with a colon in it) searches normally.
        guard Self.looksLikeLink(raw) else {
            beginNormalSubmit(raw)
            return
        }
        let lower = raw.lowercased()
        let spotifyShaped = lower.hasPrefix("spotify:") || lower.contains("open.spotify.com")
        let spotifyMessage = Self.failureMessage(spotifyLink)
        let youtubeMessage = Self.failureMessage(youtubeLink)
        if spotifyShaped, let spotifyMessage {
            showLinkNotice(spotifyMessage)
        } else if let youtubeMessage {
            showLinkNotice(youtubeMessage)
        } else if let spotifyMessage {
            showLinkNotice(spotifyMessage)
        } else {
            showLinkNotice("That link could not be read.")
        }
    }

    private static func failureMessage(_ link: YouTubeLink) -> String? {
        guard case .failure(let reason, let message) = link, reason != "not-link", !message.isEmpty else {
            return nil
        }
        return message
    }

    private static func failureMessage(_ link: SpotifyLink) -> String? {
        guard case .failure(let reason, let message) = link, reason != "not-link", !message.isEmpty else {
            return nil
        }
        return message
    }

    @MainActor
    private func beginNormalSubmit(_ trimmed: String) {
        recents = SearchRecents.record(trimmed, in: env.settings)
        suggestions = []
        cancelSuggestionTask()
        beginSearch(trimmed, debounce: false)
    }

    /// Runs a recent search or a suggestion as a search right away.
    @MainActor
    private func runQuery(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query = trimmed
        beginNormalSubmit(trimmed)
    }

    @MainActor
    private func openPlaylistLink(id: String) {
        let route = BrowseRoute.playlist(
            provider: .youtube,
            id: id,
            title: "Playlist",
            thumbnailURL: nil,
            isAlbum: false
        )
        LithicHaptics.select()
        resetToIdle()
        query = ""
        path.append(route)
    }

    @MainActor
    private func resolveTrackLink(videoID: String, rawQuery: String) {
        cancelTasks()
        cancelSuggestionTask()
        generation &+= 1
        let gen = generation
        suggestions = []
        isSearching = false
        isLoadingMore = false
        loadMoreError = nil
        nextToken = nil
        tracks = []
        items = []
        resultQuery = rawQuery
        resultSource = .youtube
        resultKind = .tracks
        phase = .idle
        guard let provider = env.providers.provider(for: .youtube) else {
            phase = .unavailable
            return
        }
        isResolvingLink = true
        let playback = env.playback
        linkTask = Task { @MainActor in
            do {
                let track = try await provider.track(id: videoID)
                guard !Task.isCancelled, gen == generation else { return }
                isResolvingLink = false
                playback.play(tracks: [track], startingAt: 0)
                LithicHaptics.tap()
                resetToIdle()
                query = ""
            } catch {
                guard !Task.isCancelled, gen == generation else { return }
                isResolvingLink = false
                if error is CancellationError { return }
                phase = .linkFailed(BrowseCopy.errorMessage(for: error, provider: .youtube))
            }
        }
    }

    @MainActor
    private func showLinkNotice(_ message: String) {
        cancelTasks()
        cancelSuggestionTask()
        generation &+= 1
        lastRequestedQuery = trimmedQuery
        suggestions = []
        isSearching = false
        isLoadingMore = false
        loadMoreError = nil
        nextToken = nil
        tracks = []
        items = []
        resultQuery = trimmedQuery
        resultSource = providerID
        resultKind = kind
        phase = .notice(message)
    }

    @MainActor
    private func clearRecents() {
        SearchRecents.clear(in: env.settings)
        recents = []
        LithicHaptics.select()
    }

    @MainActor
    private func removeRecent(_ query: String) {
        var updated = SearchRecents.load(from: env.settings)
        updated.removeAll { $0.caseInsensitiveCompare(query) == .orderedSame }
        if let data = try? JSONEncoder().encode(updated),
           let json = String(data: data, encoding: .utf8) {
            try? env.settings.set(json, for: SearchRecents.key)
        }
        recents = SearchRecents.load(from: env.settings)
        LithicHaptics.select()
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
        scheduleSuggestions(for: trimmed)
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
        cancelSuggestionTask()
        generation &+= 1
        lastRequestedQuery = ""
        isSearching = false
        isLoadingMore = false
        loadMoreError = nil
        nextToken = nil
        tracks = []
        items = []
        suggestions = []
        resultQuery = ""
        resultSource = providerID
        resultKind = kind
        phase = .idle
        recents = SearchRecents.load(from: env.settings)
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
            recents = SearchRecents.load(from: env.settings)
            return
        }

        // A pasted link is not searched as words: wait for the Search key,
        // which opens or explains it.
        if debounce, Self.looksLikeLink(trimmed) {
            isSearching = false
            tracks = []
            items = []
            resultQuery = trimmed
            resultSource = providerID
            resultKind = kind
            phase = .notice("Tap Search to open this link.")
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
            cancelSuggestionTask()
            suggestions = []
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
            cancelSuggestionTask()
            suggestions = []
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

    /// Suggestions come from YouTube Music only, debounced 200 ms, capped at
    /// six, and are dropped when the query, provider or generation moves on.
    @MainActor
    private func scheduleSuggestions(for trimmed: String) {
        cancelSuggestionTask()
        guard providerID == .youtube,
              !trimmed.isEmpty,
              !Self.looksLikeLink(trimmed),
              let provider = env.providers.provider(for: .youtube),
              let suggesting = provider as? any Suggesting else {
            suggestions = []
            return
        }
        let gen = suggestionGeneration
        suggestionTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: Self.suggestionDebounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled, gen == suggestionGeneration else { return }
            do {
                let raw = try await suggesting.suggest(trimmed)
                guard !Task.isCancelled, gen == suggestionGeneration, trimmedQuery == trimmed else { return }
                var seen = Set<String>()
                var picked: [String] = []
                for suggestion in raw {
                    let text = suggestion.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    let key = text.lowercased()
                    guard seen.insert(key).inserted else { continue }
                    picked.append(text)
                    if picked.count == Self.maxSuggestions { break }
                }
                suggestions = picked
            } catch {
                guard !Task.isCancelled, gen == suggestionGeneration else { return }
                suggestions = []
            }
        }
    }

    @MainActor
    private func cancelSuggestionTask() {
        suggestionTask?.cancel()
        suggestionTask = nil
        suggestionGeneration &+= 1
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
        linkTask?.cancel()
        linkTask = nil
        isResolvingLink = false
    }

    /// True when the text is a link the parsers accept or is shaped like a
    /// YouTube/Spotify URL. Plain query text (including text with a colon)
    /// stays false so it searches normally.
    private static func looksLikeLink(_ text: String) -> Bool {
        switch LinkParser.parseYouTube(text) {
        case .playlist(_, _, _), .track(_):
            return true
        case .failure:
            break
        }
        switch LinkParser.parseSpotify(text) {
        case .item(_, _):
            return true
        case .failure:
            break
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.contains("://") || trimmed.hasPrefix("spotify:") {
            return true
        }
        let hosts: Set<String> = [
            "youtube.com", "www.youtube.com", "m.youtube.com",
            "music.youtube.com", "youtu.be", "open.spotify.com"
        ]
        let authority = trimmed
            .split(whereSeparator: { $0 == "/" || $0 == "?" || $0 == "#" })
            .first
            .map(String.init) ?? ""
        let host = authority.split(separator: ":").first.map(String.init) ?? authority
        return hosts.contains(host)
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

// MARK: - Recent searches and suggestions

/// One recent query: a clock glyph, the words, and a separate 44 pt remove
/// button at the far edge. Tapping the words runs the search again.
private struct RecentSearchRow: View {
    let query: String
    let isLast: Bool
    let onSelect: () -> Void
    let onRemove: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button(action: onSelect) {
                    HStack(spacing: 0) {
                        Image(systemName: "clock")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(theme.colors.fg3)
                            .frame(width: 26, alignment: .leading)
                            .accessibilityHidden(true)
                        LithicText(query, role: .row, color: theme.colors.fg, lineLimit: 1)
                        Spacer(minLength: 8)
                    }
                    .padding(.leading, LithicMetrics.contentInsetCompact)
                    .frame(minHeight: 56)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(LithicRowButtonStyle(cut: LithicCut.small))
                .accessibilityLabel(Text("Search for \(query)"))
                .accessibilityHint(Text("Searches again for this recent query"))

                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.colors.fg3)
                        .frame(width: LithicMetrics.hitTarget, height: LithicMetrics.hitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Remove \(query) from recent searches"))
                .padding(.trailing, 4)
            }
            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }
}

/// One YouTube Music suggestion while the query is on its way: a search
/// glyph and the suggested words. Tapping searches for it at once.
private struct SuggestionRow: View {
    let text: String
    let isLast: Bool
    let onSelect: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onSelect) {
                HStack(spacing: 0) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.colors.fg3)
                        .frame(width: 26, alignment: .leading)
                        .accessibilityHidden(true)
                    LithicText(text, role: .row, color: theme.colors.fg, lineLimit: 1)
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.colors.fg3)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, LithicMetrics.contentInsetCompact)
                .frame(minHeight: 56)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(LithicRowButtonStyle(cut: LithicCut.small))
            .accessibilityLabel(Text("Search for \(text)"))
            .accessibilityHint(Text("Searches for this suggestion"))
            .accessibilityAddTraits(.isButton)

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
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
