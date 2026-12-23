import SwiftUI
import UIKit
import Foundation

/// The share-card cover, presented full screen from `RootView` when any
/// screen calls `env.shareCards.present(track)`. It shows the poster as it
/// will be saved (scaled to fit, keeping the format's aspect), the look chips
/// (Holo card / Lyrics) and shape chips (Story / Post / Square / Wide with
/// the apps each fits), then two actions: "Share" renders the poster at the
/// format's exact pixel size with `ImageRenderer`, writes the PNG to a temp
/// file and opens the system share sheet (Save Image, Copy, send), while
/// "Copy image" puts the same PNG on the clipboard.
///
/// The model is rebuilt whenever the look, shape, lyrics or playing position
/// change; a new track resets the choices, picks a fresh serial, reads the
/// last 30 days of plays for the rarity, and loads the cover before any
/// render so `ImageRenderer` captures it. Rendering failures are reported in
/// a Lithic dialog and logged under the `share` source; a copied card raises
/// a placard. With motion reduced the preview stands still.
struct ShareCardSheet: View {
    let request: ShareCardRequest

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var style: ShareCardStyle = .holo
    @State private var format: ShareCardFormat = .story
    @State private var serial: Int = Int.random(in: 1...9999)
    @State private var plays30d: Int = 0
    @State private var lyrics: Lyrics?
    @State private var lyricsLoaded = false
    @State private var artwork: UIImage?
    @State private var artworkLoaded = false
    @State private var busy = false
    @State private var sharePayload: ShareActivityPayload?
    @State private var overlays = LithicOverlayCenter()
    @State private var sheen = false

    private var track: Track { request.track }

    /// Where the song is playing, when the card is for the current track;
    /// any other track starts at its beginning.
    private var livePosition: Double {
        env.playback.current?.id == track.id ? env.playback.position : 0
    }

    /// Rebuilt from the choices and live inputs on every change.
    private var model: ShareCardModel {
        ShareCardBuilder.build(
            track: track,
            position: livePosition,
            style: style,
            format: format,
            lyrics: lyrics,
            plays30d: plays30d,
            serial: serial
        )
    }

    private var lyricsTaskKey: String {
        "\(request.id.uuidString)|\(style.rawValue)"
    }

    var body: some View {
        ZStack(alignment: .top) {
            theme.colors.ground
                .ignoresSafeArea()
            RegistrationSheet()
                .ignoresSafeArea()

            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        previewBlock(
                            availableWidth: proxy.size.width - 2 * LithicMetrics.pageInset,
                            availableHeight: proxy.size.height
                        )
                        .padding(.top, 8)

                        LithicSectionHead(title: "Look", mark: "01 / 02")
                            .padding(.top, LithicMetrics.headerBottom)
                        styleChips
                            .padding(.top, LithicMetrics.sectionTitleGap)

                        LithicSectionHead(title: "Shape", mark: "02 / 02")
                            .padding(.top, LithicMetrics.sectionBelow)
                        formatChips
                            .padding(.top, LithicMetrics.sectionTitleGap)
                        LithicText(format.hint, role: .detail, color: theme.colors.fg3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 6)
                            .accessibilityLabel(Text("\(format.title) fits \(format.hint)"))

                        actionRow
                            .padding(.top, LithicMetrics.sectionBelow)
                    }
                    .padding(.horizontal, LithicMetrics.pageInset)
                    .padding(.bottom, LithicMetrics.pageInset)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    ShareCardTopBar(onClose: { close() })
                }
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
        .task(id: request.id) {
            await prepare()
        }
        .task(id: lyricsTaskKey) {
            await loadLyricsIfNeeded()
        }
        .sheet(item: $sharePayload) { payload in
            ShareActivityView(items: [payload.url])
                .ignoresSafeArea()
        }
    }

    // MARK: - Preview

    @ViewBuilder
    private func previewBlock(availableWidth: CGFloat, availableHeight: CGFloat) -> some View {
        let pixel = format.pixelSize
        let maxWidth = max(min(availableWidth, 360), 120)
        let maxHeight = max(min(availableHeight * 0.48, 460), 160)
        let fit = min(maxWidth / pixel.width, maxHeight / pixel.height)
        let shown = CGSize(width: pixel.width * fit, height: pixel.height * fit)
        let currentModel = model
        ZStack {
            ShareCardCanvas(model: currentModel, artwork: artwork, size: shown)
            if !reduceMotion {
                sheenOverlay
            }
            if busy {
                busyOverlay
            }
        }
        .frame(width: shown.width, height: shown.height)
        .clipShape(CutRect(cut: LithicCut.mid))
        .overlay {
            CutRect(cut: LithicCut.mid)
                .strokeBorder(theme.colors.vein, lineWidth: LithicMetrics.hairline)
        }
        .lithicPlateTicks(color: theme.colors.edge)
        .padding(LithicMetrics.plateTickOffset)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Share card preview"))
        .accessibilityValue(
            Text("\(currentModel.style.title), \(currentModel.format.title), \(currentModel.title) by \(currentModel.artists)")
        )
    }

    /// A slow band of light crossing the preview, never part of the saved
    /// PNG. Hidden and held still when motion is reduced.
    private var sheenOverlay: some View {
        GeometryReader { proxy in
            LinearGradient(
                colors: [Color.clear, Color.white.opacity(0.16), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .frame(width: proxy.size.width * 0.45, height: proxy.size.height * 1.5)
            .rotationEffect(.degrees(18))
            .offset(
                x: sheen ? proxy.size.width * 1.35 : -proxy.size.width * 0.75,
                y: -proxy.size.height * 0.22
            )
        }
        .allowsHitTesting(false)
        .onAppear { startSheen() }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                sheen = false
            } else {
                startSheen()
            }
        }
    }

    private var busyOverlay: some View {
        ZStack {
            theme.colors.ground.opacity(0.72)
            VStack(spacing: 8) {
                WorkingSeal(size: 26, color: theme.colors.fg)
                LithicText("Drawing the card", role: .detail, color: theme.colors.fg2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Drawing the card"))
    }

    // MARK: - Choices

    private var styleChips: some View {
        HStack(spacing: LithicMetrics.chipGap) {
            ForEach(ShareCardStyle.allCases) { option in
                LithicChip(title: option.title, isOn: style == option) {
                    selectStyle(option)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var formatChips: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: LithicMetrics.chipGap) {
                ForEach(ShareCardFormat.allCases) { option in
                    formatChip(option)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: LithicMetrics.chipGap) {
                    formatChip(.story)
                    formatChip(.post)
                }
                HStack(spacing: LithicMetrics.chipGap) {
                    formatChip(.square)
                    formatChip(.wide)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ShareCardFormat.allCases) { option in
                    formatChip(option)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func formatChip(_ option: ShareCardFormat) -> some View {
        LithicChip(title: option.title, isOn: format == option) {
            selectFormat(option)
        }
    }

    // MARK: - Actions

    private var actionRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                shareButton
                copyButton
            }
            VStack(alignment: .leading, spacing: 4) {
                shareButton
                copyButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var shareButton: some View {
        LithicPlaqueButton(
            title: "Share",
            systemImage: "square.and.arrow.up",
            tier: .gold,
            size: .regular,
            busy: busy,
            isEnabled: !busy,
            action: { share() }
        )
        .accessibilityHint(Text("Opens the share sheet with the card as a PNG image"))
    }

    private var copyButton: some View {
        LithicPlaqueButton(
            title: "Copy image",
            systemImage: "square.on.square",
            tier: .quiet,
            size: .regular,
            isEnabled: !busy,
            action: { copyImage() }
        )
        .accessibilityHint(Text("Copies the card to the clipboard as an image"))
    }

    @MainActor
    private func selectStyle(_ option: ShareCardStyle) {
        guard style != option else { return }
        style = option
        LithicHaptics.select()
    }

    @MainActor
    private func selectFormat(_ option: ShareCardFormat) {
        guard format != option else { return }
        format = option
        LithicHaptics.select()
    }

    @MainActor
    private func close() {
        env.shareCards.dismiss()
        dismiss()
    }

    @MainActor
    private func startSheen() {
        guard !reduceMotion else { return }
        sheen = false
        withAnimation(.easeInOut(duration: 2.8).repeatForever(autoreverses: false)) {
            sheen = true
        }
    }

    // MARK: - Loading

    @MainActor
    private func prepare() async {
        style = .holo
        format = .story
        serial = Int.random(in: 1...9999)
        plays30d = env.history.playCount(
            trackID: track.id,
            since: Date().addingTimeInterval(-30 * 86_400)
        )
        lyrics = nil
        lyricsLoaded = false
        artwork = nil
        artworkLoaded = false
        let loaded = await loadArtworkImage(for: track)
        guard !Task.isCancelled else { return }
        artwork = loaded
        artworkLoaded = true
    }

    @MainActor
    private func loadLyricsIfNeeded() async {
        guard style == .lyrics, !lyricsLoaded else { return }
        let loaded = await env.lyrics.lyrics(for: track)
        guard !Task.isCancelled, style == .lyrics, !lyricsLoaded else { return }
        lyrics = loaded
        lyricsLoaded = true
    }

    /// Reads the cover through the shared `ArtworkCache` (disk files and
    /// URLSession with the URL cache); nil on any failure, which the canvas
    /// answers with its Lithic gradient ground.
    @MainActor
    private func loadArtworkImage(for track: Track) async -> UIImage? {
        guard let source = ArtworkSource.resolve(track.thumbnailURL) else { return nil }
        let key = source.cacheKey
        if let cached = ArtworkCache.cached(key) { return cached }
        let data = await ArtworkCache.fetchData(for: source)
        guard !Task.isCancelled else { return nil }
        guard let data, let image = UIImage(data: data) else { return nil }
        ArtworkCache.store(image, for: key)
        return image
    }

    @MainActor
    private func ensureArtwork() async -> UIImage? {
        if artworkLoaded { return artwork }
        let loaded = await loadArtworkImage(for: track)
        artwork = loaded
        artworkLoaded = true
        return loaded
    }

    // MARK: - Rendering and sharing

    /// Draws the poster at the format's exact pixel size: scale 1, proposed
    /// size = pixel size, opaque so the PNG has no transparent edge.
    @MainActor
    private func renderImage(model: ShareCardModel, artwork: UIImage?) -> UIImage? {
        let size = model.format.pixelSize
        let canvas = ShareCardCanvas(model: model, artwork: artwork, size: size)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 1
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        renderer.isOpaque = true
        return renderer.uiImage
    }

    @MainActor
    private func share() {
        guard !busy else { return }
        let snapshot = model
        busy = true
        Task { @MainActor in
            defer { busy = false }
            let image = await ensureArtwork()
            await Task.yield()
            guard let rendered = renderImage(model: snapshot, artwork: image) else {
                fail("Could not draw the card.")
                return
            }
            guard let data = rendered.pngData() else {
                fail("Could not make the PNG image.")
                return
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("ryotunes-card-\(snapshot.format.rawValue)-\(UUID().uuidString).png")
            do {
                try data.write(to: url, options: .atomic)
                sharePayload = ShareActivityPayload(url: url)
            } catch {
                fail(
                    "Could not prepare the card for sharing. \(error.localizedDescription)",
                    title: "Could not share the card"
                )
            }
        }
    }

    @MainActor
    private func copyImage() {
        guard !busy else { return }
        let snapshot = model
        busy = true
        Task { @MainActor in
            defer { busy = false }
            let image = await ensureArtwork()
            await Task.yield()
            guard let rendered = renderImage(model: snapshot, artwork: image) else {
                fail("Could not draw the card.")
                return
            }
            UIPasteboard.general.image = rendered
            LithicHaptics.select()
            overlays.showPlacard("Copied the card. Paste it into a chat or a post.")
        }
    }

    @MainActor
    private func fail(_ detail: String, title: String = "Could not make the card") {
        env.diag.error(source: "share", target: "card", detail)
        overlays.present(
            LithicDialogModel(
                title: title,
                message: "\(detail) Try again.",
                actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
            )
        )
    }
}

// MARK: - Top bar

/// The cover's own top bar: a close chevron and the running line "Ryotunes /
/// Share card" over the paper fade the other covers use.
private struct ShareCardTopBar: View {
    let onClose: () -> Void

    @Environment(\.lithicTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onClose) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(LithicIconButtonStyle(tier: .quiet, side: 44, glyphSize: 17))
            .accessibilityLabel(Text("Close share card"))

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText(
                    "Ryotunes / Share card",
                    role: .monoSm,
                    color: theme.colors.fg2,
                    tracking: 1.4,
                    uppercase: true,
                    lineLimit: 1
                )
                .minimumScaleFactor(0.8)
                LithicText("共有", role: .caption, color: theme.colors.fg3, tracking: 1, lineLimit: 1)
            }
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

// MARK: - System share sheet

private struct ShareActivityPayload: Identifiable {
    let id = UUID()
    let url: URL
}

/// Hosts `UIActivityViewController` for the rendered PNG file, so the sheet
/// offers Save Image, Copy, and every send target the iPhone has.
private struct ShareActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
