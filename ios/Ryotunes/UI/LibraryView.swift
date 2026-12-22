import SwiftUI
import Foundation
import UniformTypeIdentifiers

/// The Library place: every imported local track as a Lithic slab of ruled
/// rows, with import from Files, pull to refresh, a context menu on each row
/// and a Hub-style confirm before a delete.
struct LibraryView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme

    @State private var showImporter = false

    var body: some View {
        let tracks = env.library.tracks
        let importing = env.library.isImporting
        let library = env.library
        let overlayCenter = overlays
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LithicPageHead(
                    title: "Library",
                    lead: "Your music on this iPhone, ready to play.",
                    facts: [
                        SpecFact(label: "Songs", value: TimeFormat.count(tracks.count)),
                        SpecFact(label: "Time", value: TimeFormat.clock(tracks.reduce(0) { $0 + $1.duration }))
                    ]
                ) {
                    LithicPlaqueButton(
                        title: importing ? "Importing" : "Import",
                        systemImage: "plus",
                        tier: tracks.isEmpty ? .quiet : .gold,
                        size: .small,
                        busy: importing
                    ) {
                        showImporter = true
                    }
                    .accessibilityHint(Text("Choose audio files or folders from Files"))
                }
                .lithicReveal(0)

                if importing {
                    importingLine
                        .padding(.top, 8)
                }

                LithicSectionHead(title: "Local music", mark: "01 / 01")
                    .padding(.top, LithicMetrics.headerBottom)
                    .lithicReveal(1)

                if tracks.isEmpty {
                    EmptyState(
                        systemImage: "music.note.list",
                        title: "No local music yet",
                        message: "Add the audio files you keep on this iPhone. They are copied into Ryotunes and stay here, ready to play."
                    ) {
                        LithicPlaqueButton(
                            title: importing ? "Importing" : "Import music",
                            systemImage: "plus",
                            tier: .gold,
                            size: .regular,
                            busy: importing
                        ) {
                            showImporter = true
                        }
                        .accessibilityHint(Text("Choose audio files or folders from Files"))
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(2)
                } else {
                    LithicSlab(inset: 0) {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(tracks.enumerated()), id: \.element.id) { pair in
                                TrackRowView(
                                    track: pair.element,
                                    index: pair.offset,
                                    tracks: tracks,
                                    isLast: pair.offset == tracks.count - 1,
                                    onDelete: { requestDelete(pair.element) }
                                )
                            }
                        }
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                    .lithicReveal(2)
                }

                LithicColophon(pageID: "library")
                    .padding(.top, LithicMetrics.pageBottom)
            }
            .padding(.horizontal, LithicMetrics.pageInset)
            .padding(.top, 8)
            .padding(.bottom, LithicMetrics.pageInset)
        }
        .refreshable {
            await reloadLibrary()
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: LocalScanner.supportedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            LibraryView.handleImportSelection(result, library: library, overlayCenter: overlayCenter)
        }
    }

    private var importingLine: some View {
        HStack(spacing: 8) {
            WorkingSeal(size: 12, color: theme.colors.lapis)
            LithicText("Importing files", role: .detail, color: theme.colors.lapis, lineLimit: 1)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Import

    @MainActor
    static func handleImportSelection(_ result: Result<[URL], Error>, library: LibraryStore, overlayCenter: LithicOverlayCenter) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            Task { @MainActor in
                let outcome = await library.importURLs(urls)
                LibraryView.report(outcome: outcome, requested: urls.count, overlayCenter: overlayCenter)
            }
        case .failure(let error):
            let nsError = error as NSError
            guard nsError.code != NSUserCancelledError else { return }
            let message = error.localizedDescription
            overlayCenter.present(LithicDialogModel(
                title: "Could not open the files",
                message: "\(message) Try again, or pick another file.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            ))
        }
    }

    /// Surfaces an import's outcome: a placard for the songs that landed, and
    /// one dialog naming every file that did not, with the reason the store
    /// gave for it.
    @MainActor
    static func report(outcome: ImportResult, requested: Int, overlayCenter: LithicOverlayCenter) {
        if outcome.failures.isEmpty {
            if outcome.imported > 0 {
                overlayCenter.showPlacard(outcome.imported == 1 ? "Imported 1 song" : "Imported \(outcome.imported) songs")
            } else {
                overlayCenter.showPlacard("Nothing new was imported")
            }
            return
        }

        if outcome.imported > 0 {
            overlayCenter.showPlacard(outcome.imported == 1 ? "Imported 1 song" : "Imported \(outcome.imported) songs")
        }

        let shown = Array(outcome.failures.prefix(4))
        let extra = outcome.failures.count - shown.count
        var lines = shown.map { "- \($0)" }
        if extra > 0 {
            lines.append("and \(extra) more")
        }

        let title = outcome.imported > 0 ? "Some files could not be imported" : "Could not import the files"
        let head = outcome.imported > 0
            ? "Imported \(outcome.imported) of \(requested) files. These could not be imported:"
            : "No files were imported. These could not be imported:"
        overlayCenter.present(LithicDialogModel(
            title: title,
            message: head + "\n\n" + lines.joined(separator: "\n"),
            actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
        ))
    }

    // MARK: Refresh

    @MainActor
    private func reloadLibrary() async {
        do {
            try env.library.reload()
        } catch {
            let message = error.localizedDescription
            overlays.present(LithicDialogModel(
                title: "Could not refresh the library",
                message: "\(message) Try again.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            ))
        }
    }

    // MARK: Delete

    @MainActor
    private func requestDelete(_ track: Track) {
        let library = env.library
        let playback = env.playback
        let overlayCenter = overlays
        let title = track.title
        overlayCenter.present(LithicDialogModel(
            title: "Delete “\(title)”?",
            message: "The song is removed from your library, along with its imported copy on this iPhone. You can import it again from Files if you want it back.",
            actions: [
                LithicDialogAction(title: "Cancel", kind: .quiet, action: {}),
                LithicDialogAction(title: "Delete", kind: .danger) {
                    do {
                        try library.delete(track)
                        playback.removeTracks(ids: [track.id])
                        overlayCenter.showPlacard("Deleted “\(title)”")
                    } catch {
                        let message = error.localizedDescription
                        overlayCenter.present(LithicDialogModel(
                            title: "Could not delete “\(title)”",
                            message: "\(message) Try again.",
                            actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                        ))
                    }
                }
            ]
        ))
    }
}

// MARK: - Track row

/// One track in the library slab: ordinal in mono (or the moving now-playing
/// bars for the current track), 40 pt cover cut 6, title over artists, and
/// the duration in mono. The current track wears the selection wash. Tapping
/// plays the library from this row; a long press offers Play, Play next, Add
/// to queue and Delete.
private struct TrackRowView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    let track: Track
    let index: Int
    let tracks: [Track]
    let isLast: Bool
    let onDelete: () -> Void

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
                Divider()
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("Delete", systemImage: "trash")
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
