import SwiftUI
import Foundation
import UIKit

// MARK: - Copy and formatting

/// Wording and display helpers shared by the Computer place.
enum RemoteCopy {
    /// The computer's name, or an honest stand-in before a name is known.
    static func computerName(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "your computer" : trimmed
    }

    static func clock(_ seconds: Double) -> String {
        TimeFormat.clock(seconds)
    }

    /// A thumbnail URL from a wire string, nil when empty or unreadable.
    static func thumbnailURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }
}

/// Pairing-code and port normalisation for the manual form.
enum RemoteCode {
    /// Keeps the unambiguous uppercase alphabet the computer shows and groups
    /// the first four characters: "abcd-efgh" -> "ABCD-EFGH".
    static func format(_ raw: String) -> String {
        let allowed = raw.uppercased().filter { char in
            (char >= "A" && char <= "Z") || (char >= "0" && char <= "9")
        }
        let cleaned = String(allowed.prefix(8))
        guard cleaned.count > 4 else { return cleaned }
        return "\(cleaned.prefix(4))-\(cleaned.dropFirst(4))"
    }

    static func digits(_ raw: String) -> String {
        String(raw.filter { $0 >= "0" && $0 <= "9" }.prefix(5))
    }
}

// MARK: - Browse mapping

/// Maps the computer's wire browse items onto the Lithic browse components
/// and the phone's remote routes.
enum RemoteBrowseMap {
    /// The kind tag and shelf behaviour a wire item wears on the phone.
    static func kind(_ item: RemoteBrowseItem) -> BrowseItemKind {
        switch item.browseKind {
        case .song, .video, .other: return .song
        case .album: return .album
        case .playlist, .mix: return .playlist
        case .artist: return .artist
        case .station: return .station
        }
    }

    static func browseItem(_ item: RemoteBrowseItem) -> BrowseItem {
        let subtitle: String?
        if let display = item.displaySubtitle {
            subtitle = display
        } else if !item.artistsList.isEmpty {
            subtitle = item.artistsList.joined(separator: ", ")
        } else {
            subtitle = nil
        }
        let thumbnail = item.artworkURL ?? RemoteCopy.thumbnailURL(item.thumbnail)
        return BrowseItem(
            id: item.id,
            kind: kind(item),
            title: item.displayTitle,
            subtitle: subtitle,
            thumbnailURL: thumbnail,
            provider: item.source
        )
    }

    /// A minimal wire track for a song card: enough for the computer to play
    /// it and to show its title, artists, cover and duration while resolving.
    static func track(from item: RemoteBrowseItem) -> RemoteTrack {
        let artists: String
        if !item.artistsList.isEmpty {
            artists = item.artistsList.joined(separator: ", ")
        } else {
            artists = item.subtitle ?? ""
        }
        return RemoteTrack(
            videoID: item.id,
            title: item.displayTitle,
            artists: artists,
            artistID: item.artistRuns?.first?.id,
            artistRuns: item.artistRuns,
            album: nil,
            albumID: nil,
            duration: item.duration,
            thumbnail: item.thumbnail,
            rating: item.rating,
            isVideo: item.isVideo,
            isUpload: item.isUpload,
            explicit: item.explicit,
            raw: .null
        )
    }

    /// The thumbnail string for `ArtworkView`: the parsed URL when there is
    /// one, otherwise the raw wire string.
    static func artworkString(_ url: URL?, raw: String? = nil) -> String? {
        if let url { return url.absoluteString }
        if let raw {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }
}

// MARK: - Route

/// A page pushed inside the Computer place's own stack. The fallback title
/// and cover travel with the route so the detail head shows before the
/// computer answers.
enum RemoteRoute: Hashable {
    case playlist(id: String, title: String, thumbnail: String?, isAlbum: Bool)
    case artist(id: String, title: String, thumbnail: String?)
}

// MARK: - Feedback

/// Shared notices and confirmations for the Computer place, drawn by
/// RootView's overlay centre.
@MainActor
enum RemoteFeedback {
    /// A failed play or queue action: the dialog names what did not finish and
    /// carries the computer's own message.
    static func presentFailure(
        _ overlays: LithicOverlayCenter,
        env: AppEnvironment,
        title: String,
        fallback: String
    ) {
        guard env.remote.isConnected else { return }
        overlays.present(LithicDialogModel(
            title: title,
            message: env.remote.lastError ?? fallback,
            actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
        ))
    }

    /// A small failure while connected (a transport or volume change): a
    /// placard with the computer's own message.
    static func placardFailure(_ overlays: LithicOverlayCenter, env: AppEnvironment, fallback: String) {
        guard env.remote.isConnected else { return }
        overlays.showPlacard(env.remote.lastError ?? fallback)
    }

    /// Confirms forgetting the saved pairing, then clears it and starts
    /// looking for computers again.
    static func confirmForget(_ env: AppEnvironment, overlays: LithicOverlayCenter) {
        let remote = env.remote
        let overlayCenter = overlays
        let rawName = (remote.computerName ?? remote.pairing?.name)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = RemoteCopy.computerName(rawName)
        let title = rawName.isEmpty ? "Forget this computer?" : "Forget \(name)?"
        overlayCenter.present(LithicDialogModel(
            title: title,
            message: "This iPhone forgets the saved pairing. You can pair again with a new code from the computer.",
            actions: [
                LithicDialogAction(title: "Cancel", kind: .quiet, action: {}),
                LithicDialogAction(title: "Forget", kind: .danger) {
                    remote.forget()
                    remote.startDiscovery()
                    LithicHaptics.select()
                }
            ]
        ))
    }
}

// MARK: - Shared playback actions

/// The remote play, queue and radio actions used by the browse shelves,
/// search results and detail pages. Each reports success or the computer's
/// own error through RootView's overlays.
@MainActor
enum RemoteActions {
    static func playQueue(
        env: AppEnvironment,
        overlays: LithicOverlayCenter,
        tracks: [RemoteTrack],
        startIndex: Int,
        sourceName: String?,
        failureTitle: String
    ) async {
        guard !tracks.isEmpty else { return }
        let ok = await env.remote.playQueue(tracks: tracks, startIndex: startIndex, sourceName: sourceName)
        if ok {
            LithicHaptics.tap()
        } else {
            RemoteFeedback.presentFailure(
                overlays,
                env: env,
                title: failureTitle,
                fallback: "The computer did not accept these songs."
            )
        }
    }

    static func play(
        env: AppEnvironment,
        overlays: LithicOverlayCenter,
        track: RemoteTrack,
        failureTitle: String
    ) async {
        let ok = await env.remote.play(track: track)
        if ok {
            LithicHaptics.tap()
        } else {
            RemoteFeedback.presentFailure(
                overlays,
                env: env,
                title: failureTitle,
                fallback: "The computer did not accept that song."
            )
        }
    }

    static func playNext(
        env: AppEnvironment,
        overlays: LithicOverlayCenter,
        track: RemoteTrack,
        computerName: String
    ) async {
        let ok = await env.remote.playNext(track)
        if ok {
            overlays.showPlacard("Playing next on \(computerName)")
        } else {
            RemoteFeedback.presentFailure(
                overlays,
                env: env,
                title: "Could not queue “\(track.displayTitle)”",
                fallback: "The computer did not accept that song."
            )
        }
    }

    static func addToQueue(
        env: AppEnvironment,
        overlays: LithicOverlayCenter,
        track: RemoteTrack,
        computerName: String
    ) async {
        let ok = await env.remote.addToQueue(track)
        if ok {
            overlays.showPlacard("Added to the queue on \(computerName)")
        } else {
            RemoteFeedback.presentFailure(
                overlays,
                env: env,
                title: "Could not add “\(track.displayTitle)”",
                fallback: "The computer did not accept that song."
            )
        }
    }

    static func startRadio(
        env: AppEnvironment,
        overlays: LithicOverlayCenter,
        track: RemoteTrack,
        computerName: String
    ) async {
        let ok = await env.remote.startRadio(track: track)
        if ok {
            overlays.showPlacard("Radio started on \(computerName)")
        } else {
            RemoteFeedback.presentFailure(
                overlays,
                env: env,
                title: "Could not start radio",
                fallback: "The computer did not start a radio."
            )
        }
    }

    static func playQueueEntry(
        env: AppEnvironment,
        overlays: LithicOverlayCenter,
        index: Int
    ) async {
        let ok = await env.remote.playQueueEntry(at: index)
        if ok {
            LithicHaptics.tap()
        } else {
            RemoteFeedback.presentFailure(
                overlays,
                env: env,
                title: "Could not play that song",
                fallback: "The computer did not accept that queue entry."
            )
        }
    }

    static func removeFromQueue(
        env: AppEnvironment,
        overlays: LithicOverlayCenter,
        index: Int
    ) async {
        let ok = await env.remote.removeFromQueue(at: index)
        if ok {
            overlays.showPlacard("Removed from the queue")
        } else {
            RemoteFeedback.presentFailure(
                overlays,
                env: env,
                title: "Could not remove that song",
                fallback: "The computer did not accept the change."
            )
        }
    }

    static func clearUpcoming(env: AppEnvironment, overlays: LithicOverlayCenter) async {
        let ok = await env.remote.clearUpcoming()
        if ok {
            overlays.showPlacard("Cleared queued songs")
        } else {
            RemoteFeedback.presentFailure(
                overlays,
                env: env,
                title: "Could not clear queued songs",
                fallback: "The computer did not answer."
            )
        }
    }
}

// MARK: - Text field

/// A Lithic-styled text field for the manual pairing form: a mono capital
/// label above the `field` plane cut 8 with an `edge` hairline that turns
/// `fg2` while focused (the search field's and prompt dialog's recipe).
struct RemoteTextField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var keyboardType: UIKeyboardType = .default
    var autocapitalization: TextInputAutocapitalization = .never
    var onSubmit: (() -> Void)? = nil

    @Environment(\.lithicTheme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LithicText(
                label,
                role: .monoSm,
                color: theme.colors.fg3,
                tracking: 1.2,
                uppercase: true,
                lineLimit: 1
            )
            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(theme.colors.fg3))
                .lithicType(.body)
                .foregroundStyle(theme.colors.fg)
                .focused($focused)
                .keyboardType(keyboardType)
                .textInputAutocapitalization(autocapitalization)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { onSubmit?() }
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
                .accessibilityLabel(Text(label))
        }
    }
}

// MARK: - Refresh button

/// The quiet refresh control in the connected page head: a 44 pt glyph that
/// wears the lapis working seal while `refreshSnapshot()` is in flight.
struct RemoteRefreshButton: View {
    let isRefreshing: Bool
    let action: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        Button(action: action) {
            if isRefreshing {
                WorkingSeal(size: 18, color: theme.colors.fg2)
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .buttonStyle(LithicIconButtonStyle(tier: .quiet, side: 44, glyphSize: 18))
        .disabled(isRefreshing)
        .accessibilityLabel(Text("Refresh"))
        .accessibilityValue(Text(isRefreshing ? "Refreshing" : ""))
        .accessibilityHint(Text("Asks the computer for its latest state"))
    }
}

// MARK: - Volume

/// The computer's volume: a speaker glyph, a 0 to 100 `LithicSlider` and a
/// tabular percentage. Drags update the thumb at once and send at most one
/// `setVolume` 120 ms after the last change, so scrubbing does not flood the
/// connection. Remote volume events keep the slider in step while idle.
struct RemoteVolumeSlider: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme

    @State private var value: Double = 100
    @State private var sendTask: Task<Void, Never>?
    @State private var generation = 0

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: speakerSymbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.colors.fg3)
                .frame(width: 22)
                .accessibilityHidden(true)
            LithicSlider(
                value: Binding(
                    get: { value },
                    set: { newValue in
                        value = newValue
                        scheduleSend(newValue)
                    }
                ),
                range: 0...100,
                label: "Computer volume",
                step: 5,
                valueText: { "\(Int($0.rounded())) percent" }
            )
            LithicText("\(Int(value.rounded()))%", role: .mono, color: theme.colors.fg3, tracking: 0.4)
                .frame(minWidth: 30, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .onAppear {
            value = Double(env.remote.volume)
        }
        .onChange(of: env.remote.volume) { _, newValue in
            if sendTask == nil, Int(value.rounded()) != newValue {
                value = Double(newValue)
            }
        }
        .onDisappear {
            sendTask?.cancel()
            sendTask = nil
        }
    }

    private var speakerSymbol: String {
        let level = Int(value.rounded())
        if level == 0 { return "speaker.slash.fill" }
        if level < 50 { return "speaker.wave.1.fill" }
        return "speaker.wave.2.fill"
    }

    @MainActor
    private func scheduleSend(_ newValue: Double) {
        let target = min(max(Int(newValue.rounded()), 0), 100)
        generation &+= 1
        let gen = generation
        sendTask?.cancel()
        sendTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, gen == generation else { return }
            let ok = await env.remote.setVolume(target)
            guard !Task.isCancelled, gen == generation else { return }
            sendTask = nil
            if !ok {
                RemoteFeedback.placardFailure(
                    overlays,
                    env: env,
                    fallback: "Could not change the computer volume."
                )
                value = Double(env.remote.volume)
            }
        }
    }
}

// MARK: - Remote track row

/// One remote track in a slab of rows, sharing `LithicTrackRow`'s
/// measurements: the ordinal (or moving bars for the track playing on the
/// computer), a 40 pt cover cut 6, the title over the artists, and the
/// duration in mono. Tapping plays the row's list from this position; a long
/// press offers Play, Play next, Add to queue and, when the caller passes it,
/// Start radio.
struct RemoteTrackRow: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    let track: RemoteTrack
    let index: Int
    let isLast: Bool
    let onPlay: () -> Void
    var onPlayNext: (() -> Void)? = nil
    var onAddToQueue: (() -> Void)? = nil
    var onStartRadio: (() -> Void)? = nil

    init(
        track: RemoteTrack,
        index: Int,
        isLast: Bool = true,
        onPlay: @escaping () -> Void,
        onPlayNext: (() -> Void)? = nil,
        onAddToQueue: (() -> Void)? = nil,
        onStartRadio: (() -> Void)? = nil
    ) {
        self.track = track
        self.index = index
        self.isLast = isLast
        self.onPlay = onPlay
        self.onPlayNext = onPlayNext
        self.onAddToQueue = onAddToQueue
        self.onStartRadio = onStartRadio
    }

    private var isCurrent: Bool {
        env.remote.nowPlaying?.videoID == track.videoID
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                onPlay()
            } label: {
                rowContent
            }
            .buttonStyle(LithicRowButtonStyle(selected: isCurrent, cut: LithicCut.small))
            .contextMenu {
                Button {
                    onPlay()
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                if let onPlayNext {
                    Button {
                        onPlayNext()
                    } label: {
                        Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
                    }
                }
                if let onAddToQueue {
                    Button {
                        onAddToQueue()
                    } label: {
                        Label("Add to queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                    }
                }
                if let onStartRadio {
                    Button {
                        onStartRadio()
                    } label: {
                        Label("Start radio", systemImage: "dot.radiowaves.left.and.right")
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(track.displayTitle), \(track.displayArtists), \(RemoteCopy.clock(track.durationSeconds))"))
            .accessibilityValue(Text(accessibilityState))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text("Plays this song on the computer"))

            if !isLast {
                LithicHairline(color: theme.colors.vein)
                    .padding(.horizontal, LithicMetrics.contentInsetCompact)
            }
        }
    }

    private var accessibilityState: String {
        guard isCurrent else { return "" }
        return env.remote.isPlaying ? "Now playing on the computer" : "Paused on the computer"
    }

    private var rowContent: some View {
        HStack(spacing: 0) {
            Group {
                if isCurrent {
                    NowPlayingBars(isPlaying: env.remote.isPlaying)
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
            .padding(.leading, LithicMetrics.sectionTitleGap)

            Spacer(minLength: 8)

            LithicText(RemoteCopy.clock(track.durationSeconds), role: .mono, color: theme.colors.fg3, tracking: 0.2)
        }
        .padding(.horizontal, LithicMetrics.contentInsetCompact)
        .frame(minHeight: 60)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
