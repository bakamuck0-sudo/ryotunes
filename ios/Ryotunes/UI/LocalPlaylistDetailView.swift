import SwiftUI
import Foundation

/// A device playlist page pushed inside Library's stack. Everything reads
/// from `env.playlists` synchronously (local SQLite): the title and facts over
/// a gold "Play all" plaque, the songs as `LithicTrackRow`s that play the
/// playlist from the tapped row, "Edit" for drag reordering, "Rename" through
/// the Lithic prompt dialog, and "Delete" behind a Lithic confirm. The page
/// reloads on appear and after every change so it always shows what the store
/// holds.
///
/// Edit mode swaps the page for a reorder layout: the detail bar, the title
/// with a "Done" plaque and a short hint, then a transparent `List` whose rows
/// carry `.onMove`. Each move updates the list at once and persists through
/// `env.playlists.reorder(id:from:to:)`; `onMove` hands over an insertion
/// offset in the list before removal while the store takes the song's final
/// zero-based position, so the view subtracts one when a song moves down.
struct LocalPlaylistDetailView: View {
    let playlistID: String

    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var playlist: DevicePlaylist?
    @State private var tracks: [Track] = []
    @State private var hasLoaded = false
    @State private var editMode: EditMode = .inactive
    @State private var renamePrompt: LithicPromptModel?

    var body: some View {
        Group {
            if !hasLoaded {
                Color.clear
            } else if let playlist {
                if editMode == .active {
                    editBody(playlist)
                } else {
                    readBody(playlist)
                }
            } else {
                missingBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .lithicPaperBackground()
        .overlay {
            ZStack {
                if let prompt = renamePrompt {
                    LithicPromptDialogView(model: prompt, onDismiss: { renamePrompt = nil })
                        .id(prompt.id)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : LithicMotion.dialogInAnimation, value: renamePrompt?.id)
        }
        .task {
            reload()
        }
    }

    // MARK: Read layout

    private func readBody(_ playlist: DevicePlaylist) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicDetailBar(section: "Playlist", provider: .local) {
                    dismiss()
                }
                header(playlist)
                    .padding(.top, 4)
                actionRow(playlist)
                    .padding(.top, LithicMetrics.headerBottom)
                if tracks.isEmpty {
                    EmptyState(
                        systemImage: "music.note.list",
                        title: "This playlist is empty",
                        message: "Add songs from your library or Now Playing."
                    ) {
                        LithicPlaqueButton(
                            title: "Back to library",
                            systemImage: "chevron.left",
                            tier: .quiet,
                            size: .regular
                        ) {
                            dismiss()
                        }
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                } else {
                    LithicSectionHead(title: "Tracks", mark: LithicOrdinal.mark(1, of: 1))
                        .padding(.top, LithicMetrics.headerBottom)
                    LithicSlab(inset: 0) {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(tracks.enumerated()), id: \.element.id) { pair in
                                LithicTrackRow(
                                    track: pair.element,
                                    index: pair.offset,
                                    tracks: tracks,
                                    isLast: pair.offset == tracks.count - 1,
                                    onRemoveFromPlaylist: { remove(pair.element) }
                                )
                            }
                        }
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                }
                LithicColophon(pageID: "playlist")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 4)
            .padding(.bottom, LithicMetrics.pageInset)
        }
    }

    private func header(_ playlist: DevicePlaylist) -> some View {
        LithicDetailHead(
            thumbnailURL: nil,
            kicker: "Playlist",
            title: playlist.title,
            facts: [
                SpecFact(label: "Tracks", value: TimeFormat.count(tracks.count)),
                SpecFact(label: "Time", value: TimeFormat.total(tracks.reduce(0) { $0 + $1.duration }))
            ]
        )
    }

    private func actionRow(_ playlist: DevicePlaylist) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !tracks.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        playAllButton
                        Spacer(minLength: 8)
                        editButton
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        playAllButton
                        editButton
                    }
                }
            }
            HStack(spacing: 8) {
                LithicPlaqueButton(title: "Rename", systemImage: "pencil", tier: .quiet, size: .small) {
                    presentRenamePrompt(playlist)
                }
                .accessibilityHint(Text("Gives this playlist a new name"))
                LithicPlaqueButton(title: "Delete", systemImage: "trash", tier: .dangerLine, size: .small) {
                    confirmDelete(playlist)
                }
                .accessibilityHint(Text("Deletes this playlist from this iPhone"))
                Spacer(minLength: 0)
            }
        }
    }

    private var playAllButton: some View {
        LithicPlaqueButton(title: "Play all", systemImage: "play.fill", tier: .gold, size: .regular) {
            env.playback.play(tracks: tracks, startingAt: 0)
            LithicHaptics.tap()
        }
        .accessibilityHint(Text("Plays every track in this playlist from the start"))
    }

    private var editButton: some View {
        LithicPlaqueButton(title: "Edit", systemImage: "arrow.up.arrow.down", tier: .line, size: .small) {
            beginEditing()
        }
        .accessibilityHint(Text("Lets you drag songs into a new order"))
    }

    // MARK: Edit layout

    private func editBody(_ playlist: DevicePlaylist) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                LithicDetailBar(section: "Playlist", provider: .local) {
                    dismiss()
                }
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
                        LithicText(playlist.title, role: .section, color: theme.colors.fg, lineLimit: 2)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Spacer(minLength: 8)
                    LithicPlaqueButton(title: "Done", systemImage: "checkmark", tier: .on, size: .small) {
                        endEditing()
                    }
                    .accessibilityHint(Text("Leaves edit mode; the new order is already saved"))
                }
                .padding(.top, 4)
                LithicText(
                    "Drag a song by its handle to move it. Each move is saved straight away.",
                    role: .detail,
                    color: theme.colors.fg2
                )
                .padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 4)

            List {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { pair in
                    ReorderTrackRow(
                        track: pair.element,
                        index: pair.offset,
                        isLast: pair.offset == tracks.count - 1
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
                    moveTracks(from: source, to: destination)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, $editMode)
            .padding(.top, LithicMetrics.sectionTitleGap)
        }
    }

    // MARK: Missing playlist

    private var missingBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicDetailBar(section: "Playlist", provider: .local) {
                    dismiss()
                }
                EmptyState(
                    systemImage: "music.note.list",
                    title: "Playlist not found",
                    message: "This playlist is no longer on this iPhone."
                ) {
                    LithicPlaqueButton(
                        title: "Back to library",
                        systemImage: "chevron.left",
                        tier: .quiet,
                        size: .regular
                    ) {
                        dismiss()
                    }
                }
                .padding(.top, LithicMetrics.headerBottom)
                LithicColophon(pageID: "playlist")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 4)
            .padding(.bottom, LithicMetrics.pageInset)
        }
    }

    // MARK: Load

    @MainActor
    private func reload() {
        playlist = env.playlists.playlists().first { $0.id == playlistID }
        tracks = env.playlists.tracks(in: playlistID)
        hasLoaded = true
    }

    // MARK: Editing

    @MainActor
    private func beginEditing() {
        guard tracks.count > 1 else {
            overlays.showPlacard("Add at least two songs to change their order")
            return
        }
        LithicHaptics.select()
        editMode = .active
    }

    @MainActor
    private func endEditing() {
        editMode = .inactive
    }

    @MainActor
    private func moveTracks(from source: IndexSet, to destination: Int) {
        guard let from = source.first else { return }
        // `onMove` reports an insertion offset in the list before removal;
        // the store takes the song's final zero-based position.
        let target = destination > from ? destination - 1 : destination
        var updated = tracks
        updated.move(fromOffsets: source, toOffset: destination)
        tracks = updated
        do {
            try env.playlists.reorder(id: playlistID, from: from, to: target)
            reload()
        } catch {
            reload()
            overlays.present(LithicDialogModel(
                title: "Could not reorder the playlist",
                message: "\(error.localizedDescription) The order was put back the way it was.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            ))
        }
    }

    // MARK: Rename

    @MainActor
    private func presentRenamePrompt(_ playlist: DevicePlaylist) {
        renamePrompt = LithicPromptModel(
            title: "Rename playlist",
            message: "Give “\(playlist.title)” a new name.",
            placeholder: "Playlist title",
            confirmTitle: "Save",
            confirmKind: .gold,
            initialText: playlist.title,
            onConfirm: { title in rename(to: title) }
        )
    }

    @MainActor
    private func rename(to title: String) {
        guard title != playlist?.title else { return }
        do {
            try env.playlists.rename(id: playlistID, title: title)
            reload()
            if let updated = playlist {
                overlays.showPlacard("Renamed to “\(updated.title)”")
            }
        } catch {
            overlays.present(LithicDialogModel(
                title: "Could not rename the playlist",
                message: "\(error.localizedDescription) Try again.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            ))
        }
    }

    // MARK: Remove

    @MainActor
    private func remove(_ track: Track) {
        let title = track.title
        do {
            try env.playlists.remove(trackID: track.id, from: playlistID)
            reload()
            overlays.showPlacard("Removed “\(title)” from the playlist")
        } catch {
            reload()
            overlays.present(LithicDialogModel(
                title: "Could not remove “\(title)”",
                message: "\(error.localizedDescription) Try again.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            ))
        }
    }

    // MARK: Delete

    @MainActor
    private func confirmDelete(_ playlist: DevicePlaylist) {
        let store = env.playlists
        let overlayCenter = overlays
        let id = playlistID
        let title = playlist.title
        let dismissAction = dismiss
        overlayCenter.present(LithicDialogModel(
            title: "Delete “\(title)”?",
            message: "The playlist is removed from this iPhone. The songs themselves stay in your library and in your other playlists.",
            actions: [
                LithicDialogAction(title: "Cancel", kind: .quiet, action: {}),
                LithicDialogAction(title: "Delete", kind: .danger) {
                    do {
                        try store.delete(id: id)
                        overlayCenter.showPlacard("Deleted “\(title)”")
                        dismissAction()
                    } catch {
                        overlayCenter.present(LithicDialogModel(
                            title: "Could not delete “\(title)”",
                            message: "\(error.localizedDescription) Try again.",
                            actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                        ))
                    }
                }
            ]
        ))
    }
}

// MARK: - Reorder row

/// One song in the reorder list: the same measurements as `LithicTrackRow`
/// (ordinal or now-playing bars, 40 pt cover, title over artists, duration,
/// a vein hairline) without the play button or context menu, because in edit
/// mode the row belongs to the list's drag handle. The system draws the
/// reorder grip at the trailing edge.
private struct ReorderTrackRow: View {
    let track: Track
    let index: Int
    let isLast: Bool

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    private var isCurrent: Bool {
        env.playback.current?.id == track.id
    }

    var body: some View {
        VStack(spacing: 0) {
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
            .padding(.vertical, 8)
            .frame(minHeight: 60)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("\(track.title), \(track.artistLine), \(track.durationClock)"))

            if !isLast {
                LithicHairline(color: theme.colors.vein)
            }
        }
    }
}
