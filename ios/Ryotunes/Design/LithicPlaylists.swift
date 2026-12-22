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
/// its track count, and a "New playlist…" row that asks for a name and
/// creates the playlist with the song already in it. Tapping a playlist calls
/// `env.playlists.add(_:to:)` and reports the title through `onAdded`; the
/// caller raises the "Added to “Title”" placard once the cover dismisses.
/// Failures raise a Lithic dialog inside the cover.
struct LithicAddToPlaylistPicker: View {
    let track: Track
    let onAdded: (String) -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    @State private var playlists: [DevicePlaylist] = []
    @State private var hasLoaded = false
    @State private var prompt: LithicPromptModel?
    @State private var errorDialog: LithicDialogModel?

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
                        mark: hasLoaded && !playlists.isEmpty ? TimeFormat.count(playlists.count) : nil
                    )
                    .padding(.top, LithicMetrics.headerBottom)
                    if hasLoaded {
                        playlistsBody
                            .padding(.top, LithicMetrics.sectionTitleGap)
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
    private var playlistsBody: some View {
        if playlists.isEmpty {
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
                    ForEach(Array(playlists.enumerated()), id: \.element.id) { pair in
                        AddToPlaylistRow(
                            playlist: pair.element,
                            index: pair.offset,
                            isLast: pair.offset == playlists.count - 1
                        ) {
                            add(to: pair.element)
                        }
                    }
                }
            }
        }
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

    // MARK: Actions

    @MainActor
    private func reload() {
        playlists = env.playlists.playlists()
        hasLoaded = true
    }

    @MainActor
    private func add(to playlist: DevicePlaylist) {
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
    private func presentNewPlaylistPrompt() {
        prompt = LithicPromptModel(
            title: "New playlist",
            message: "Name the playlist. “\(track.title)” is added to it.",
            placeholder: "Playlist title",
            confirmTitle: "Create and add",
            confirmKind: .gold,
            initialText: "",
            onConfirm: { title in createAndAdd(title) }
        )
    }

    @MainActor
    private func createAndAdd(_ title: String) {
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
/// over its track count, and a quiet plus at the far edge saying what a tap
/// does. Rows are 60 pt minimum with the whole width tappable, separated by
/// vein hairlines, like `LithicTrackRow`.
private struct AddToPlaylistRow: View {
    let playlist: DevicePlaylist
    let index: Int
    let isLast: Bool
    let onAdd: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onAdd) {
                HStack(spacing: 0) {
                    LithicText(String(format: "%02d", index + 1), role: .mono, color: theme.colors.fg3, tracking: 0.4)
                        .frame(width: 26, alignment: .leading)
                    Image(systemName: "music.note.list")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.colors.fg2)
                        .frame(width: 28, alignment: .leading)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        LithicText(playlist.title, role: .row, color: theme.colors.fg, lineLimit: 1)
                        LithicText(PlaylistCopy.trackCount(playlist.trackCount), role: .detail, color: theme.colors.fg2, lineLimit: 1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.colors.fg3)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, LithicMetrics.contentInsetCompact)
                .frame(minHeight: 60)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(LithicRowButtonStyle(cut: LithicCut.small))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(playlist.title), \(PlaylistCopy.trackCount(playlist.trackCount))"))
            .accessibilityHint(Text("Adds this song to the playlist"))
            .accessibilityAddTraits(.isButton)

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }
}
