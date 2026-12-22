import SwiftUI
import Foundation

/// Now Playing, presented full screen from the mini player: the large cover
/// registered by plate ticks over the blurred cover backdrop, the title with
/// its like plaque, artists and album, the seek bar, the transport, the
/// stop-after-current chip and volume, and the queue below. Everything is read
/// from `env.playback`; with nothing loaded it shows an honest empty state.
///
/// The like plaque sits beside the title and appears only when the current
/// track's provider keeps likes and the reader is signed in to it (SoundCloud,
/// TIDAL or YouTube Music). Tapping it toggles the like at once and asks
/// `provider.rate(trackID:rating:)`; a success raises the "Liked" or "Removed
/// from liked" placard, a failure puts the heart back and explains why.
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
                            onToggleLike: { toggleLike(track) }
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
/// and the page place. A paper fade behind the bar keeps the line readable
/// while the cover backdrop passes under it.
private struct NowPlayingTopBar: View {
    let onClose: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onClose) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(LithicIconButtonStyle(tier: .quiet, side: 44, glyphSize: 17))
            .accessibilityLabel(Text("Close now playing"))

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText("§ 07", role: .monoSm, color: theme.colors.sel, tracking: 0.8, lineLimit: 1)
                LithicText("Ryotunes / Now playing", role: .monoSm, color: theme.colors.fg2, tracking: 1.4, uppercase: true, lineLimit: 1)
                    .minimumScaleFactor(0.8)
                LithicText("再生", role: .caption, color: theme.colors.fg3, tracking: 1, lineLimit: 1)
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
/// the track's provider can take a like. The plaque keeps its 44 pt target
/// and rests at the title's top edge so the words keep the rest of the width.
private struct NowPlayingInfo: View {
    let track: Track
    let canRate: Bool
    let isLiked: Bool
    let isRating: Bool
    let onToggleLike: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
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
        .frame(maxWidth: .infinity, alignment: .leading)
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
