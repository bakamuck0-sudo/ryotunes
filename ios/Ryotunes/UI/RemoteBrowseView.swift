import SwiftUI
import Foundation

/// Search on the computer: a Lithic search field, the kind chips (Tracks,
/// Albums, Artists, Playlists) and results fetched from the computer with
/// `search(_:kind:)`. Track results play on the computer as a queue starting
/// at the tapped row; album, artist and playlist results are browse cards
/// that open remote detail pages through `onOpen`. Typing debounces for
/// 300 ms; submitting searches at once; switching kind restarts the search
/// for the current query. Idle, searching, empty and failed states are
/// honest, and every answer is dropped if the query or kind moved on.
struct RemoteSearchSection: View {
    let mark: String
    let onOpen: (RemoteRoute) -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var query = ""
    @State private var lastRequested = ""
    @State private var kind: RemoteSearchKind = .tracks
    @State private var phase: Phase = .idle
    @State private var tracks: [RemoteTrack] = []
    @State private var cards: [RemoteBrowseItem] = []
    @State private var resultQuery = ""
    @State private var resultKind: RemoteSearchKind = .tracks
    @State private var generation = 0
    @State private var searchTask: Task<Void, Never>?

    private static let kinds: [RemoteSearchKind] = [.tracks, .albums, .artists, .playlists]
    private static let debounceNanoseconds: UInt64 = 300_000_000

    private enum Phase: Equatable {
        case idle
        case searching
        case results
        case failed(String)
    }

    private var computerName: String {
        RemoteCopy.computerName(env.remote.computerName)
    }

    private var hasResults: Bool {
        resultKind == .tracks ? !tracks.isEmpty : !cards.isEmpty
    }

    private var resultNoun: String {
        resultKind == .tracks ? "tracks" : resultKind.title.lowercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Search", mark: mark)
            kindChips
                .padding(.top, 9)
            LithicSearchField(
                text: $query,
                prompt: "Search \(computerName)",
                accessibilityLabel: "Search \(computerName)",
                onSubmit: { submit() }
            )
            .padding(.top, 4)
            stateContent
                .padding(.top, 8)
        }
        .onChange(of: query) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != lastRequested else { return }
            scheduleSearch(trimmed)
        }
        .onAppear {
            resumeIfNeeded()
        }
        .onDisappear {
            searchTask?.cancel()
            searchTask = nil
            generation &+= 1
        }
        .animation(reduceMotion ? nil : LithicMotion.quickAnimation, value: phase)
    }

    private var kindChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: LithicMetrics.chipGap) {
                ForEach(Self.kinds) { option in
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

    @ViewBuilder
    private var stateContent: some View {
        switch phase {
        case .idle:
            LithicText(
                "Type a song, album, artist or playlist to find it on \(computerName).",
                role: .detail,
                color: theme.colors.fg3
            )
            .fixedSize(horizontal: false, vertical: true)
        case .searching:
            LithicLoadSlab(
                title: "Searching \(computerName)",
                detail: "Looking for “\(resultQuery)”"
            )
        case .failed(let message):
            LithicErrorSlab(
                title: "Search did not finish",
                message: message,
                onRetry: { submit() }
            )
        case .results:
            if hasResults {
                resultsContent
            } else {
                EmptyState(
                    systemImage: "magnifyingglass",
                    title: "No \(resultNoun) for “\(resultQuery)”",
                    message: "Nothing on \(computerName) matches. Try another spelling."
                )
            }
        }
    }

    @ViewBuilder
    private var resultsContent: some View {
        if resultKind == .tracks {
            LithicSlab(inset: 0) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { pair in
                        RemoteTrackRow(
                            track: pair.element,
                            index: pair.offset,
                            isLast: pair.offset == tracks.count - 1,
                            onPlay: { playFromResults(at: pair.offset) },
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
        } else {
            LithicSlab {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 132), spacing: LithicMetrics.sectionTitleGap, alignment: .top)],
                    alignment: .leading,
                    spacing: LithicMetrics.sectionBelow
                ) {
                    ForEach(Array(cards.enumerated()), id: \.offset) { pair in
                        Button {
                            openCard(pair.element)
                        } label: {
                            LithicBrowseCard(item: RemoteBrowseMap.browseItem(pair.element), fillsWidth: true)
                        }
                        .buttonStyle(LithicBrowseCardButtonStyle())
                    }
                }
            }
        }
    }

    // MARK: - Search flow

    @MainActor
    private func selectKind(_ newKind: RemoteSearchKind) {
        guard newKind != kind else { return }
        kind = newKind
        LithicHaptics.select()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            resetToIdle()
        } else {
            lastRequested = trimmed
            startSearch(trimmed, kind: newKind)
        }
    }

    @MainActor
    private func scheduleSearch(_ trimmed: String) {
        lastRequested = trimmed
        searchTask?.cancel()
        searchTask = nil
        if trimmed.isEmpty {
            resetToIdle()
            return
        }
        generation &+= 1
        let gen = generation
        let currentKind = kind
        searchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.debounceNanoseconds)
            guard !Task.isCancelled, gen == generation else { return }
            await performSearch(trimmed, kind: currentKind, generation: gen)
        }
    }

    @MainActor
    private func submit() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastRequested = trimmed
        startSearch(trimmed, kind: kind)
    }

    @MainActor
    private func startSearch(_ trimmed: String, kind searchKind: RemoteSearchKind) {
        lastRequested = trimmed
        searchTask?.cancel()
        searchTask = nil
        generation &+= 1
        let gen = generation
        searchTask = Task { @MainActor in
            await performSearch(trimmed, kind: searchKind, generation: gen)
        }
    }

    @MainActor
    private func performSearch(_ trimmed: String, kind searchKind: RemoteSearchKind, generation gen: Int) async {
        guard gen == generation else { return }
        resultQuery = trimmed
        resultKind = searchKind
        phase = .searching
        tracks = []
        cards = []
        let results = await env.remote.search(trimmed, kind: searchKind)
        guard !Task.isCancelled, gen == generation else { return }
        if results.isEmpty, let error = env.remote.lastError {
            phase = .failed(error)
        } else {
            tracks = results.tracks
            cards = results.cards
            phase = .results
        }
        searchTask = nil
    }

    @MainActor
    private func resetToIdle() {
        searchTask?.cancel()
        searchTask = nil
        generation &+= 1
        phase = .idle
        tracks = []
        cards = []
        resultQuery = ""
    }

    @MainActor
    private func resumeIfNeeded() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, searchTask == nil else { return }
        switch phase {
        case .searching, .idle:
            startSearch(trimmed, kind: kind)
        case .results:
            if resultQuery != trimmed || resultKind != kind {
                startSearch(trimmed, kind: kind)
            }
        case .failed:
            break
        }
    }

    // MARK: - Actions

    @MainActor
    private func playFromResults(at index: Int) {
        guard tracks.indices.contains(index) else { return }
        let list = tracks
        let title = list[index].displayTitle
        Task { @MainActor in
            await RemoteActions.playQueue(
                env: env,
                overlays: overlays,
                tracks: list,
                startIndex: index,
                sourceName: "Search results",
                failureTitle: "Could not play “\(title)”"
            )
        }
    }

    @MainActor
    private func openCard(_ item: RemoteBrowseItem) {
        switch item.browseKind {
        case .album:
            LithicHaptics.select()
            onOpen(.playlist(
                id: item.id,
                title: item.displayTitle,
                thumbnail: RemoteBrowseMap.artworkString(item.artworkURL, raw: item.thumbnail),
                isAlbum: true
            ))
        case .playlist, .mix:
            LithicHaptics.select()
            onOpen(.playlist(
                id: item.id,
                title: item.displayTitle,
                thumbnail: RemoteBrowseMap.artworkString(item.artworkURL, raw: item.thumbnail),
                isAlbum: false
            ))
        case .artist:
            LithicHaptics.select()
            onOpen(.artist(
                id: item.id,
                title: item.displayTitle,
                thumbnail: RemoteBrowseMap.artworkString(item.artworkURL, raw: item.thumbnail)
            ))
        case .song, .video:
            let track = RemoteBrowseMap.track(from: item)
            let title = item.displayTitle
            Task { @MainActor in
                await RemoteActions.play(
                    env: env,
                    overlays: overlays,
                    track: track,
                    failureTitle: "Could not play “\(title)”"
                )
            }
        case .station, .other:
            overlays.showPlacard("That item isn't available from the phone.")
        }
    }
}
