import SwiftUI
import Foundation

/// The connected Computer place: the head with the computer's name and
/// "Playing on <name>", the Now Playing slab (cover, title, artists, album,
/// seek, transport, shuffle, repeat, stop after current, volume), the Up next
/// queue (tap to play, remove, drag reorder, Clear queued songs), Search,
/// the computer's Home shelves and the Connection slab with Disconnect and
/// Forget. Playlist, album and artist cards push remote detail pages through
/// `onOpen`.
struct RemoteDashboardView: View {
    let onOpen: (RemoteRoute) -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme

    @State private var homePhase: RemoteHomePhase = .idle
    @State private var homeToken = 0
    @State private var homeGeneration = 0
    @State private var pendingSongID: String?
    @State private var showReorder = false
    @State private var refreshing = false

    private var computerName: String {
        RemoteCopy.computerName(env.remote.computerName)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                head
                    .lithicReveal(0)
                nowPlayingSection
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(1)
                queueSection
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(1)
                RemoteSearchSection(
                    mark: LithicOrdinal.mark(searchNumber, of: sectionTotal),
                    onOpen: onOpen
                )
                .padding(.top, LithicMetrics.headerBottom)
                .lithicReveal(2)
                browseContent
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(2)
                connectionSection
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(3)
                LithicColophon(pageID: "computer")
                    .padding(.top, LithicMetrics.pageBottom)
                    .lithicReveal(3)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 8)
            .padding(.bottom, LithicMetrics.pageInset)
        }
        .refreshable {
            await refreshAll()
        }
        .task(id: homeToken) {
            await loadHome()
        }
        .onChange(of: env.remote.provider) { _, _ in
            homeToken &+= 1
        }
        .fullScreenCover(isPresented: $showReorder) {
            RemoteQueueReorderView()
                .environment(env)
                .environment(\.lithicTheme, theme)
        }
    }

    // MARK: - Head

    private var head: some View {
        LithicPageHead(
            title: "Computer",
            lead: "Playing on \(computerName). Audio comes out of the computer.",
            facts: [
                SpecFact(label: "State", value: "Connected", lit: true),
                SpecFact(label: "Queue", value: TimeFormat.count(env.remote.queue.count)),
                SpecFact(label: "Volume", value: "\(env.remote.volume)%")
            ]
        ) {
            HStack(spacing: 4) {
                RemoteRefreshButton(isRefreshing: refreshing) {
                    refresh()
                }
                Menu {
                    Button {
                        refresh()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    Divider()
                    Button {
                        LithicHaptics.select()
                        env.remote.disconnect()
                    } label: {
                        Label("Disconnect", systemImage: "wifi.slash")
                    }
                    Button(role: .destructive) {
                        RemoteFeedback.confirmForget(env, overlays: overlays)
                    } label: {
                        Label("Forget computer", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(theme.colors.fg2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Computer actions"))
            }
        }
    }

    // MARK: - Now playing and Up next

    private var nowPlayingSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Now playing", mark: LithicOrdinal.mark(1, of: sectionTotal))
            RemoteNowPlayingSlab()
                .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private var queueSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Up next", mark: LithicOrdinal.mark(2, of: sectionTotal))
            RemoteQueueSection(onReorder: { showReorder = true })
                .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    // MARK: - Section numbering

    private var loadedShelves: [RemoteShelf] {
        guard case .loaded(let feed) = homePhase else { return [] }
        return feed.sections.filter { !$0.items.isEmpty }
    }

    private var searchNumber: Int { 3 }
    private var browseStartNumber: Int { 4 }
    private var browseBlockCount: Int { max(loadedShelves.count, 1) }
    private var connectionNumber: Int { 3 + browseBlockCount + 1 }
    private var sectionTotal: Int { connectionNumber }

    // MARK: - Browse shelves

    @ViewBuilder
    private var browseContent: some View {
        let shelves = loadedShelves
        if shelves.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                LithicSectionHead(title: "Browse", mark: LithicOrdinal.mark(browseStartNumber, of: sectionTotal))
                browseState
                    .padding(.top, LithicMetrics.sectionTitleGap)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    LithicProviderMark(provider: env.remote.provider)
                    Rectangle()
                        .fill(theme.colors.lineWash)
                        .frame(height: LithicMetrics.hairline)
                        .accessibilityHidden(true)
                }
                ForEach(Array(shelves.enumerated()), id: \.offset) { pair in
                    LithicBrowseShelf(
                        title: pair.element.title,
                        mark: LithicOrdinal.mark(browseStartNumber + pair.offset, of: sectionTotal),
                        items: pair.element.items.map(RemoteBrowseMap.browseItem),
                        busyItemID: pendingSongID,
                        onSelect: { item in handleBrowseSelection(item) }
                    )
                    .padding(.top, pair.offset == 0 ? LithicMetrics.sectionTitleGap : LithicMetrics.sectionBelow)
                }
            }
        }
    }

    @ViewBuilder
    private var browseState: some View {
        switch homePhase {
        case .idle, .loading:
            LithicLoadSlab(title: "Loading Home", detail: "Asking \(computerName) for shelves.")
        case .failed(let message):
            LithicErrorSlab(title: "Could not load Home", message: message, onRetry: { retryHome() })
        case .loaded:
            VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                    LithicText(
                        "Nothing on \(computerName)'s Home right now.",
                        role: .detail,
                        color: theme.colors.fg2
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    LithicPlaqueButton(title: "Try again", systemImage: "arrow.clockwise", tier: .line, size: .small) {
                        retryHome()
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Connection

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Connection", mark: LithicOrdinal.mark(connectionNumber, of: sectionTotal))
            LithicSlab {
                VStack(alignment: .leading, spacing: 0) {
                    LithicFacts(rows: connectionFacts)
                    LithicHairline(color: theme.colors.vein)
                        .padding(.vertical, LithicMetrics.sectionTitleGap)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            disconnectButton
                            forgetButton
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            disconnectButton
                            forgetButton
                        }
                    }
                }
            }
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    private var connectionFacts: [LithicFact] {
        [
            LithicFact(label: "Computer", value: computerName),
            LithicFact(label: "Address", value: addressText),
            LithicFact(label: "State", value: "Connected")
        ]
    }

    private var addressText: String {
        guard let pairing = env.remote.pairing else { return "Local network" }
        if pairing.port > 0, !pairing.host.isEmpty {
            return "\(pairing.host):\(pairing.port)"
        }
        if pairing.host.isEmpty {
            return "Local network"
        }
        if pairing.host.hasPrefix("Ryotunes on ") {
            return "Found on your network"
        }
        return pairing.host
    }

    private var disconnectButton: some View {
        LithicPlaqueButton(title: "Disconnect", systemImage: "wifi.slash", tier: .quiet, size: .small) {
            LithicHaptics.select()
            env.remote.disconnect()
        }
        .accessibilityHint(Text("Stops controlling the computer; the pairing is kept"))
    }

    private var forgetButton: some View {
        LithicPlaqueButton(title: "Forget computer", systemImage: "trash", tier: .dangerLine, size: .small) {
            RemoteFeedback.confirmForget(env, overlays: overlays)
        }
        .accessibilityHint(Text("Removes the saved pairing from this iPhone"))
    }

    // MARK: - Actions

    @MainActor
    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task { @MainActor in
            defer { refreshing = false }
            let ok = await env.remote.refreshSnapshot()
            if ok {
                LithicHaptics.select()
            } else {
                RemoteFeedback.placardFailure(
                    overlays,
                    env: env,
                    fallback: "Could not refresh the computer's state."
                )
            }
        }
    }

    @MainActor
    private func refreshAll() async {
        _ = await env.remote.refreshSnapshot()
        await loadHome()
    }

    @MainActor
    private func loadHome() async {
        guard env.remote.isConnected else { return }
        homeGeneration &+= 1
        let gen = homeGeneration
        homePhase = .loading
        let feed = await env.remote.home()
        guard !Task.isCancelled, gen == homeGeneration else { return }
        if let feed {
            homePhase = .loaded(feed)
        } else {
            homePhase = .failed(env.remote.lastError ?? "The computer did not answer.")
        }
    }

    @MainActor
    private func retryHome() {
        LithicHaptics.select()
        homeToken &+= 1
    }

    private func remoteItem(for id: String) -> RemoteBrowseItem? {
        guard case .loaded(let feed) = homePhase else { return nil }
        for shelf in feed.sections {
            if let item = shelf.items.first(where: { $0.id == id }) {
                return item
            }
        }
        return nil
    }

    @MainActor
    private func handleBrowseSelection(_ item: BrowseItem) {
        let remote = remoteItem(for: item.id) ?? RemoteBrowseItem(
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

// MARK: - Home phase

private enum RemoteHomePhase: Equatable {
    case idle
    case loading
    case loaded(RemoteFeed)
    case failed(String)
}

// MARK: - Now playing slab

/// The connected Now Playing slab: the computer's current cover, title,
/// artists, album and provider mark; the seek bar; shuffle, previous, the one
/// gold play/pause, next and repeat; the stop-after chip; and the volume
/// slider. With nothing loaded it says so plainly.
private struct RemoteNowPlayingSlab: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme

    var body: some View {
        LithicSlab {
            if let now = env.remote.nowPlaying {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: LithicMetrics.sectionTitleGap) {
                        ArtworkView(
                            thumbnailURL: now.artworkURL?.absoluteString ?? now.thumbnail,
                            side: 88,
                            cut: LithicCut.mid
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            LithicProviderMark(provider: now.source)
                            LithicText(now.displayTitle, role: .section, color: theme.colors.fg, lineLimit: 2)
                                .padding(.top, 2)
                            LithicText(now.displayArtist, role: .detail, color: theme.colors.fg2, lineLimit: 2)
                            if let album = now.displayAlbum {
                                LithicText(album, role: .detail, color: theme.colors.fg3, lineLimit: 1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    SeekBar(position: env.remote.position, duration: effectiveDuration) { seconds in
                        perform("Could not seek.") {
                            await env.remote.seek(to: seconds)
                        }
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    transport
                        .padding(.top, 4)
                    LithicHairline(color: theme.colors.vein)
                        .padding(.top, LithicMetrics.sectionTitleGap)
                    HStack(spacing: 13) {
                        LithicChip(
                            title: env.remote.stopAfterCurrent ? "Keep playing after this track" : "Stop after this track",
                            systemImage: "arrow.right.to.line",
                            isOn: env.remote.stopAfterCurrent
                        ) {
                            LithicHaptics.select()
                            perform("Could not change stop after current.") {
                                await env.remote.toggleStopAfterCurrent()
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    RemoteVolumeSlider()
                        .padding(.top, 4)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    LithicText(
                        "Nothing playing on \(RemoteCopy.computerName(env.remote.computerName))",
                        role: .row,
                        color: theme.colors.fg
                    )
                    LithicText(
                        "Pick a song below and it plays on your computer.",
                        role: .detail,
                        color: theme.colors.fg2
                    )
                    .padding(.top, 2)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var effectiveDuration: Double {
        if env.remote.duration > 0 { return env.remote.duration }
        return env.remote.nowPlaying?.duration ?? 0
    }

    private var transport: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            TransportIconButton(
                systemImage: "shuffle",
                isOn: env.remote.shuffle,
                label: "Shuffle"
            ) {
                LithicHaptics.select()
                perform("Could not change shuffle.") {
                    await env.remote.toggleShuffle()
                }
            }
            Spacer(minLength: 0)
            TransportStepButton(systemImage: "backward.end.fill", label: "Previous track") {
                LithicHaptics.tap()
                perform("Could not go to the previous track.") {
                    await env.remote.previous()
                }
            }
            Spacer(minLength: 0)
            PlayPauseButton(isPlaying: env.remote.isPlaying, side: 64, glyphSize: 26) {
                LithicHaptics.tap()
                perform(env.remote.isPlaying ? "Could not pause playback." : "Could not start playback.") {
                    await env.remote.togglePause()
                }
            }
            Spacer(minLength: 0)
            TransportStepButton(systemImage: "forward.end.fill", label: "Next track") {
                LithicHaptics.tap()
                perform("Could not go to the next track.") {
                    await env.remote.next()
                }
            }
            Spacer(minLength: 0)
            TransportIconButton(
                systemImage: env.remote.repeatMode == .one ? "repeat.1" : "repeat",
                isOn: env.remote.repeatMode != .off,
                label: "Repeat",
                value: repeatValue(env.remote.repeatMode)
            ) {
                LithicHaptics.select()
                perform("Could not change repeat.") {
                    await env.remote.setRepeat(nextRepeat(env.remote.repeatMode))
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func nextRepeat(_ mode: RepeatMode) -> RepeatMode {
        switch mode {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    private func repeatValue(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: return "Off"
        case .all: return "All"
        case .one: return "One"
        }
    }

    @MainActor
    private func perform(_ fallback: String, _ operation: @escaping @MainActor () async -> Bool) {
        Task { @MainActor in
            let ok = await operation()
            if !ok {
                RemoteFeedback.placardFailure(overlays, env: env, fallback: fallback)
            }
        }
    }
}

// MARK: - Up next queue

/// The computer's queue: numbered rows with the current track highlighted,
/// tap to play an entry, long press a later entry to remove it, "Reorder"
/// for the drag-reorder cover and "Clear" for the songs queued after the
/// current one. The Clear plaque stays disabled when nothing is queued.
private struct RemoteQueueSection: View {
    let onReorder: () -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme

    private var trimmedSourceName: String? {
        guard let raw = env.remote.queueSourceName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }

    private var hasQueuedUpcoming: Bool {
        let start = max(env.remote.queueCurrentIndex + 1, 0)
        guard start < env.remote.queue.count else { return false }
        return env.remote.queue[start...].contains { $0.queued || $0.queuedEnd }
    }

    var body: some View {
        let queue = env.remote.queue
        let currentIndex = env.remote.queueCurrentIndex
        VStack(alignment: .leading, spacing: 0) {
            if let source = trimmedSourceName {
                LithicText("From \(source)", role: .detail, color: theme.colors.fg3, lineLimit: 1)
                    .padding(.bottom, 4)
            }
            if queue.isEmpty {
                LithicText(
                    "Nothing queued. Pick a song below and it plays on your computer.",
                    role: .detail,
                    color: theme.colors.fg3
                )
                .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 0) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            reorderButton
                            clearButton
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            reorderButton
                            clearButton
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 4)

                LithicSlab(inset: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(queue.enumerated()), id: \.offset) { pair in
                            RemoteQueueRow(
                                index: pair.offset,
                                track: pair.element,
                                isCurrent: pair.offset == currentIndex,
                                isPlaying: env.remote.isPlaying,
                                isLast: pair.offset == queue.count - 1,
                                onPlay: { playEntry(pair.offset) },
                                onRemove: pair.offset == currentIndex ? nil : { removeEntry(pair.offset) }
                            )
                        }
                    }
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            }
        }
    }

    private var reorderButton: some View {
        LithicPlaqueButton(
            title: "Reorder",
            systemImage: "arrow.up.arrow.down",
            tier: .line,
            size: .small,
            action: onReorder
        )
        .accessibilityLabel(Text("Reorder queue"))
        .accessibilityHint(Text("Lets you drag songs into a new order"))
    }

    private var clearButton: some View {
        LithicPlaqueButton(
            title: "Clear",
            systemImage: "trash",
            tier: .dangerLine,
            size: .small,
            isEnabled: hasQueuedUpcoming
        ) {
            confirmClear()
        }
        .accessibilityLabel(Text("Clear queued songs"))
        .accessibilityValue(Text(hasQueuedUpcoming ? "" : "Nothing queued"))
        .accessibilityHint(Text("Removes the songs you queued after the current one"))
    }

    @MainActor
    private func playEntry(_ index: Int) {
        Task { @MainActor in
            await RemoteActions.playQueueEntry(env: env, overlays: overlays, index: index)
        }
    }

    @MainActor
    private func removeEntry(_ index: Int) {
        Task { @MainActor in
            await RemoteActions.removeFromQueue(env: env, overlays: overlays, index: index)
        }
    }

    @MainActor
    private func confirmClear() {
        let name = RemoteCopy.computerName(env.remote.computerName)
        let overlayCenter = overlays
        let remote = env.remote
        overlayCenter.present(LithicDialogModel(
            title: "Clear queued songs?",
            message: "Removes the songs you queued after the current one on \(name). Songs from the current playlist stay.",
            actions: [
                LithicDialogAction(title: "Cancel", kind: .quiet, action: {}),
                LithicDialogAction(title: "Clear", kind: .danger) {
                    Task { @MainActor in
                        let ok = await remote.clearUpcoming()
                        if ok {
                            overlayCenter.showPlacard("Cleared queued songs")
                        } else if remote.isConnected {
                            overlayCenter.present(LithicDialogModel(
                                title: "Could not clear queued songs",
                                message: remote.lastError ?? "The computer did not answer.",
                                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                            ))
                        }
                    }
                }
            ]
        ))
    }
}

private struct RemoteQueueRow: View {
    let index: Int
    let track: RemoteTrack
    let isCurrent: Bool
    let isPlaying: Bool
    let isLast: Bool
    let onPlay: () -> Void
    let onRemove: (() -> Void)?

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            if let onRemove {
                button
                    .contextMenu {
                        Button(role: .destructive) {
                            onRemove()
                        } label: {
                            Label("Remove from queue", systemImage: "minus.circle")
                        }
                    }
            } else {
                button
            }

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }

    private var button: some View {
        Button {
            onPlay()
        } label: {
            rowContent
        }
        .buttonStyle(LithicRowButtonStyle(selected: isCurrent, cut: LithicCut.small))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(track.displayTitle), \(track.displayArtists), \(RemoteCopy.clock(track.durationSeconds))"))
        .accessibilityValue(Text(isCurrent ? (isPlaying ? "Now playing on the computer" : "Paused on the computer") : ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(isCurrent ? "Plays this track again on the computer" : "Plays this track now on the computer"))
    }

    private var rowContent: some View {
        HStack(spacing: LithicMetrics.sectionTitleGap) {
            Group {
                if isCurrent {
                    NowPlayingBars(isPlaying: isPlaying)
                        .frame(width: 22, height: 14, alignment: .leading)
                } else {
                    LithicText(String(format: "%02d", index + 1), role: .mono, color: theme.colors.fg3, tracking: 0.4)
                }
            }
            .frame(width: 26, alignment: .leading)

            ArtworkView(
                thumbnailURL: track.artworkURL?.absoluteString ?? track.thumbnail,
                side: 40,
                cut: LithicCut.artThumb
            )

            VStack(alignment: .leading, spacing: 2) {
                LithicText(track.displayTitle, role: .row, color: theme.colors.fg, lineLimit: 1)
                LithicText(track.displayArtists, role: .detail, color: theme.colors.fg2, lineLimit: 1)
            }

            Spacer(minLength: 8)

            LithicText(RemoteCopy.clock(track.durationSeconds), role: .mono, color: theme.colors.fg3, tracking: 0.2)
        }
        .padding(.horizontal, LithicMetrics.contentInsetCompact)
        .frame(minHeight: 60)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - Queue reorder cover

/// The remote queue's drag-reorder cover: a transparent `List` in edit mode
/// whose rows carry `.onMove`. Each move updates the local list at once and
/// calls `moveInQueue`; if the computer refuses it, the list goes back and a
/// quiet line says why. The list syncs back if the computer changes the
/// queue while the cover is open, and the cover closes if the connection ends.
private struct RemoteQueueReorderView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var rows: [ReorderRemoteTrack] = []
    @State private var editMode: EditMode = .active
    @State private var errorMessage: String?
    @State private var moveGeneration = 0

    private struct ReorderRemoteTrack: Identifiable, Equatable {
        let id: UUID
        let track: RemoteTrack

        init(track: RemoteTrack) {
            self.id = UUID()
            self.track = track
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            theme.colors.ground
                .ignoresSafeArea()
            RegistrationSheet()
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                topBar
                header
                if let errorMessage {
                    LithicText(errorMessage, role: .caption, color: theme.colors.jasper, lineLimit: 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, LithicMetrics.pageInset)
                        .padding(.top, 8)
                }
                if rows.isEmpty {
                    EmptyState(
                        systemImage: "music.note.list",
                        title: "Nothing queued",
                        message: "Play something and the next tracks show here."
                    )
                    .padding(.top, LithicMetrics.headerBottom)
                    .padding(.horizontal, LithicMetrics.pageInset)
                } else {
                    List {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { pair in
                            RemoteReorderRow(
                                index: pair.offset,
                                track: pair.element.track,
                                isCurrent: pair.offset == env.remote.queueCurrentIndex,
                                isPlaying: env.remote.isPlaying,
                                isLast: pair.offset == rows.count - 1
                            )
                            .listRowInsets(EdgeInsets(
                                top: 0,
                                leading: LithicMetrics.pageInset,
                                bottom: 0,
                                trailing: LithicMetrics.pageInset
                            ))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                        .onMove { source, destination in
                            move(from: source, to: destination)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.editMode, $editMode)
                    .padding(.top, LithicMetrics.sectionTitleGap)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            rows = env.remote.queue.map { ReorderRemoteTrack(track: $0) }
            editMode = .active
        }
        .onChange(of: env.remote.queue) { _, newQueue in
            if rows.map(\.track) != newQueue {
                rows = newQueue.map { ReorderRemoteTrack(track: $0) }
            }
        }
        .onChange(of: env.remote.isConnected) { _, connected in
            if !connected { dismiss() }
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            LithicIconButton(systemImage: "chevron.down", label: "Close queue order", tier: .quiet, side: 44, glyphSize: 17) {
                dismiss()
            }
            LithicText(
                "Ryotunes / Queue",
                role: .monoSm,
                color: theme.colors.fg2,
                tracking: 1.4,
                uppercase: true,
                lineLimit: 1
            )
            .minimumScaleFactor(0.8)
            .layoutPriority(1)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, LithicMetrics.contentInsetCompact)
        .frame(height: 48)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 13) {
                VStack(alignment: .leading, spacing: 2) {
                    LithicText(
                        "Edit order",
                        role: .monoSm,
                        color: theme.colors.fg3,
                        tracking: 1.2,
                        uppercase: true,
                        lineLimit: 1
                    )
                    LithicText("Up next", role: .section, color: theme.colors.fg, lineLimit: 2)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 8)
                LithicPlaqueButton(title: "Done", systemImage: "checkmark", tier: .on, size: .small) {
                    dismiss()
                }
                .accessibilityHint(Text("Closes the queue order; every move is already saved"))
            }
            .padding(.top, 4)
            LithicText(
                "Drag a song by its handle to move it. The queue updates straight away.",
                role: .detail,
                color: theme.colors.fg2
            )
            .padding(.top, 8)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, LithicMetrics.pageInset)
        .padding(.top, 4)
    }

    @MainActor
    private func move(from source: IndexSet, to destination: Int) {
        guard let from = source.first else { return }
        // `onMove` reports an insertion offset before removal; `moveInQueue`
        // takes the moved row's final zero-based position.
        let target = destination > from ? destination - 1 : destination
        var updated = rows
        updated.move(fromOffsets: source, toOffset: destination)
        rows = updated
        errorMessage = nil
        moveGeneration &+= 1
        let gen = moveGeneration
        LithicHaptics.select()
        Task { @MainActor in
            let ok = await env.remote.moveInQueue(from: from, to: target)
            guard gen == moveGeneration else { return }
            if !ok {
                if env.remote.isConnected {
                    errorMessage = env.remote.lastError ?? "Could not move that song. The queue was put back."
                }
                rows = env.remote.queue.map { ReorderRemoteTrack(track: $0) }
            }
        }
    }
}

/// One row in the remote reorder list: the queue row's measurements (ordinal
/// or moving bars, title over artists, duration, vein hairline) without the
/// play button, because in edit mode the row belongs to the drag handle.
private struct RemoteReorderRow: View {
    let index: Int
    let track: RemoteTrack
    let isCurrent: Bool
    let isPlaying: Bool
    let isLast: Bool

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: LithicMetrics.sectionTitleGap) {
                Group {
                    if isCurrent {
                        NowPlayingBars(isPlaying: isPlaying)
                            .frame(width: 22, height: 14, alignment: .leading)
                    } else {
                        LithicText(String(format: "%02d", index + 1), role: .mono, color: theme.colors.fg3, tracking: 0.4)
                    }
                }
                .frame(width: 26, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    LithicText(track.displayTitle, role: .row, color: theme.colors.fg, lineLimit: 1)
                    LithicText(track.displayArtists, role: .detail, color: theme.colors.fg2, lineLimit: 1)
                }

                Spacer(minLength: 8)

                LithicText(RemoteCopy.clock(track.durationSeconds), role: .mono, color: theme.colors.fg3, tracking: 0.2)
            }
            .padding(.horizontal, LithicMetrics.contentInsetCompact)
            .padding(.vertical, 8)
            .frame(minHeight: 56)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("\(track.displayTitle), \(track.displayArtists), \(RemoteCopy.clock(track.durationSeconds))"))
            .accessibilityValue(Text(isCurrent ? (isPlaying ? "Now playing on the computer" : "Paused on the computer") : ""))

            if !isLast {
                LithicHairline(color: theme.colors.vein)
            }
        }
    }
}
