import SwiftUI
import Foundation

// MARK: - Copy

/// Wording shared by the playlist surfaces (Library cards, the add-to-playlist
/// picker, the playlist pages).
enum PlaylistCopy {
    /// "No tracks yet", "1 track" or "5 tracks".
    static func trackCount(_ count: Int) -> String {
        if count <= 0 { return "No tracks yet" }
        if count == 1 { return "1 track" }
        return "\(count) tracks"
    }
}

// MARK: - Prompt dialog model

/// A Lithic dialog that asks for one line of text: the playlist name when a
/// playlist is created or renamed. Same plane, scrim, type and action row as
/// `LithicDialogModel`; the extra field is the `field` plane cut 8 with an
/// `edge` hairline that turns `fg2` while focused (the search field's recipe).
/// The confirm plaque is disabled while the field holds only whitespace.
struct LithicPromptModel: Identifiable {
    let id: UUID
    let title: String
    let message: String
    let placeholder: String
    let confirmTitle: String
    let confirmKind: LithicDialogAction.Kind
    let initialText: String
    let onConfirm: (String) -> Void

    init(
        title: String,
        message: String,
        placeholder: String = "Name",
        confirmTitle: String,
        confirmKind: LithicDialogAction.Kind = .gold,
        initialText: String = "",
        onConfirm: @escaping (String) -> Void
    ) {
        self.id = UUID()
        self.title = title
        self.message = message
        self.placeholder = placeholder
        self.confirmTitle = confirmTitle
        self.confirmKind = confirmKind
        self.initialText = initialText
        self.onConfirm = onConfirm
    }
}

// MARK: - Prompt dialog view

/// The Lithic text prompt: `stone4` plane cut 8 with a vein hairline over the
/// scrim, the title in `section`, the body in `body` `fg2`, a Lithic text
/// field, then Cancel and the confirm plaque. A press on the scrim cancels;
/// the keyboard's return key confirms; the field is focused as the dialog
/// lands. The caller draws it as an overlay and gives it `.id(model.id)` so a
/// new prompt starts with fresh text.
struct LithicPromptDialogView: View {
    let model: LithicPromptModel
    let onDismiss: () -> Void

    @Environment(\.lithicTheme) private var theme
    @FocusState private var focused: Bool
    @State private var text: String

    init(model: LithicPromptModel, onDismiss: @escaping () -> Void) {
        self.model = model
        self.onDismiss = onDismiss
        _text = State(initialValue: model.initialText)
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            theme.colors.scrim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                LithicText(model.title, role: .section, color: theme.colors.fg)
                    .accessibilityAddTraits(.isHeader)
                LithicText(model.message, role: .body, color: theme.colors.fg2)
                    .padding(.top, LithicMetrics.dialogTitleGap)
                    .fixedSize(horizontal: false, vertical: true)
                field
                    .padding(.top, LithicMetrics.dialogActionsGap)
                HStack(spacing: LithicMetrics.dialogActionGap) {
                    Button("Cancel") {
                        onDismiss()
                    }
                    .buttonStyle(LithicPlaqueButtonStyle(tier: .quiet, size: .small))
                    Button(model.confirmTitle) {
                        confirm()
                    }
                    .buttonStyle(LithicPlaqueButtonStyle(tier: tier(for: model.confirmKind), size: .small))
                    .disabled(trimmed.isEmpty)
                    Spacer(minLength: 0)
                }
                .padding(.top, LithicMetrics.dialogActionsGap)
            }
            .padding(LithicMetrics.dialogPadding)
            .frame(maxWidth: LithicMetrics.dialogMaxWidth, alignment: .leading)
            .background {
                CutRect(cut: LithicCut.overlay)
                    .fill(theme.colors.stone4)
            }
            .overlay {
                CutRect(cut: LithicCut.overlay)
                    .strokeBorder(theme.colors.vein, lineWidth: LithicMetrics.hairline)
            }
            .padding(.horizontal, 21)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .task {
            await focusField()
        }
    }

    /// Lets the dialog land before raising the keyboard, so the focus request
    /// is not dropped while the overlay is still being added.
    @MainActor
    private func focusField() async {
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        focused = true
    }

    private var field: some View {
        TextField(
            "",
            text: $text,
            prompt: Text(model.placeholder).foregroundStyle(theme.colors.fg3)
        )
        .lithicType(.body)
        .foregroundStyle(theme.colors.fg)
        .focused($focused)
        .submitLabel(.done)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.words)
        .onSubmit { confirm() }
        .padding(.horizontal, LithicMetrics.searchInset)
        .frame(minHeight: LithicMetrics.searchHeight)
        .background {
            CutRect(cut: LithicCut.mid)
                .fill(theme.colors.field)
        }
        .overlay {
            CutRect(cut: LithicCut.mid)
                .strokeBorder(focused ? theme.colors.fg2 : theme.colors.edge, lineWidth: LithicMetrics.hairline)
                .allowsHitTesting(false)
        }
        .accessibilityLabel(Text(model.placeholder))
    }

    private func tier(for kind: LithicDialogAction.Kind) -> LithicPlaqueTier {
        switch kind {
        case .quiet: return .quiet
        case .gold: return .gold
        case .danger: return .danger
        }
    }

    @MainActor
    private func confirm() {
        let value = trimmed
        guard !value.isEmpty else { return }
        onDismiss()
        model.onConfirm(value)
    }
}

// MARK: - Add to playlist picker

/// The add-to-playlist cover, presented full screen from Now Playing and from
/// the Library's local rows: the song being added, every device playlist with
/// its track count, and, when the reader is signed in to YouTube Music and the
/// song is a YouTube Music track, the account's YouTube Music playlists loaded
/// from `provider.library()`. Tapping a device playlist calls
/// `env.playlists.add(_:to:)`; tapping a YouTube Music playlist calls
/// `PlaylistEditor.addToPlaylist`. Both report the playlist title through
/// `onAdded`; the caller raises the "Added to “Title”" placard once the cover
/// dismisses. "New playlist…" creates a YouTube Music playlist when signed in
/// with a YouTube track, otherwise a device playlist, and adds the song.
/// Failures (including the duplicate-track message) raise a Lithic dialog
/// inside the cover.
struct LithicAddToPlaylistPicker: View {
    let track: Track
    let onAdded: (String) -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var devicePlaylists: [DevicePlaylist] = []
    @State private var youtubePlaylists: [BrowseItem] = []
    @State private var youtubePhase: YouTubePhase = .idle
    @State private var hasLoaded = false
    @State private var prompt: LithicPromptModel?
    @State private var errorDialog: LithicDialogModel?
    @State private var busyKey: String?
    @State private var youtubeTask: Task<Void, Never>?

    private enum YouTubePhase: Equatable {
        case idle
        case loading
        case loaded
        case failed
    }

    private var youtubeEditor: (any PlaylistEditor)? {
        env.providers.provider(for: .youtube) as? any PlaylistEditor
    }

    /// YouTube Music playlists are offered when the account is signed in, the
    /// provider can edit playlists and the song itself comes from YouTube
    /// Music (a SoundCloud or local track cannot be added there).
    private var showsYouTubePlaylists: Bool {
        track.source == .youtube && env.youtubeAuth.isSignedIn && youtubeEditor != nil
    }

    private var createsOnYouTube: Bool {
        showsYouTubePlaylists
    }

    var body: some View {
        ZStack(alignment: .top) {
            theme.colors.ground
                .ignoresSafeArea()
            RegistrationSheet()
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    trackSlab
                    LithicSectionHead(
                        title: "Your playlists",
                        mark: hasLoaded && !devicePlaylists.isEmpty ? TimeFormat.count(devicePlaylists.count) : nil
                    )
                    .padding(.top, LithicMetrics.headerBottom)
                    if hasLoaded {
                        devicePlaylistsBody
                            .padding(.top, LithicMetrics.sectionTitleGap)
                    }
                    if showsYouTubePlaylists {
                        youtubeSection
                            .padding(.top, LithicMetrics.headerBottom)
                    }
                    newPlaylistRow
                        .padding(.top, LithicMetrics.sectionTitleGap)
                    LithicColophon(pageID: "add to playlist")
                        .padding(.top, LithicMetrics.pageBottom)
                }
                .padding(.horizontal, LithicMetrics.pageInset)
                .padding(.top, 8)
                .padding(.bottom, LithicMetrics.pageInset)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                AddToPlaylistTopBar(onClose: { dismiss() })
            }
        }
        .overlay {
            ZStack {
                if let dialog = errorDialog {
                    LithicDialogView(model: dialog, onDismiss: { errorDialog = nil })
                        .transition(.opacity)
                }
                if let prompt {
                    LithicPromptDialogView(model: prompt, onDismiss: { self.prompt = nil })
                        .id(prompt.id)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : LithicMotion.dialogInAnimation, value: errorDialog?.id)
            .animation(reduceMotion ? nil : LithicMotion.dialogInAnimation, value: prompt?.id)
        }
        .onAppear {
            reload()
        }
        .onDisappear {
            youtubeTask?.cancel()
        }
    }

    // MARK: Head

    private var trackSlab: some View {
        LithicSlab(inset: LithicMetrics.contentInsetCompact) {
            HStack(spacing: LithicMetrics.sectionTitleGap) {
                ArtworkView(thumbnailURL: track.thumbnailURL, side: 40, cut: LithicCut.artThumb)
                VStack(alignment: .leading, spacing: 2) {
                    LithicText(
                        "Add to playlist",
                        role: .monoSm,
                        color: theme.colors.fg3,
                        tracking: 1.2,
                        uppercase: true,
                        lineLimit: 1
                    )
                    LithicText(track.title, role: .row, color: theme.colors.fg, lineLimit: 1)
                    LithicText(track.artistLine, role: .detail, color: theme.colors.fg2, lineLimit: 1)
                }
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Add \(track.title) by \(track.artistLine) to a playlist"))
    }

    // MARK: Playlists

    @ViewBuilder
    private var devicePlaylistsBody: some View {
        if devicePlaylists.isEmpty {
            LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                LithicText(
                    "No playlists yet. Create one and this song is added to it.",
                    role: .detail,
                    color: theme.colors.fg2
                )
                .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            LithicSlab(inset: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(devicePlaylists.enumerated()), id: \.element.id) { pair in
                        AddToPlaylistRow(
                            title: pair.element.title,
                            subtitle: PlaylistCopy.trackCount(pair.element.trackCount),
                            icon: "music.note.list",
                            index: pair.offset,
                            isLast: pair.offset == devicePlaylists.count - 1,
                            isBusy: busyKey == "device:\(pair.element.id)"
                        ) {
                            addToDevice(pair.element)
                        }
                    }
                }
            }
        }
    }

    private var youtubeSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                LithicProviderMark(provider: .youtube)
                Rectangle()
                    .fill(theme.colors.lineWash)
                    .frame(height: LithicMetrics.hairline)
                    .accessibilityHidden(true)
            }
            switch youtubePhase {
            case .idle, .loading:
                LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                    HStack(spacing: 10) {
                        WorkingSeal(size: 14, color: theme.colors.lapis)
                        LithicText(
                            "Loading YouTube Music playlists",
                            role: .detail,
                            color: theme.colors.fg2,
                            lineLimit: 2
                        )
                        Spacer(minLength: 0)
                    }
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("Loading YouTube Music playlists"))
            case .failed:
                LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                    LithicText(
                        "Could not load your YouTube Music playlists. The playlists on this iPhone still work.",
                        role: .detail,
                        color: theme.colors.fg2
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, LithicMetrics.sectionTitleGap)
            case .loaded:
                if youtubePlaylists.isEmpty {
                    LithicSlab(inset: LithicMetrics.contentInsetCompact) {
                        LithicText(
                            "No playlists on YouTube Music yet. Create one and this song is added to it.",
                            role: .detail,
                            color: theme.colors.fg2
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                } else {
                    LithicSlab(inset: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(youtubePlaylists.enumerated()), id: \.element.id) { pair in
                                AddToPlaylistRow(
                                    title: pair.element.title,
                                    subtitle: youtubeSubtitle(pair.element),
                                    icon: "play.rectangle",
                                    index: pair.offset,
                                    isLast: pair.offset == youtubePlaylists.count - 1,
                                    isBusy: busyKey == "youtube:\(pair.element.id)"
                                ) {
                                    addToYouTube(pair.element)
                                }
                            }
                        }
                    }
                    .padding(.top, LithicMetrics.sectionTitleGap)
                }
            }
        }
    }

    private func youtubeSubtitle(_ item: BrowseItem) -> String {
        if let subtitle = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !subtitle.isEmpty {
            return subtitle
        }
        return "YouTube Music playlist"
    }

    private var newPlaylistRow: some View {
        LithicSlab(inset: 0) {
            Button {
                presentNewPlaylistPrompt()
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(theme.colors.sel)
                        .frame(width: 26, alignment: .leading)
                        .accessibilityHidden(true)
                    LithicText("New playlist…", role: .row, color: theme.colors.fg, lineLimit: 1)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, LithicMetrics.contentInsetCompact)
                .frame(minHeight: 56)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(LithicRowButtonStyle(cut: LithicCut.small))
            .accessibilityLabel(Text("New playlist"))
            .accessibilityHint(Text("Creates a playlist and adds this song to it"))
        }
    }

    // MARK: Load

    @MainActor
    private func reload() {
        devicePlaylists = env.playlists.playlists()
        hasLoaded = true
        reloadYouTube()
    }

    @MainActor
    private func reloadYouTube() {
        youtubeTask?.cancel()
        youtubeTask = nil
        guard showsYouTubePlaylists, let provider = env.providers.provider(for: .youtube) else {
            youtubePlaylists = []
            youtubePhase = .idle
            return
        }
        youtubePhase = .loading
        youtubeTask = Task { @MainActor in
            do {
                let snapshot = try await provider.library()
                guard !Task.isCancelled else { return }
                youtubePlaylists = snapshot.playlists
                youtubePhase = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                if error is CancellationError { return }
                youtubePlaylists = []
                youtubePhase = .failed
            }
        }
    }

    // MARK: Actions

    @MainActor
    private func addToDevice(_ playlist: DevicePlaylist) {
        guard busyKey == nil else { return }
        do {
            try env.playlists.add(track, to: playlist.id)
            onAdded(playlist.title)
            dismiss()
        } catch {
            errorDialog = LithicDialogModel(
                title: "Could not add “\(track.title)”",
                message: "\(error.localizedDescription) Try again.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            )
        }
    }

    @MainActor
    private func addToYouTube(_ item: BrowseItem) {
        guard busyKey == nil else { return }
        guard let editor = youtubeEditor else {
            errorDialog = LithicDialogModel(
                title: "Could not add “\(track.title)”",
                message: "YouTube Music is not available on this iPhone.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            )
            return
        }
        let key = "youtube:\(item.id)"
        busyKey = key
        let playlistID = item.id
        let playlistTitle = item.title
        let trackID = track.id
        let trackTitle = track.title
        Task { @MainActor in
            do {
                try await editor.addToPlaylist(playlistID: playlistID, trackID: trackID)
                guard !Task.isCancelled else { return }
                busyKey = nil
                onAdded(playlistTitle)
                dismiss()
            } catch {
                if busyKey == key { busyKey = nil }
                if error is CancellationError { return }
                errorDialog = LithicDialogModel(
                    title: "Could not add “\(trackTitle)”",
                    message: ProviderActionCopy.message(for: error, provider: .youtube),
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                )
            }
        }
    }

    @MainActor
    private func presentNewPlaylistPrompt() {
        let message: String
        if createsOnYouTube {
            message = "Name the playlist. “\(track.title)” is added to your YouTube Music library."
        } else {
            message = "Name the playlist. “\(track.title)” is added to it."
        }
        prompt = LithicPromptModel(
            title: "New playlist",
            message: message,
            placeholder: "Playlist title",
            confirmTitle: "Create and add",
            confirmKind: .gold,
            initialText: "",
            onConfirm: { title in createAndAdd(title) }
        )
    }

    @MainActor
    private func createAndAdd(_ title: String) {
        if createsOnYouTube {
            createAndAddOnYouTube(title)
        } else {
            createAndAddOnDevice(title)
        }
    }

    @MainActor
    private func createAndAddOnDevice(_ title: String) {
        let created: DevicePlaylist
        do {
            created = try env.playlists.create(title: title)
        } catch {
            errorDialog = LithicDialogModel(
                title: "Could not create the playlist",
                message: "\(error.localizedDescription) Try again.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            )
            return
        }
        do {
            try env.playlists.add(track, to: created.id)
            onAdded(created.title)
            dismiss()
        } catch {
            reload()
            errorDialog = LithicDialogModel(
                title: "Could not add “\(track.title)”",
                message: "The playlist “\(created.title)” was created, but the song could not be added. \(error.localizedDescription)",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            )
        }
    }

    @MainActor
    private func createAndAddOnYouTube(_ title: String) {
        guard let editor = youtubeEditor else {
            errorDialog = LithicDialogModel(
                title: "Could not create the playlist",
                message: "YouTube Music is not available on this iPhone.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            )
            return
        }
        let trackID = track.id
        let trackTitle = track.title
        Task { @MainActor in
            let playlistID: String
            do {
                playlistID = try await editor.createPlaylist(title: title)
            } catch {
                if error is CancellationError { return }
                errorDialog = LithicDialogModel(
                    title: "Could not create the playlist",
                    message: ProviderActionCopy.message(for: error, provider: .youtube),
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                )
                return
            }
            do {
                try await editor.addToPlaylist(playlistID: playlistID, trackID: trackID)
                guard !Task.isCancelled else { return }
                onAdded(title)
                dismiss()
            } catch {
                if error is CancellationError { return }
                reloadYouTube()
                errorDialog = LithicDialogModel(
                    title: "Could not add “\(trackTitle)”",
                    message: "The playlist “\(title)” was created, but the song could not be added. \(ProviderActionCopy.message(for: error, provider: .youtube))",
                    actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                )
            }
        }
    }
}

// MARK: - Add to playlist parts

/// The picker's own top bar: a close chevron and the running line, over the
/// same paper fade Now Playing uses so the line stays readable while the page
/// scrolls under it.
private struct AddToPlaylistTopBar: View {
    let onClose: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onClose) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(LithicIconButtonStyle(tier: .quiet, side: 44, glyphSize: 17))
            .accessibilityLabel(Text("Close add to playlist"))

            LithicText(
                "Ryotunes / Add to playlist",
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

/// One playlist in the picker: ordinal in mono, the playlist glyph, the title
/// over its track count or provider line, and a quiet plus at the far edge
/// saying what a tap does (a lapis working seal while an add is in flight).
/// Rows are 60 pt minimum with the whole width tappable, separated by vein
/// hairlines, like `LithicTrackRow`.
private struct AddToPlaylistRow: View {
    let title: String
    let subtitle: String
    let icon: String
    let index: Int
    let isLast: Bool
    let isBusy: Bool
    let onAdd: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onAdd) {
                HStack(spacing: 0) {
                    LithicText(String(format: "%02d", index + 1), role: .mono, color: theme.colors.fg3, tracking: 0.4)
                        .frame(width: 26, alignment: .leading)
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.colors.fg2)
                        .frame(width: 28, alignment: .leading)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        LithicText(title, role: .row, color: theme.colors.fg, lineLimit: 1)
                        LithicText(subtitle, role: .detail, color: theme.colors.fg2, lineLimit: 1)
                    }
                    Spacer(minLength: 8)
                    if isBusy {
                        WorkingSeal(size: 16, color: theme.colors.lapis)
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.colors.fg3)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, LithicMetrics.contentInsetCompact)
                .frame(minHeight: 60)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(LithicRowButtonStyle(cut: LithicCut.small))
            .disabled(isBusy)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(title), \(subtitle)"))
            .accessibilityValue(Text(isBusy ? "Adding" : ""))
            .accessibilityHint(Text("Adds this song to the playlist"))
            .accessibilityAddTraits(.isButton)

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }
}
