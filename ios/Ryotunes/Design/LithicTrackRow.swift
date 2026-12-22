import SwiftUI
import Foundation

/// One track in a Lithic slab of rows: the ordinal in mono (or the moving
/// now-playing bars for the current track), a 40 pt cover cut 6, the title
/// over the artists, and the duration in mono. The current track wears the
/// selection wash. Tapping plays the row's list from this position; a long
/// press offers Play, Play next and Add to queue, plus Add to playlist… when
/// the caller passes `onAddToPlaylist` (the Library's local rows), Remove from
/// playlist when it passes `onRemoveFromPlaylist` (a device playlist page),
/// and Delete when it passes `onDelete`.
///
/// Shared by the Library slab, Search results, playlists and artists so both
/// rows keep the same measurements, washes and VoiceOver wording.
struct LithicTrackRow: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    let track: Track
    let index: Int
    let tracks: [Track]
    let isLast: Bool
    let onDelete: (() -> Void)?
    let onAddToPlaylist: (() -> Void)?
    let onRemoveFromPlaylist: (() -> Void)?

    init(
        track: Track,
        index: Int,
        tracks: [Track],
        isLast: Bool = true,
        onDelete: (() -> Void)? = nil,
        onAddToPlaylist: (() -> Void)? = nil,
        onRemoveFromPlaylist: (() -> Void)? = nil
    ) {
        self.track = track
        self.index = index
        self.tracks = tracks
        self.isLast = isLast
        self.onDelete = onDelete
        self.onAddToPlaylist = onAddToPlaylist
        self.onRemoveFromPlaylist = onRemoveFromPlaylist
    }

    private var isCurrent: Bool {
        env.playback.current?.id == track.id
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                env.playback.play(tracks: tracks, startingAt: index)
                LithicHaptics.tap()
            } label: {
                rowContent
            }
            .buttonStyle(LithicRowButtonStyle(selected: isCurrent, cut: LithicCut.small))
            .contextMenu {
                Button {
                    env.playback.play(tracks: tracks, startingAt: index)
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                Button {
                    env.playback.playNext(track)
                } label: {
                    Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                Button {
                    env.playback.addToQueue(track)
                } label: {
                    Label("Add to queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
                if let onAddToPlaylist {
                    Divider()
                    Button {
                        onAddToPlaylist()
                    } label: {
                        Label("Add to playlist…", systemImage: "text.badge.plus")
                    }
                }
                if let onRemoveFromPlaylist {
                    Divider()
                    Button(role: .destructive) {
                        onRemoveFromPlaylist()
                    } label: {
                        Label("Remove from playlist", systemImage: "minus.circle")
                    }
                }
                if let onDelete {
                    Divider()
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(track.title), \(track.artistLine), \(track.durationClock)"))
            .accessibilityValue(Text(accessibilityState))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text("Plays this song and the songs after it"))

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }

    private var accessibilityState: String {
        guard isCurrent else { return "" }
        return env.playback.isPlaying ? "Now playing" : "Paused"
    }

    private var rowContent: some View {
        HStack(spacing: 0) {
            Group {
                if isCurrent {
                    NowPlayingBars(isPlaying: env.playback.isPlaying)
                        .frame(width: 22, height: 14, alignment: .leading)
                } else {
                    LithicText(String(format: "%02d", index + 1), role: .mono, color: theme.colors.fg3, tracking: 0.4)
                }
            }
            .frame(width: 26, alignment: .leading)

            ArtworkView(thumbnailURL: track.thumbnailURL, side: 40, cut: LithicCut.artThumb)

            VStack(alignment: .leading, spacing: 2) {
                LithicText(track.title, role: .row, color: theme.colors.fg, lineLimit: 1)
                LithicText(track.artistLine, role: .detail, color: theme.colors.fg2, lineLimit: 1)
            }
            .padding(.leading, LithicMetrics.sectionTitleGap)

            Spacer(minLength: 8)

            LithicText(track.durationClock, role: .mono, color: theme.colors.fg3, tracking: 0.2)
        }
        .padding(.horizontal, LithicMetrics.contentInsetCompact)
        .frame(minHeight: 60)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
