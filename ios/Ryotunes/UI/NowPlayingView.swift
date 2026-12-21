import SwiftUI
import Foundation

/// Now Playing, presented full screen from the mini player: the large cover
/// registered by plate ticks over the blurred cover backdrop, the title,
/// artists and album, the seek bar, the transport, the stop-after-current
/// chip and volume, and the queue below. Everything is read from
/// `env.playback`; with nothing loaded it shows an honest empty state.
struct NowPlayingView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.dismiss) private var dismiss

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

                        NowPlayingInfo(track: track)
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

private struct NowPlayingInfo: View {
    let track: Track

    @Environment(\.lithicTheme) private var theme

    var body: some View {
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
