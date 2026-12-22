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
                                LithicTrackRow(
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
