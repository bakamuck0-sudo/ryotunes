import SwiftUI
import Foundation

/// What one provider's Home call has produced so far.
private enum ProviderHomeState: Equatable {
    case loading
    case loaded([Shelf])
    case failed(String)
    case unavailable
}

/// The outcome of one `home()` call, carried back to the main actor.
private enum HomeFetchOutcome: Sendable {
    case loaded([Shelf])
    case failed(String)
    case unavailable
    case cancelled
}

/// The Home cover (00 表紙): what is playing, "Jump back in" (the last two
/// weeks' distinct plays), "Picked for you" (ranked from the loaded shelves,
/// recent plays and top artists), the shelves SoundCloud, YouTube Music and
/// TIDAL have for today, "Your listening" (a week datasheet, two 14-day
/// readings and a way into the Recap), and what lives on this iPhone. Each
/// provider is asked at once; each keeps its own loading, error and retry
/// state so one failing never hides another. TIDAL's block appears only when
/// signed in with shelves to show (signed out → no block, no error). Shelves
/// push playlist and artist pages inside the place's own NavigationStack; song
/// cards resolve their track and play.
struct HomeView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let onOpenNowPlaying: () -> Void
    let onOpenLibrary: () -> Void

    /// Providers Home counts as sources and asks for shelves: the catalogue
    /// providers plus TIDAL (signed-out TIDAL answers with no shelves).
    private static let homeProviders: [ProviderID] = BrowseCopy.catalogProviders + [.tidal]
    private static let readingDays = 14
    private static let jumpBackWindow: TimeInterval = 14 * 86_400

    @State private var path: [BrowseRoute] = []
    @State private var providerStates: [ProviderID: ProviderHomeState] = [
        .soundcloud: .loading,
        .youtube: .loading,
        .tidal: .loading
    ]
    @State private var hasStartedLoad = false
    @State private var loadGeneration = 0
    @State private var retryGenerations: [ProviderID: Int] = [:]
    @State private var loadTask: Task<Void, Never>?
    @State private var pendingSongID: String?
    @State private var recentTracks: [Track] = []
    @State private var listeningDays: ListeningDays?
    @State private var listeningStats: ListeningStats?
    @State private var hasLoadedInsights = false
    @State private var pickedItems: [BrowseItem] = []

    var body: some View {
        NavigationStack(path: $path) {
            homeScroll
                .lithicPaperBackground()
                .navigationDestination(for: BrowseRoute.self) { route in
                    BrowseDestinationView(route: route, onOpen: { item in open(item) })
                }
                .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: Page

    private var homeScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicPageHead(
                    title: "Ryotunes",
                    lead: "Now playing, shelves from SoundCloud, YouTube Music and TIDAL, and what lives on this iPhone.",
                    facts: [
                        SpecFact(label: "Songs", value: TimeFormat.count(env.library.tracks.count)),
                        SpecFact(label: "Queue", value: TimeFormat.count(env.playback.queue.count)),
                        SpecFact(label: "Sources", value: TimeFormat.count(sourceCount))
                    ]
                )
                .lithicReveal(0)

                LithicSectionHead(title: "Now playing", mark: LithicOrdinal.mark(1, of: sectionTotal))
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(1)
                HomeNowPlayingCard(onOpen: onOpenNowPlaying, onOpenLibrary: onOpenLibrary)
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(1)

                if showsJumpBackIn {
                    LithicBrowseShelf(
                        title: "Jump back in",
                        mark: LithicOrdinal.mark(jumpBackInNumber, of: sectionTotal),
                        items: jumpBackInItems,
                        busyItemID: pendingSongID,
                        onSelect: { item in handle(item) }
                    )
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(2)
                }

                if showsPicked {
                    LithicBrowseShelf(
                        title: "Picked for you",
                        mark: LithicOrdinal.mark(pickedNumber, of: sectionTotal),
                        items: pickedItems,
                        busyItemID: pendingSongID,
                        onSelect: { item in handle(item) }
                    )
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(2)
                }

                providerBlocks
                    .padding(.top, LithicMetrics.headerBottom)

                if showsNothingToBrowse {
                    EmptyState(
                        systemImage: "square.grid.2x2",
                        title: "Nothing to browse yet",
                        message: "SoundCloud, YouTube Music and TIDAL have no shelves to show right now. Your library still plays on this iPhone."
                    ) {
                        LithicPlaqueButton(
                            title: "Open library",
                            systemImage: "music.note.list",
                            tier: .quiet,
                            size: .regular,
                            action: onOpenLibrary
                        )
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(2)
                }

                yourListeningSection
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(3)

                LithicSectionHead(title: "On this iPhone", mark: LithicOrdinal.mark(onThisPhoneNumber, of: sectionTotal))
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(3)
                factsSlab
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(3)

                LithicColophon(pageID: "home")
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
            refreshInsights()
            await startLoadIfNeeded()
        }
        .onChange(of: path) { _, _ in
            refreshInsights()
        }
        .onChange(of: providerStates) { _, _ in
            recomputePicked()
        }
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: providerStates)
    }

    // MARK: Sections

    private var sourceCount: Int {
        1 + Self.homeProviders.filter { env.providers.provider(for: $0) != nil }.count
    }

    private var sourceSummary: String {
        var names = ["Local files"]
        for id in Self.homeProviders where env.providers.provider(for: id) != nil {
            names.append(BrowseCopy.providerName(id))
        }
        return names.joined(separator: ", ")
    }

    private var factsSlab: some View {
        let tracks = env.library.tracks
        return LithicSlab {
            VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                LithicFacts(rows: [
                    LithicFact(label: "Songs", value: TimeFormat.count(tracks.count)),
                    LithicFact(label: "Listening time", value: TimeFormat.total(tracks.reduce(0) { $0 + $1.duration })),
                    LithicFact(label: "Kept on", value: "This iPhone"),
                    LithicFact(label: "Sources", value: sourceSummary)
                ])
                LithicHairline(color: theme.colors.vein)
                HStack {
                    LithicPlaqueButton(
                        title: "Open library",
                        systemImage: "music.note.list",
                        tier: .quiet,
                        size: .small,
                        action: onOpenLibrary
                    )
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: Jump back in, Picked for you and Your listening

    private var jumpBackInItems: [BrowseItem] {
        recentTracks.map { track in
            BrowseItem(
                id: track.id,
                kind: .song,
                title: track.title,
                subtitle: track.artistLine,
                thumbnailURL: track.thumbnailURL.flatMap { URL(string: $0) },
                provider: track.source
            )
        }
    }

    private var showsJumpBackIn: Bool {
        !jumpBackInItems.isEmpty
    }

    private var showsPicked: Bool {
        !pickedItems.isEmpty
    }

    private var loadedShelfItems: [BrowseItem] {
        var items: [BrowseItem] = []
        for id in visibleProviders {
            if case .loaded(let shelves) = state(for: id) {
                for shelf in shelves {
                    items.append(contentsOf: shelf.items)
                }
            }
        }
        return items
    }

    private var listeningFacts: [LithicFact] {
        guard hasLoadedInsights, let stats = listeningStats else { return [] }
        var rows: [LithicFact] = []
        if stats.plays > 0 {
            rows.append(LithicFact(label: "Plays this week", value: "\(stats.plays)"))
        }
        if stats.knownDurationSeconds > 0 {
            rows.append(LithicFact(
                label: "Time listening",
                value: InsightCopy.listeningTime(seconds: stats.knownDurationSeconds)
            ))
        }
        if let artist = stats.topArtists.first {
            let name = artist.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                rows.append(LithicFact(label: "Top artist", value: name))
            }
        }
        if let track = stats.topTracks.first {
            let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                let artists = track.artists.trimmingCharacters(in: .whitespacesAndNewlines)
                rows.append(LithicFact(
                    label: "Top song",
                    value: artists.isEmpty ? title : "\(title), \(artists)"
                ))
            }
        }
        return rows
    }

    private var readingDays: [DailyListening] {
        guard hasLoadedInsights, let days = listeningDays?.days, days.count >= 2 else { return [] }
        return days
    }

    private var totalPlaysInReading: Int {
        readingDays.reduce(0) { $0 + $1.plays }
    }

    private var totalSecondsInReading: Int64 {
        readingDays.reduce(0) { $0 + $1.knownDurationSeconds }
    }

    private var showsListeningCharts: Bool {
        !readingDays.isEmpty && totalPlaysInReading > 0
    }

    private var showsListeningQuiet: Bool {
        hasLoadedInsights && totalPlaysInReading == 0
    }

    private var hasListeningContent: Bool {
        !listeningFacts.isEmpty || showsListeningCharts || showsListeningQuiet
    }

    private var yourListeningSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(
                title: "Your listening",
                mark: LithicOrdinal.mark(yourListeningNumber, of: sectionTotal)
            )
            LithicSlab {
                VStack(alignment: .leading, spacing: 0) {
                    if !listeningFacts.isEmpty {
                        LithicFacts(rows: listeningFacts)
                    }
                    if showsListeningCharts {
                        if !listeningFacts.isEmpty {
                            LithicHairline(color: theme.colors.vein)
                                .padding(.vertical, LithicMetrics.sectionTitleGap)
                        }
                        listeningReadings
                    } else if showsListeningQuiet {
                        if !listeningFacts.isEmpty {
                            LithicHairline(color: theme.colors.vein)
                                .padding(.top, LithicMetrics.sectionTitleGap)
                        }
                        LithicText(
                            "Play something and your days draw here.",
                            role: .body,
                            color: theme.colors.fg2
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, listeningFacts.isEmpty ? 0 : LithicMetrics.sectionTitleGap)
                    }
                    if hasListeningContent {
                        LithicHairline(color: theme.colors.vein)
                            .padding(.top, LithicMetrics.sectionTitleGap)
                    }
                    HStack(spacing: 8) {
                        LithicPlaqueButton(
                            title: "Whole week",
                            systemImage: "calendar",
                            tier: .line,
                            size: .small
                        ) {
                            LithicHaptics.select()
                            path.append(.recap)
                        }
                        .accessibilityHint(Text("Opens the Recap for this week"))
                        Spacer(minLength: 0)
                    }
                    .padding(.top, hasListeningContent ? LithicMetrics.sectionTitleGap : 0)
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private var listeningReadings: some View {
        let days = readingDays
        let totalPlays = totalPlaysInReading
        let totalSeconds = totalSecondsInReading
        let busiest = busiestDay(in: days)
        let busiestDate = days.isEmpty ? "" : days[busiest].date
        let averageSeconds = days.isEmpty ? 0 : totalSeconds / Int64(days.count)
        let axisLeading = InsightCopy.shortDate(days.first?.date ?? "")
        let axisMiddle = InsightCopy.shortDate(days.isEmpty ? "" : days[days.count / 2].date)
        return VStack(alignment: .leading, spacing: LithicMetrics.sectionBelow) {
            listeningReading(
                name: "Plays",
                figure: "\(totalPlays)",
                values: days.map { Double($0.plays) },
                tint: theme.colors.sel,
                axisLeading: axisLeading,
                axisMiddle: axisMiddle,
                axisTrailing: "Today",
                proof: "Last \(days.count) days, most on \(InsightCopy.dayName(busiestDate))",
                accessibilityLabel: "Plays per day, last \(days.count) days",
                accessibilityValue: "\(totalPlays) plays, most on \(InsightCopy.dayName(busiestDate))"
            )
            listeningReading(
                name: "Listening time",
                figure: InsightCopy.listeningTime(seconds: totalSeconds),
                values: days.map { Double($0.knownDurationSeconds) / 60 },
                tint: theme.colors.lapis,
                axisLeading: axisLeading,
                axisMiddle: axisMiddle,
                axisTrailing: "Today",
                proof: "About \(InsightCopy.listeningTime(seconds: averageSeconds)) a day",
                accessibilityLabel: "Listening time per day, last \(days.count) days",
                accessibilityValue: "\(InsightCopy.listeningTime(seconds: totalSeconds)) total, about \(InsightCopy.listeningTime(seconds: averageSeconds)) a day"
            )
        }
    }

    private func listeningReading(
        name: String,
        figure: String,
        values: [Double],
        tint: Color,
        axisLeading: String,
        axisMiddle: String,
        axisTrailing: String,
        proof: String,
        accessibilityLabel: String,
        accessibilityValue: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicText(name, role: .caption, color: theme.colors.fg2, lineLimit: 1)
            LithicText(figure, role: .section, color: theme.colors.fg, lineLimit: 1)
                .padding(.top, 2)
            LithicBarChart(
                values: values,
                height: 44,
                tint: tint,
                accessibilityLabel: accessibilityLabel,
                accessibilityValue: accessibilityValue
            )
            .padding(.top, 8)
            LithicChartAxis(leading: axisLeading, middle: axisMiddle, trailing: axisTrailing)
                .padding(.top, 4)
            LithicText(proof, role: .caption, color: theme.colors.fg3, lineLimit: 2)
                .padding(.top, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func busiestDay(in days: [DailyListening]) -> Int {
        var busiest = 0
        for (index, day) in days.enumerated() where day.plays > 0 {
            if day.plays >= days[busiest].plays {
                busiest = index
            }
        }
        return busiest
    }

    @MainActor
    private func refreshInsights() {
        let now = Date()
        let localIDs = Set(env.library.tracks.map(\.id))
        recentTracks = env.history.recentUnique(
            since: now.addingTimeInterval(-Self.jumpBackWindow),
            limit: 12
        ).filter { track in
            !track.isLocal || localIDs.contains(track.id)
        }
        listeningDays = env.history.listeningDays(days: Self.readingDays)
        listeningStats = env.history.listeningStats()
        hasLoadedInsights = true
        recomputePicked()
    }

    @MainActor
    private func recomputePicked() {
        let pool = loadedShelfItems
        guard !pool.isEmpty else {
            pickedItems = []
            return
        }
        pickedItems = PickedForYou.rank(
            items: pool,
            recentTracks: recentTracks,
            topArtists: listeningStats?.topArtists ?? []
        )
    }

    // MARK: Provider shelves

    private var providerBlocks: some View {
        VStack(alignment: .leading, spacing: LithicSpace.s4) {
            ForEach(visibleProviders, id: \.self) { provider in
                providerBlock(for: provider)
            }
        }
    }

    /// Providers whose block is rendered. TIDAL is shown only when signed in
    /// and it has shelves to show (signed out or empty → skipped quietly, no
    /// block and no empty/error slab); the other providers keep their own
    /// loading, empty and error states.
    private var visibleProviders: [ProviderID] {
        Self.homeProviders.filter { provider in
            guard provider == .tidal else { return true }
            guard env.tidalAuth.isSignedIn else { return false }
            if case .loaded(let shelves) = state(for: provider), shelves.isEmpty {
                return false
            }
            return true
        }
    }

    @ViewBuilder
    private func providerBlock(for provider: ProviderID) -> some View {
        let currentState = state(for: provider)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                LithicProviderMark(provider: provider)
                Rectangle()
                    .fill(theme.colors.lineWash)
                    .frame(height: LithicMetrics.hairline)
                    .accessibilityHidden(true)
            }
            switch currentState {
            case .loading:
                LithicLoadSlab(
                    title: "Loading \(BrowseCopy.providerName(provider))",
                    detail: "Fetching shelves from \(BrowseCopy.providerName(provider))."
                )
                .padding(.top, LithicMetrics.sectionTitleGap)
            case .unavailable:
                LithicErrorSlab(
                    title: "\(BrowseCopy.providerName(provider)) is not available",
                    message: "This iPhone has no \(BrowseCopy.providerName(provider)) source to ask. Your library still plays."
                )
                .padding(.top, LithicMetrics.sectionTitleGap)
            case .failed(let message):
                LithicErrorSlab(
                    title: "Could not load \(BrowseCopy.providerName(provider))",
                    message: message,
                    onRetry: { retry(provider) }
                )
                .padding(.top, LithicMetrics.sectionTitleGap)
            case .loaded(let shelves):
                if shelves.isEmpty {
                    LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                        LithicText(
                            "No shelves from \(BrowseCopy.providerName(provider)) right now.",
                            role: .detail,
                            color: theme.colors.fg2
                        )
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                } else {
                    ForEach(Array(shelves.enumerated()), id: \.element.id) { pair in
                        LithicBrowseShelf(
                            title: pair.element.title,
                            mark: LithicOrdinal.mark(shelfStartIndex(for: provider) + pair.offset, of: sectionTotal),
                            items: pair.element.items,
                            busyItemID: pendingSongID,
                            onSelect: { item in handle(item) }
                        )
                        .padding(.top, pair.offset == 0 ? LithicMetrics.sectionTitleGap : LithicMetrics.sectionBelow)
                    }
                }
            }
        }
    }

    // MARK: Section numbering

    private func state(for provider: ProviderID) -> ProviderHomeState {
        providerStates[provider] ?? .loading
    }

    /// 1-based section number of a provider's first shelf: Now playing is 1,
    /// then Jump back in and Picked for you when they show, then every shelf
    /// of the providers before it.
    private func shelfStartIndex(for provider: ProviderID) -> Int {
        var index = providerStartNumber
        for id in visibleProviders {
            if id == provider { break }
            if case .loaded(let shelves) = state(for: id) {
                index += shelves.count
            }
        }
        return index
    }

    private var totalShelfCount: Int {
        visibleProviders.reduce(0) { partial, id in
            if case .loaded(let shelves) = state(for: id) {
                return partial + shelves.count
            }
            return partial
        }
    }

    private var jumpBackInNumber: Int { 2 }
    private var pickedNumber: Int { showsJumpBackIn ? 3 : 2 }
    private var providerStartNumber: Int {
        2 + (showsJumpBackIn ? 1 : 0) + (showsPicked ? 1 : 0)
    }
    private var yourListeningNumber: Int { providerStartNumber + totalShelfCount }
    private var onThisPhoneNumber: Int { yourListeningNumber + 1 }

    /// Now playing + the two personal shelves when shown + every shelf +
    /// "Your listening" + "On this iPhone".
    private var sectionTotal: Int { onThisPhoneNumber }

    private var hasAnyShelves: Bool {
        visibleProviders.contains { id in
            if case .loaded(let shelves) = state(for: id), !shelves.isEmpty { return true }
            return false
        }
    }

    private var isLoadingAnyProvider: Bool {
        visibleProviders.contains { state(for: $0) == .loading }
    }

    private var showsNothingToBrowse: Bool {
        !isLoadingAnyProvider && !hasAnyShelves
    }

    // MARK: Actions

    @MainActor
    private func handle(_ item: BrowseItem) {
        switch item.kind {
        case .song:
            playSong(item)
        case .album, .playlist, .artist:
            open(item)
        case .station:
            overlays.present(LithicDialogModel(
                title: "Stations are not ready yet",
                message: "Ryotunes can't play stations from this shelf yet. Choose a song, album, artist or playlist instead.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            ))
        }
    }

    @MainActor
    private func open(_ item: BrowseItem) {
        guard let route = BrowseRoute(item: item) else { return }
        LithicHaptics.select()
        path.append(route)
    }

    @MainActor
    private func playSong(_ item: BrowseItem) {
        guard pendingSongID == nil else { return }
        // Local tracks in "Jump back in" already live in the library: play the
        // library copy directly (a local file has no provider to resolve).
        if item.provider == .local {
            if let track = env.library.tracks.first(where: { $0.id == item.id }) {
                env.playback.play(tracks: [track], startingAt: 0)
                LithicHaptics.tap()
            } else {
                overlays.present(LithicDialogModel(
                    title: "Could not play “\(item.title)”",
                    message: "This song is no longer in your library on this iPhone.",
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
            return
        }
        guard let provider = env.providers.provider(for: item.provider) else {
            overlays.present(LithicDialogModel(
                title: "Could not play “\(item.title)”",
                message: "\(BrowseCopy.providerName(item.provider)) is not available on this iPhone. Your library still plays.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            ))
            return
        }
        pendingSongID = item.id
        let playback = env.playback
        let overlayCenter = overlays
        let title = item.title
        let source = item.provider
        let trackID = item.id
        Task { @MainActor in
            defer { pendingSongID = nil }
            do {
                let track = try await provider.track(id: trackID)
                playback.play(tracks: [track], startingAt: 0)
                LithicHaptics.tap()
            } catch {
                if error is CancellationError { return }
                let message = BrowseCopy.errorMessage(for: error, provider: source)
                overlayCenter.present(LithicDialogModel(
                    title: "Could not play “\(title)”",
                    message: message,
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
        }
    }

    // MARK: Loading

    /// First appearance starts the load; coming back from a pushed page keeps
    /// the shelves already in state (the task outlives the push, so a provider
    /// still in flight finishes and lands instead of sticking on its seal).
    @MainActor
    private func startLoadIfNeeded() async {
        guard !hasStartedLoad else { return }
        hasStartedLoad = true
        loadProviders(markLoading: true)
    }

    @MainActor
    private func loadProviders(markLoading: Bool) {
        loadGeneration &+= 1
        let gen = loadGeneration
        let registry = env.providers
        if markLoading {
            for provider in Self.homeProviders {
                providerStates[provider] = .loading
            }
        }
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            await runLoad(registry: registry, generation: gen)
        }
    }

    @MainActor
    private func reloadAll() async {
        refreshInsights()
        loadGeneration &+= 1
        let gen = loadGeneration
        let registry = env.providers
        loadTask?.cancel()
        loadTask = nil
        await runLoad(registry: registry, generation: gen)
    }

    @MainActor
    private func runLoad(registry: ProviderRegistry, generation gen: Int) async {
        async let soundCloud = HomeView.fetchHome(providerID: .soundcloud, registry: registry)
        async let youtube = HomeView.fetchHome(providerID: .youtube, registry: registry)
        async let tidal = HomeView.fetchHome(providerID: .tidal, registry: registry)
        let (soundCloudOutcome, youtubeOutcome, tidalOutcome) = await (soundCloud, youtube, tidal)
        guard !Task.isCancelled, gen == loadGeneration else { return }
        apply(soundCloudOutcome, to: .soundcloud)
        apply(youtubeOutcome, to: .youtube)
        apply(tidalOutcome, to: .tidal)
    }

    @MainActor
    private func retry(_ provider: ProviderID) {
        // Per-provider generation: a second retry for the same provider
        // supersedes the first (out-of-order results are dropped), while a
        // retry for the other provider does not invalidate this one. Full
        // loads still invalidate every retry through `loadGeneration`.
        let token = (retryGenerations[provider] ?? 0) &+ 1
        retryGenerations[provider] = token
        providerStates[provider] = .loading
        let registry = env.providers
        let gen = loadGeneration
        Task { @MainActor in
            let outcome = await HomeView.fetchHome(providerID: provider, registry: registry)
            guard !Task.isCancelled,
                  gen == loadGeneration,
                  retryGenerations[provider] == token else { return }
            apply(outcome, to: provider)
        }
    }

    @MainActor
    private func apply(_ outcome: HomeFetchOutcome, to provider: ProviderID) {
        switch outcome {
        case .loaded(let shelves):
            providerStates[provider] = .loaded(shelves.filter { !$0.items.isEmpty })
        case .failed(let message):
            providerStates[provider] = .failed(message)
        case .unavailable:
            providerStates[provider] = .unavailable
        case .cancelled:
            break
        }
    }

    nonisolated private static func fetchHome(providerID: ProviderID, registry: ProviderRegistry) async -> HomeFetchOutcome {
        guard let provider = registry.provider(for: providerID) else {
            return .unavailable
        }
        do {
            let shelves = try await provider.home()
            if Task.isCancelled { return .cancelled }
            return .loaded(shelves)
        } catch {
            if Task.isCancelled || error is CancellationError { return .cancelled }
            return .failed(BrowseCopy.errorMessage(for: error, provider: providerID))
        }
    }
}

/// The Home card: a slab holding the loaded track with its cover, title,
/// artists, a gold play/pause plaque and a 2 pt progress blade at its foot,
/// or, when nothing is loaded, a plain note with a way into the library.
private struct HomeNowPlayingCard: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    let onOpen: () -> Void
    let onOpenLibrary: () -> Void

    var body: some View {
        if let track = env.playback.current {
            let duration = env.playback.duration > 0 ? env.playback.duration : track.duration
            let fraction: CGFloat = duration > 0 ? CGFloat(min(max(env.playback.position / duration, 0), 1)) : 0
            LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                    HStack(spacing: LithicMetrics.sectionTitleGap) {
                        Button(action: onOpen) {
                            HStack(spacing: LithicMetrics.sectionTitleGap) {
                                ArtworkView(thumbnailURL: track.thumbnailURL, side: 56, cut: LithicCut.mid)
                                VStack(alignment: .leading, spacing: 2) {
                                    LithicText(track.title, role: .row, color: theme.colors.fg, lineLimit: 1)
                                    LithicText(track.artistLine, role: .detail, color: theme.colors.fg2, lineLimit: 1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Open now playing for \(track.title)"))

                        PlayPauseButton(isPlaying: env.playback.isPlaying, side: 44, glyphSize: 17) {
                            env.playback.togglePlayPause()
                            LithicHaptics.tap()
                        }
                    }
                    BladeBar(
                        fraction: fraction,
                        height: LithicMetrics.bladeThickness,
                        trackColor: theme.colors.field,
                        bladeColor: theme.colors.sel
                    )
                }
            }
        } else {
            LithicSlab {
                VStack(alignment: .leading, spacing: 0) {
                    LithicText("Nothing playing yet", role: .row, color: theme.colors.fg)
                    LithicText("Choose a song in your library or a shelf and it plays here.", role: .detail, color: theme.colors.fg2)
                        .padding(.top, 2)
                    HStack {
                        LithicPlaqueButton(
                            title: "Open library",
                            systemImage: "music.note.list",
                            tier: .line,
                            size: .small,
                            action: onOpenLibrary
                        )
                        Spacer(minLength: 0)
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                }
            }
        }
    }
}
