import SwiftUI
import Foundation

/// Now Playing, presented full screen from the mini player: the large cover
/// registered by plate ticks over the blurred cover backdrop, the title with
/// its like plaque, artists and album, the Lyrics, Add to playlist and
/// download plaques, the seek bar, the transport, the stop-after-current chip
/// and volume, and the queue below. Everything is read from `env.playback`;
/// with nothing loaded it shows an honest empty state.
///
/// The like plaque sits beside the title and appears only when the current
/// track's provider keeps likes and the reader is signed in to it (SoundCloud,
/// TIDAL or YouTube Music). Tapping it toggles the like at once and asks
/// `provider.rate(trackID:rating:)`; a success raises the "Liked" or "Removed
/// from liked" placard, a failure puts the heart back and explains why.
///
/// "Lyrics" opens a full-screen lyrics cover over this one (synced lines
/// follow playback, tapping a line seeks); "Add to playlist" opens the shared
/// picker, which adds any current track (local or provider) to a device
/// playlist or to a new one, then dismisses with the "Added to “Title”"
/// placard raised here.
struct NowPlayingView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    /// Likes toggled in this session, keyed by track id. A value here wins
    /// over the track's own rating, which may be `.none` (providers do not
    /// always send one) or stale in a queued entry; keeping the override lets
    /// an unlike stick and lets a failed call restore exactly what was there.
    @State private var likeOverrides: [String: Bool] = [:]

    /// Tracks whose `rate` call is in flight: their heart is disabled and
    /// wears a small working seal until the provider answers.
    @State private var ratingTrackIDs: Set<String> = []

    /// The track the lyrics cover was opened for; the cover follows
    /// `env.playback.current` afterwards and falls back to this track.
    @State private var lyricsTrack: Track?

    /// The track the add-to-playlist cover is adding. Non-nil presents the
    /// picker.
    @State private var addTrack: Track?

    /// Now Playing is a full-screen cover above RootView and outside its
    /// overlay centre, so its placards and dialogs are drawn here with the
    /// same Lithic views instead of through RootView's environment.
    @State private var overlays = LithicOverlayCenter()

    var body: some View {
        ZStack(alignment: .top) {
            theme.colors.ground
                .ignoresSafeArea()
            RegistrationSheet()
                .ignoresSafeArea()

            if let track = env.playback.current {
                ArtworkBackdrop(thumbnailURL: track.thumbnailURL)
                    .frame(maxWidth: .infinity)
                    .frame(height: 500)
                    .ignoresSafeArea(edges: .top)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ArtworkView(thumbnailURL: track.thumbnailURL, cut: LithicCut.mid)
                            .frame(maxWidth: 440, alignment: .leading)
                            .lithicPlateTicks(color: theme.colors.edge)
                            .padding(.top, 6)

                        NowPlayingInfo(
                            track: track,
                            canRate: canRate(track),
                            isLiked: isLiked(track),
                            isRating: ratingTrackIDs.contains(track.id),
                            onToggleLike: { toggleLike(track) },
                            onOpenLyrics: { lyricsTrack = track },
                            onAddToPlaylist: { addTrack = track }
                        )
                        .padding(.top, LithicMetrics.slabInset)

                        NowPlayingSeek(track: track)
                            .padding(.top, LithicMetrics.sectionTitleGap)

                        NowPlayingTransport(playback: env.playback)
                            .padding(.top, LithicSpace.s2)

                        NowPlayingQueueSection()
                            .padding(.top, LithicSpace.s5)

                        LithicColophon(pageID: "now playing")
                            .padding(.top, LithicMetrics.pageBottom)
                    }
                    .padding(.horizontal, LithicMetrics.pageInset)
                    .padding(.top, 8)
                    .padding(.bottom, LithicMetrics.pageBottom)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    NowPlayingTopBar(onClose: { dismiss() })
                }
            } else {
                emptyState
            }
        }
        .overlay(alignment: .bottom) {
            if let placard = overlays.placard {
                LithicPlacardView(model: placard, onDismiss: { overlays.dismissPlacard() })
                    .id(placard.id)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
                    .padding(.bottom, LithicMetrics.placardBottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay {
            if let dialog = overlays.dialog {
                LithicDialogView(model: dialog, onDismiss: { overlays.dismissDialog() })
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : LithicMotion.placardInAnimation, value: overlays.placard?.id)
        .animation(reduceMotion ? nil : LithicMotion.dialogInAnimation, value: overlays.dialog?.id)
        .fullScreenCover(item: $lyricsTrack) { track in
            NowPlayingLyricsView(fallbackTrack: track)
                .environment(env)
                .environment(\.lithicTheme, theme)
        }
        .fullScreenCover(item: $addTrack) { track in
            LithicAddToPlaylistPicker(track: track, onAdded: { title in
                overlays.showPlacard("Added to “\(title)”")
            })
            .environment(env)
            .environment(\.lithicTheme, theme)
        }
    }

    // MARK: - Like

    /// A like plaque is shown only for the providers whose accounts keep
    /// likes, and only while that account is signed in. Local files, radio
    /// and signed-out providers show no heart at all.
    private func canRate(_ track: Track) -> Bool {
        switch track.source {
        case .soundcloud: return env.soundCloudAuth.isSignedIn
        case .tidal: return env.tidalAuth.isSignedIn
        case .youtube: return env.youtubeAuth.isSignedIn
        case .spotify, .local, .radio: return false
        }
    }

    private func isLiked(_ track: Track) -> Bool {
        if let override = likeOverrides[track.id] {
            return override
        }
        return track.rating == .liked
    }

    @MainActor
    private func toggleLike(_ track: Track) {
        let trackID = track.id
        guard !ratingTrackIDs.contains(trackID) else { return }
        guard let provider = env.providers.provider(forTrack: track) else {
            overlays.present(LithicDialogModel(
                title: "Could not update the like",
                message: "\(BrowseCopy.providerName(track.source)) is not available on this iPhone.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            ))
            return
        }

        let nextLiked = !isLiked(track)
        let previousOverride = likeOverrides[trackID]
        likeOverrides[trackID] = nextLiked
        ratingTrackIDs.insert(trackID)
        LithicHaptics.select()

        let overlayCenter = overlays
        let title = track.title
        let source = track.source
        Task { @MainActor in
            defer { _ = ratingTrackIDs.remove(trackID) }
            do {
                try await provider.rate(trackID: trackID, rating: nextLiked ? .liked : .none)
                overlayCenter.showPlacard(nextLiked ? "Liked" : "Removed from liked")
            } catch {
                if error is CancellationError { return }
                likeOverrides[trackID] = previousOverride
                overlayCenter.present(LithicDialogModel(
                    title: nextLiked ? "Could not like “\(title)”" : "Could not remove the like from “\(title)”",
                    message: BrowseCopy.errorMessage(for: error, provider: source),
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                ))
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            EmptyState(
                systemImage: "music.note",
                title: "Nothing playing",
                message: "Choose a track to see it here."
            ) {
                LithicPlaqueButton(title: "Close", systemImage: "chevron.down", tier: .quiet, size: .regular) {
                    dismiss()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LithicMetrics.pageInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            NowPlayingTopBar(onClose: { dismiss() })
        }
    }
}

// MARK: - Top bar

/// The close chevron, the masthead line "§ 07  RYOTUNES / NOW PLAYING  再生"
/// and the page place. The lyrics cover reuses the bar with its own running
/// line ("Ryotunes / Lyrics" and 歌詞). A paper fade behind the bar keeps the
/// line readable while content passes under it.
private struct NowPlayingTopBar: View {
    let onClose: () -> Void
    var runningLine: String = "Now playing"
    var gloss: String = "再生"
    var closeLabel: String = "Close now playing"

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onClose) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(LithicIconButtonStyle(tier: .quiet, side: 44, glyphSize: 17))
            .accessibilityLabel(Text(closeLabel))

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText("§ 07", role: .monoSm, color: theme.colors.sel, tracking: 0.8, lineLimit: 1)
                LithicText("Ryotunes / \(runningLine)", role: .monoSm, color: theme.colors.fg2, tracking: 1.4, uppercase: true, lineLimit: 1)
                    .minimumScaleFactor(0.8)
                LithicText(gloss, role: .caption, color: theme.colors.fg3, tracking: 1, lineLimit: 1)
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            LithicText("P 07/07", role: .monoSm, color: theme.colors.fg3, tracking: 1.2, uppercase: true, lineLimit: 1)
        }
        .padding(.horizontal, LithicMetrics.contentInsetCompact)
        .frame(height: 48)
        .background {
            LinearGradient(
                colors: [theme.colors.ground.opacity(0.92), theme.colors.ground.opacity(0.0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        }
    }
}

// MARK: - Track info

/// The title, artists and album, with the like plaque beside the title when
/// the track's provider can take a like, and a row of small plaques beneath
/// the words: Lyrics, Add to playlist and the download control for the current
/// track (hidden for local and radio tracks). The like plaque keeps its 44 pt
/// target and rests at the title's top edge so the words keep the rest of the
/// width. The action row falls back to a column when the plaques cannot share
/// one line at large Dynamic Type sizes or on narrow screens.
private struct NowPlayingInfo: View {
    let track: Track
    let canRate: Bool
    let isLiked: Bool
    let isRating: Bool
    let onToggleLike: () -> Void
    let onOpenLyrics: () -> Void
    let onAddToPlaylist: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: LithicMetrics.sectionTitleGap) {
                VStack(alignment: .leading, spacing: 0) {
                    LithicText(track.title, role: .hero, color: theme.colors.fg, lineLimit: 2)
                        .accessibilityAddTraits(.isHeader)
                    LithicText(track.artistLine, role: .row, color: theme.colors.fg2, lineLimit: 1)
                        .padding(.top, 4)
                    if !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        LithicText(track.album, role: .detail, color: theme.colors.fg3, lineLimit: 1)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if canRate {
                    NowPlayingLikeButton(isLiked: isLiked, isBusy: isRating, onToggle: onToggleLike)
                }
            }

            NowPlayingActionRow(track: track, onOpenLyrics: onOpenLyrics, onAddToPlaylist: onAddToPlaylist)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Lyrics, playlist and download actions

/// The quiet-outlined plaques under the title block: "Lyrics" opens the lyrics
/// cover for the current track, "Add to playlist" opens the shared picker, and
/// the download control follows `env.downloads.state(for:)` for the current
/// track (hidden for local and radio tracks). All are `line` small plaques so
/// they read as controls on the cover backdrop without spending the gold that
/// belongs to play/pause. The row keeps one line when the three fit and folds
/// to two rows or a column on narrow screens and at large Dynamic Type sizes.
/// A failed download adds its reason as a caption under the row; the retry
/// plaque is in the row itself.
private struct NowPlayingActionRow: View {
    let track: Track
    let onOpenLyrics: () -> Void
    let onAddToPlaylist: () -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    private var downloadState: DownloadState {
        env.downloads.state(for: track.id)
    }

    private var showsDownload: Bool {
        DownloadManager.isDownloadable(track)
    }

    private var failureMessage: String? {
        if case .failed(let message) = downloadState {
            return message
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    lyricsButton
                    addButton
                    if showsDownload {
                        downloadButton
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        lyricsButton
                        if showsDownload {
                            downloadButton
                        }
                    }
                    addButton
                }
                VStack(alignment: .leading, spacing: 4) {
                    lyricsButton
                    addButton
                    if showsDownload {
                        downloadButton
                    }
                }
            }
            if let failureMessage {
                LithicText(failureMessage, role: .caption, color: theme.colors.jasper, lineLimit: 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Text("Download failed. \(failureMessage)"))
            }
        }
    }

    private var lyricsButton: some View {
        LithicPlaqueButton(
            title: "Lyrics",
            systemImage: "quote.bubble",
            tier: .line,
            size: .small,
            action: onOpenLyrics
        )
        .accessibilityHint(Text("Shows lyrics for this song"))
    }

    private var addButton: some View {
        LithicPlaqueButton(
            title: "Add to playlist",
            systemImage: "text.badge.plus",
            tier: .line,
            size: .small,
            action: onAddToPlaylist
        )
        .accessibilityHint(Text("Adds this song to one of your playlists"))
    }

    /// The download control, keyed to the track's `DownloadState`:
    /// - none: "Download" (`arrow.down.circle`), tap enqueues the track;
    /// - queued: a working seal with "Queued", tap cancels;
    /// - downloading: a working seal with the percentage, tap cancels;
    /// - downloaded: a disabled "Downloaded" plaque with the filled glyph;
    /// - failed: "Retry" (`arrow.clockwise`), tap enqueues again, with the
    ///   reason shown under the row.
    @ViewBuilder
    private var downloadButton: some View {
        switch downloadState {
        case .none:
            Button {
                env.downloads.enqueue(track)
                LithicHaptics.select()
            } label: {
                downloadLabel(title: "Download", systemImage: "arrow.down.circle")
            }
            .buttonStyle(LithicPlaqueButtonStyle(tier: .line, size: .small))
            .accessibilityLabel(Text("Download"))
            .accessibilityHint(Text("Saves this song for offline listening"))

        case .queued:
            Button {
                env.downloads.cancel(track.id)
                LithicHaptics.select()
            } label: {
                downloadSealLabel(title: "Queued")
            }
            .buttonStyle(LithicPlaqueButtonStyle(tier: .line, size: .small))
            .accessibilityLabel(Text("Cancel download"))
            .accessibilityValue(Text("Queued"))
            .accessibilityHint(Text("Cancels this download"))

        case .downloading(let progress):
            Button {
                env.downloads.cancel(track.id)
                LithicHaptics.select()
            } label: {
                downloadSealLabel(title: percentText(progress))
            }
            .buttonStyle(LithicPlaqueButtonStyle(tier: .line, size: .small))
            .accessibilityLabel(Text("Cancel download"))
            .accessibilityValue(Text("\(percentText(progress)) downloaded"))
            .accessibilityHint(Text("Cancels this download"))

        case .downloaded:
            Button {
                // Already kept on this iPhone: nothing to do.
            } label: {
                downloadLabel(title: "Downloaded", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(LithicPlaqueButtonStyle(tier: .line, size: .small))
            .disabled(true)
            .accessibilityLabel(Text("Downloaded"))
            .accessibilityValue(Text("Available offline"))
            .accessibilityHint(Text("This song is saved on this iPhone"))

        case .failed:
            Button {
                env.downloads.enqueue(track)
                LithicHaptics.select()
            } label: {
                downloadLabel(title: "Retry", systemImage: "arrow.clockwise")
            }
            .buttonStyle(LithicPlaqueButtonStyle(tier: .line, size: .small))
            .accessibilityLabel(Text("Retry download"))
            .accessibilityHint(Text("Tries downloading this song again"))
        }
    }

    private func downloadLabel(title: String, systemImage: String) -> some View {
        HStack(spacing: LithicMetrics.plaqueSmallGap) {
            Image(systemName: systemImage)
                .font(.system(size: LithicMetrics.plaqueSmallIcon, weight: .medium))
            Text(title)
                .lineLimit(1)
        }
    }

    private func downloadSealLabel(title: String) -> some View {
        HStack(spacing: LithicMetrics.plaqueSmallGap) {
            WorkingSeal(size: LithicMetrics.plaqueSmallIcon, color: theme.colors.goldInk)
            Text(title)
                .lineLimit(1)
        }
    }

    private func percentText(_ progress: Double) -> String {
        let clamped = min(max(progress, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }
}

// MARK: - Like plaque

/// The like toggle: a quiet outline heart that becomes a solid `sel` plaque
/// with a filled heart when the track is liked, the same on-state the shuffle
/// and repeat buttons wear. While the provider call is in flight the heart is
/// replaced by a small working seal (lapis on the quiet heart, `onSel` on the
/// liked plane) and the button is disabled.
private struct NowPlayingLikeButton: View {
    let isLiked: Bool
    let isBusy: Bool
    let onToggle: () -> Void

    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onToggle) {
            if isBusy {
                // On a liked track the plane is `sel`, so the seal takes
                // `onSel` ink; on a quiet track it takes lapis.
                WorkingSeal(size: 16, color: isLiked ? theme.colors.onSel : theme.colors.lapis)
            } else {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .contentTransition(.opacity)
            }
        }
        .buttonStyle(LithicIconButtonStyle(tier: isLiked ? .on : .quiet, side: 44, glyphSize: 19))
        .disabled(isBusy)
        .animation(reduceMotion ? nil : LithicCurve.chisel.animation(duration: LithicMotion.navigate), value: isLiked)
        .accessibilityLabel(Text(isLiked ? "Unlike" : "Like"))
        .accessibilityAddTraits(isLiked ? AccessibilityTraits.isSelected : AccessibilityTraits())
        .accessibilityHint(Text(isLiked ? "Removes this track from your likes" : "Adds this track to your likes"))
    }
}

// MARK: - Seek

private struct NowPlayingSeek: View {
    @Environment(AppEnvironment.self) private var env
    let track: Track

    var body: some View {
        let playback = env.playback
        let duration = playback.duration > 0 ? playback.duration : track.duration
        SeekBar(position: playback.position, duration: duration) { seconds in
            playback.seek(to: seconds)
        }
    }
}

// MARK: - Transport and secondary controls

/// Shuffle, previous, play/pause (the one gold plaque), next, repeat; then a
/// hairline, the stop-after-current chip whose word names the action, and the
/// volume slider bound straight to `playback.volume`.
private struct NowPlayingTransport: View {
    @Bindable var playback: PlaybackController

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(spacing: LithicMetrics.sectionTitleGap) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                TransportIconButton(
                    systemImage: "shuffle",
                    isOn: playback.shuffleEnabled,
                    label: "Shuffle"
                ) {
                    playback.toggleShuffle()
                    LithicHaptics.select()
                }
                Spacer(minLength: 0)
                TransportStepButton(systemImage: "backward.end.fill", label: "Previous track") {
                    playback.previous()
                    LithicHaptics.tap()
                }
                Spacer(minLength: 0)
                PlayPauseButton(isPlaying: playback.isPlaying, side: 64, glyphSize: 26) {
                    playback.togglePlayPause()
                    LithicHaptics.tap()
                }
                Spacer(minLength: 0)
                TransportStepButton(systemImage: "forward.end.fill", label: "Next track") {
                    playback.next()
                    LithicHaptics.tap()
                }
                Spacer(minLength: 0)
                TransportIconButton(
                    systemImage: playback.repeatMode == .one ? "repeat.1" : "repeat",
                    isOn: playback.repeatMode != .off,
                    label: "Repeat",
                    value: repeatValue(playback.repeatMode)
                ) {
                    playback.setRepeatMode(nextRepeat(playback.repeatMode))
                    LithicHaptics.select()
                }
                Spacer(minLength: 0)
            }

            LithicHairline(color: theme.colors.lineWash)

            HStack(spacing: 13) {
                LithicChip(
                    title: playback.stopAfterCurrent ? "Keep playing after this track" : "Stop after this track",
                    systemImage: "arrow.right.to.line",
                    isOn: playback.stopAfterCurrent
                ) {
                    playback.toggleStopAfterCurrent()
                    LithicHaptics.select()
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 13) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.colors.fg3)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                LithicSlider(value: $playback.volume, label: "Volume")
            }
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
}

// MARK: - Queue

/// The queue below the controls, derived from `env.playback.queue`: numbered
/// rows with the current track highlighted, tap to play an entry, long press
/// to remove a later entry.
private struct NowPlayingQueueSection: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    var body: some View {
        let queue = env.playback.queue
        let currentIndex = env.playback.currentIndex
        VStack(alignment: .leading, spacing: 0) {
            LithicSectionHead(title: "Up next", mark: "Queue \(TimeFormat.count(queue.count))")
            if queue.isEmpty {
                LithicText(
                    "Nothing queued. Play something and the next tracks show here.",
                    role: .detail,
                    color: theme.colors.fg3
                )
                .padding(.top, LithicMetrics.sectionTitleGap)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(queue.enumerated()), id: \.element.entryID) { pair in
                        QueueRowView(
                            index: pair.offset,
                            entry: pair.element,
                            isCurrent: pair.offset == currentIndex,
                            isPlaying: env.playback.isPlaying
                        )
                    }
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            }
        }
    }
}

private struct QueueRowView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    let index: Int
    let entry: QueueEntry
    let isCurrent: Bool
    let isPlaying: Bool

    var body: some View {
        if isCurrent {
            row
        } else {
            row.contextMenu {
                Button(role: .destructive) {
                    env.playback.removeFromQueue(at: index)
                } label: {
                    Label("Remove from queue", systemImage: "minus.circle")
                }
            }
        }
    }

    private var row: some View {
        Button {
            env.playback.playQueueEntry(at: index)
            LithicHaptics.tap()
        } label: {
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
                    LithicText(entry.track.title, role: .row, color: theme.colors.fg, lineLimit: 1)
                    LithicText(entry.track.artistLine, role: .detail, color: theme.colors.fg2, lineLimit: 1)
                }

                Spacer(minLength: 8)

                LithicText(entry.track.durationClock, role: .mono, color: theme.colors.fg3, tracking: 0.2)
            }
            .padding(.horizontal, LithicMetrics.contentInsetCompact)
            .padding(.vertical, 8)
            .frame(minHeight: 56)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(LithicRowButtonStyle(selected: isCurrent, cut: LithicCut.small))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(entry.track.title), \(entry.track.artistLine), \(entry.track.durationClock)"))
        .accessibilityValue(Text(isCurrent ? (isPlaying ? "Now playing" : "Paused") : ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(isCurrent ? "Plays this track again" : "Plays this track now"))
    }
}

// MARK: - Lyrics timing

/// One timed lyric line: the line's index in `Lyrics.lines` and its start in
/// milliseconds. Built once when the lyrics land so the playback tick only
/// runs a binary search over these pairs instead of scanning every line.
private struct TimedLyricLine: Equatable {
    let index: Int
    let timeMS: Int
}

/// Pure timing helpers for the synced lyrics view.
private enum LyricLineTiming {
    /// The timed lines in time order. Lines without a timestamp (an untimed
    /// note in an otherwise synced result) are left out of the search and
    /// never become active. Ties keep line order so the later line wins.
    static func timedLines(in lines: [LyricsLine]) -> [TimedLyricLine] {
        var result: [TimedLyricLine] = []
        result.reserveCapacity(lines.count)
        for (index, line) in lines.enumerated() {
            if let timeMS = line.timeMS {
                result.append(TimedLyricLine(index: index, timeMS: timeMS))
            }
        }
        return result.sorted { lhs, rhs in
            lhs.timeMS == rhs.timeMS ? lhs.index < rhs.index : lhs.timeMS < rhs.timeMS
        }
    }

    /// The index of the last timed line at or before `positionMS`, or nil
    /// before the first timed line. Binary search, O(log n).
    static func activeLineIndex(timedLines: [TimedLyricLine], positionMS: Int) -> Int? {
        var low = 0
        var high = timedLines.count - 1
        var found: Int?
        while low <= high {
            let mid = low + (high - low) / 2
            if timedLines[mid].timeMS <= positionMS {
                found = timedLines[mid].index
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return found
    }
}

// MARK: - Lyrics cover

/// The lyrics cover, presented full screen from Now Playing: the track's
/// title and artists, then the lyrics as `env.lyrics` found them. Synced
/// lyrics follow `env.playback.position` (the active line is the last one
/// whose timestamp has passed, found by binary search), scroll to it when it
/// changes, and seek when tapped. Unsynced lyrics are a centred plain block
/// with a "Not synced" note; an instrumental or a miss gets an honest empty
/// state; the source (LRCLIB, lrc.red or Local file) sits in the footer. The
/// cover follows the current track: a queue advance reloads it through
/// `.task(id:)`.
private struct NowPlayingLyricsView: View {
    let fallbackTrack: Track

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var phase: LyricsPhase = .loading
    @State private var timedLines: [TimedLyricLine] = []

    private enum LyricsPhase {
        case loading
        case loaded(Lyrics)
        case notFound
    }

    private var track: Track {
        env.playback.current ?? fallbackTrack
    }

    var body: some View {
        ZStack(alignment: .top) {
            theme.colors.ground
                .ignoresSafeArea()
            RegistrationSheet()
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, LithicMetrics.pageInset)
                    .padding(.top, 8)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                NowPlayingTopBar(
                    onClose: { dismiss() },
                    runningLine: "Lyrics",
                    gloss: "歌詞",
                    closeLabel: "Close lyrics"
                )
            }
        }
        .task(id: track.id) {
            await load(track)
        }
    }

    // MARK: Head

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            LithicText(track.title, role: .section, color: theme.colors.fg, lineLimit: 2)
                .accessibilityAddTraits(.isHeader)
            LithicText(track.artistLine, role: .detail, color: theme.colors.fg2, lineLimit: 1)
                .padding(.top, 2)
            LithicHairline(color: theme.colors.vein)
                .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            LyricsStatus(
                title: "Looking for lyrics…",
                detail: "Checking this iPhone, LRCLIB and lrc.red."
            )
        case .notFound:
            centered {
                noLyricsState
            }
        case .loaded(let lyrics):
            loadedContent(lyrics)
        }
    }

    @ViewBuilder
    private func loadedContent(_ lyrics: Lyrics) -> some View {
        let synced = lyrics.synced && !timedLines.isEmpty
        VStack(spacing: 0) {
            if lyrics.instrumental {
                centered {
                    EmptyState(
                        systemImage: "music.mic",
                        title: "Instrumental",
                        message: "This recording has no lyrics to show."
                    )
                }
            } else if lyrics.lines.isEmpty {
                centered {
                    noLyricsState
                }
            } else if synced {
                SyncedLyricsView(lines: lyrics.lines, timedLines: timedLines)
            } else {
                PlainLyricsView(lines: lyrics.lines)
            }
            lyricsFooter(lyrics, synced: synced)
        }
    }

    private var noLyricsState: some View {
        EmptyState(
            systemImage: "quote.bubble",
            title: "No lyrics found for “\(track.title)”",
            message: "Nothing matched in LRCLIB or lrc.red."
        )
    }

    /// Centres a state block in the space left above the footer.
    private func centered<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            content()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LithicMetrics.pageInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The foot line: "Not synced" for plain lyrics, then the source the
    /// service named ("LRCLIB", "lrc.red" or "Local file").
    private func lyricsFooter(_ lyrics: Lyrics, synced: Bool) -> some View {
        let showsUnsynced = !synced && !lyrics.instrumental && !lyrics.lines.isEmpty
        return HStack(spacing: 6) {
            if showsUnsynced {
                LithicText("Not synced", role: .caption, color: theme.colors.fg3)
                LithicText("·", role: .caption, color: theme.colors.fg3)
                    .accessibilityHidden(true)
            }
            LithicText(lyrics.source, role: .monoSm, color: theme.colors.fg3, tracking: 1.0, lineLimit: 1)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, LithicMetrics.pageInset)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text((showsUnsynced ? "Not synced. " : "") + "Lyrics from \(lyrics.source)"))
    }

    // MARK: Load

    @MainActor
    private func load(_ track: Track) async {
        phase = .loading
        timedLines = []
        let result = await env.lyrics.lyrics(for: track)
        guard !Task.isCancelled else { return }
        if let result {
            timedLines = LyricLineTiming.timedLines(in: result.lines)
            phase = .loaded(result)
        } else {
            phase = .notFound
        }
    }
}

// MARK: - Synced lyrics

/// The synced lyrics: a centred column of lines over the paper. The active
/// line (the last one whose timestamp has passed) wears the `section` role in
/// `fg` with a small `sel` blade under it; the others rest in `proof` `fg2`.
/// When the active index changes the list scrolls it to the centre over 240 ms
/// OutCubic (no animation under reduced motion); the scroll fires on index
/// change only, so it never fights a thumb that is dragging the list between
/// line changes. Tapping a timed line seeks playback to it.
private struct SyncedLyricsView: View {
    let lines: [LyricsLine]
    let timedLines: [TimedLyricLine]

    @Environment(AppEnvironment.self) private var env
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let positionMS = Int((env.playback.position * 1000).rounded(.down))
        let activeIndex = LyricLineTiming.activeLineIndex(timedLines: timedLines, positionMS: positionMS)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { pair in
                        LyricLineButton(
                            line: pair.element,
                            isActive: pair.offset == activeIndex
                        ) { timeMS in
                            seek(to: timeMS)
                        }
                        .id(pair.offset)
                    }
                }
                .padding(.horizontal, LithicMetrics.pageInset)
                .padding(.vertical, 160)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: activeIndex, initial: true) { _, newIndex in
                guard let newIndex else { return }
                scroll(to: newIndex, proxy: proxy)
            }
        }
    }

    @MainActor
    private func seek(to timeMS: Int) {
        env.playback.seek(to: Double(timeMS) / 1000)
        LithicHaptics.tap()
    }

    @MainActor
    private func scroll(to index: Int, proxy: ScrollViewProxy) {
        // One main-actor hop lets a freshly laid-out list register its rows,
        // so the first scroll after the lyrics land finds the active line.
        let animated = !reduceMotion
        Task { @MainActor in
            await Task.yield()
            if animated {
                withAnimation(LithicMotion.selectAnimation) {
                    proxy.scrollTo(index, anchor: .center)
                }
            } else {
                proxy.scrollTo(index, anchor: .center)
            }
        }
    }
}

/// One line of synced lyrics. A timed line is a button that seeks to its
/// timestamp; a line without a timestamp is plain text. Empty timed cues (an
/// instrumental break) show a centred note glyph instead of a blank row.
private struct LyricLineButton: View {
    let line: LyricsLine
    let isActive: Bool
    let onSeek: (Int) -> Void

    @Environment(\.lithicTheme) private var theme

    private var text: String {
        line.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var spokenLabel: String {
        text.isEmpty ? "Musical break" : text
    }

    var body: some View {
        if let timeMS = line.timeMS {
            Button {
                onSeek(timeMS)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(spokenLabel))
            .accessibilityValue(Text(isActive ? "Current line" : ""))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text("Seeks to this line"))
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(spokenLabel))
        }
    }

    private var content: some View {
        VStack(spacing: 6) {
            if text.isEmpty {
                Image(systemName: "music.note")
                    .font(.system(size: isActive ? 18 : 14, weight: .medium))
                    .foregroundStyle(isActive ? theme.colors.sel : theme.colors.fg3)
                    .frame(height: isActive ? 28 : 21)
            } else {
                LithicText(
                    text,
                    role: isActive ? .section : .proof,
                    color: isActive ? theme.colors.fg : theme.colors.fg2,
                    alignment: .center
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            if isActive {
                CutRect(cut: LithicCut.token)
                    .fill(theme.colors.sel)
                    .frame(width: 24, height: 3)
            }
        }
        .padding(.vertical, isActive ? 12 : 9)
        .padding(.horizontal, 8)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

// MARK: - Plain lyrics

/// Unsynced lyrics: the lines centred in `proof` `fg`, blank lines kept as
/// short gaps, inside a scroll view so long texts still reach the end.
private struct PlainLyricsView: View {
    let lines: [LyricsLine]

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { pair in
                    let text = pair.element.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty {
                        Color.clear
                            .frame(height: 13)
                            .accessibilityHidden(true)
                    } else {
                        LithicText(text, role: .proof, color: theme.colors.fg, alignment: .center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 5)
                            .frame(maxWidth: 560)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.vertical, 21)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Lyrics status

/// The waiting block of the lyrics cover: a lapis working seal over the line
/// "Looking for lyrics…" and what the service is asking.
private struct LyricsStatus: View {
    let title: String
    let detail: String

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                WorkingSeal(size: 22, color: theme.colors.lapis)
                LithicText(title, role: .row, color: theme.colors.fg, alignment: .center)
                LithicText(detail, role: .detail, color: theme.colors.fg2, alignment: .center)
                    .frame(maxWidth: LithicMetrics.emptyBodyMax)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LithicMetrics.pageInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(title) \(detail)"))
    }
}
