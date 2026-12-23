import SwiftUI
import UIKit
import Foundation

// MARK: - Poster palette and finish

/// Fixed poster colours: a share card is its own print, so it keeps the dark
/// signature palette whatever the app's appearance is. The values come from
/// the Lithic dark table (`LithicColors.dark`) and the Go card's white ink.
private enum SharePosterPalette {
    static let ink = LithicRGB(hex: 0xFFF9F2).color
    static let deep = LithicRGB(hex: 0x14110F).color
    static let deepLift = LithicRGB(hex: 0x2A211C).color
    static let sel = LithicRGB(hex: 0xCE5E32).color
    static let lapis = LithicRGB(hex: 0x8AA2D6).color
    static let jade = LithicRGB(hex: 0x7AB8A0).color
    static let amber = LithicRGB(hex: 0xD8AD52).color
    static let accents: [Color] = [
        SharePosterPalette.sel,
        SharePosterPalette.lapis,
        SharePosterPalette.jade,
        SharePosterPalette.amber
    ]
}

/// The metal and ink a rarity earns on the Holo card (Go `finishOf`): stone,
/// silver, bronze, Ryoku gold, then a full-art obsidian card with a fine
/// gold line. Every finish stays dark enough for the white ink to read.
private struct ShareCardFinish {
    let rimA: Color
    let rimB: Color
    let accent: Color
    let edge: Color
    let line: Color?
    let fullArt: Bool

    static func forRarity(_ rarity: ShareCardRarity) -> ShareCardFinish {
        switch rarity {
        case .common:
            return ShareCardFinish(
                rimA: LithicRGB(hex: 0x2C2926).color,
                rimB: LithicRGB(hex: 0x746E67).color,
                accent: SharePosterPalette.ink.opacity(0.84),
                edge: SharePosterPalette.ink.opacity(0.16),
                line: nil,
                fullArt: false
            )
        case .rare:
            return ShareCardFinish(
                rimA: LithicRGB(hex: 0x8C8680).color,
                rimB: LithicRGB(hex: 0xE6E0D8).color,
                accent: LithicRGB(hex: 0xDCD4C8).color,
                edge: SharePosterPalette.ink.opacity(0.22),
                line: nil,
                fullArt: false
            )
        case .epic:
            return ShareCardFinish(
                rimA: LithicRGB(hex: 0x8F5230).color,
                rimB: LithicRGB(hex: 0xE8A06A).color,
                accent: LithicRGB(hex: 0xE8A06A).color,
                edge: SharePosterPalette.ink.opacity(0.22),
                line: nil,
                fullArt: false
            )
        case .legendary:
            return ShareCardFinish(
                rimA: LithicRGB(hex: 0xCE5E32).color,
                rimB: LithicRGB(hex: 0xF4B27E).color,
                accent: LithicRGB(hex: 0xF0A46A).color,
                edge: SharePosterPalette.ink.opacity(0.26),
                line: nil,
                fullArt: false
            )
        case .mythic:
            return ShareCardFinish(
                rimA: LithicRGB(hex: 0x15120F).color,
                rimB: LithicRGB(hex: 0x4A3B31).color,
                accent: LithicRGB(hex: 0xE8B98A).color,
                edge: LithicRGB(hex: 0xE8B98A).color.opacity(0.55),
                line: LithicRGB(hex: 0xE8B98A).color.opacity(0.75),
                fullArt: true
            )
        }
    }
}

// MARK: - Deterministic seed

/// The song's own seed: FNV-1a over the title and artists, like Go
/// `CardSong.seed`, so two songs never share a signature and one song always
/// draws the same one.
private enum ShareCardSeed {
    static func value(title: String, artists: String) -> Double {
        var hash: UInt32 = 2166136261
        for byte in "\(title)\u{0}\(artists)".utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16777619
        }
        return Double(hash % 10000) / 10000
    }

    /// The fallback ground accent, chosen from the Lithic minerals by the seed.
    static func accent(seed: Double) -> Color {
        let options = SharePosterPalette.accents
        let index = min(max(Int(seed * Double(options.count)), 0), options.count - 1)
        return options[index]
    }
}

// MARK: - Layout

/// One card's measurements. The canvas can be drawn at the export pixel size
/// or at any smaller size with the same aspect (the sheet's preview): every
/// measurement scales from the width, and the type follows the format's own
/// scale from Go `cardFormatSpecs` (story 1, post .86, square .76, wide .8).
private struct ShareCardLayout {
    let size: CGSize
    let format: ShareCardFormat
    let renderScale: CGFloat
    let typeScale: CGFloat
    let safeLeft: CGFloat
    let safeTop: CGFloat
    let safeRight: CGFloat
    let safeBottom: CGFloat

    init(size: CGSize, format: ShareCardFormat) {
        let pixel = format.pixelSize
        let renderScale = pixel.width > 0 ? size.width / pixel.width : 1
        let insets = format.safeInsets
        self.size = size
        self.format = format
        self.renderScale = renderScale
        self.typeScale = Self.formatTypeScale(format) * renderScale
        self.safeLeft = insets.left * renderScale
        self.safeTop = insets.top * renderScale
        self.safeRight = insets.right * renderScale
        self.safeBottom = insets.bottom * renderScale
    }

    var contentWidth: CGFloat {
        max(size.width - safeLeft - safeRight, 1)
    }

    var contentHeight: CGFloat {
        max(size.height - safeTop - safeBottom, 1)
    }

    private static func formatTypeScale(_ format: ShareCardFormat) -> CGFloat {
        switch format {
        case .story: return 1
        case .post: return 0.86
        case .square: return 0.76
        case .wide: return 0.8
        }
    }
}

// MARK: - Canvas

/// The share card poster. Draws one `ShareCardModel` at a fixed size: the
/// format's pixel size for export (`ImageRenderer`, scale 1) or a scaled
/// size of the same aspect for the sheet's preview. The ground is the cover
/// blurred and darkened (or a seeded gradient from the Lithic palette when
/// there is no cover), with grain over it like a print.
///
/// Holo card: a graded case whose rim wears the rarity's finish, the title
/// and artists at its head, the cover in a cut panel, the song's signature
/// bars lit up to the playing position between its clocks, the serial and
/// rarity line, and the brand row. The wide shape sets the panel beside the
/// words. Lyrics: the current lyric line huge with the next line smaller
/// over the cover-colour ground, then a foot with the cover, title, artists,
/// clocks and signature, and the brand row.
struct ShareCardCanvas: View {
    let model: ShareCardModel
    let artwork: UIImage?
    var size: CGSize?

    init(model: ShareCardModel, artwork: UIImage? = nil, size: CGSize? = nil) {
        self.model = model
        self.artwork = artwork
        self.size = size
    }

    private var canvasSize: CGSize {
        let base = model.format.pixelSize
        guard let size, size.width > 0, size.height > 0 else { return base }
        return size
    }

    private var seed: Double {
        ShareCardSeed.value(title: model.title, artists: model.artists)
    }

    var body: some View {
        let size = canvasSize
        let layout = ShareCardLayout(size: size, format: model.format)
        let finish = ShareCardFinish.forRarity(model.rarity)
        ZStack {
            ShareCardGround(
                artwork: artwork,
                size: size,
                seed: seed,
                accent: ShareCardSeed.accent(seed: seed)
            )
            Group {
                switch model.style {
                case .holo:
                    ShareCardHoloPoster(
                        model: model,
                        artwork: artwork,
                        layout: layout,
                        finish: finish,
                        seed: seed
                    )
                case .lyrics:
                    ShareCardLyricsPoster(
                        model: model,
                        artwork: artwork,
                        layout: layout,
                        finish: finish,
                        seed: seed
                    )
                }
            }
            .padding(
                EdgeInsets(
                    top: layout.safeTop,
                    leading: layout.safeLeft,
                    bottom: layout.safeBottom,
                    trailing: layout.safeRight
                )
            )
            ShareCardGrain(seed: seed)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Share card"))
        .accessibilityValue(Text(accessibilitySummary))
    }

    private var accessibilitySummary: String {
        "\(model.style.title), \(model.format.title), \(model.title) by \(model.artists), \(model.rarity.title)"
    }
}

// MARK: - Ground

/// The card's ground: the cover filled and blurred under a deep tint and a
/// vignette, or a gradient of the Lithic minerals when the cover could not
/// be loaded.
private struct ShareCardGround: View {
    let artwork: UIImage?
    let size: CGSize
    let seed: Double
    let accent: Color

    private var blurRadius: CGFloat {
        max(6, max(size.width, size.height) / 24)
    }

    private var minSide: CGFloat { min(size.width, size.height) }
    private var maxSide: CGFloat { max(size.width, size.height) }

    var body: some View {
        ZStack {
            SharePosterPalette.deep
            if let artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .blur(radius: blurRadius, opaque: true)
                LinearGradient(
                    stops: [
                        .init(color: SharePosterPalette.deep.opacity(0.46), location: 0),
                        .init(color: SharePosterPalette.deep.opacity(0.72), location: 0.55),
                        .init(color: SharePosterPalette.deep.opacity(0.94), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                RadialGradient(
                    colors: [Color.clear, SharePosterPalette.deep.opacity(0.78)],
                    center: .center,
                    startRadius: minSide * 0.2,
                    endRadius: maxSide * 0.76
                )
            } else {
                LinearGradient(
                    colors: [SharePosterPalette.deepLift, SharePosterPalette.deep],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [accent.opacity(0.55), Color.clear],
                    center: UnitPoint(x: CGFloat(0.2 + 0.22 * seed), y: CGFloat(0.14 + 0.08 * seed)),
                    startRadius: 0,
                    endRadius: maxSide * 0.72
                )
                RadialGradient(
                    colors: [SharePosterPalette.lapis.opacity(0.36), Color.clear],
                    center: UnitPoint(x: 0.86, y: 0.72),
                    startRadius: 0,
                    endRadius: maxSide * 0.68
                )
                RadialGradient(
                    colors: [SharePosterPalette.jade.opacity(0.22), Color.clear],
                    center: UnitPoint(x: 0.14, y: 0.9),
                    startRadius: 0,
                    endRadius: maxSide * 0.55
                )
                RadialGradient(
                    colors: [Color.clear, Color.black.opacity(0.55)],
                    center: .center,
                    startRadius: minSide * 0.22,
                    endRadius: maxSide * 0.74
                )
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

/// Light and dark specks tiled over the card so the gradients read as print
/// and never band (Go `cardGrain`, seeded per song).
private struct ShareCardGrain: View {
    let seed: Double

    var body: some View {
        Canvas { context, size in
            guard size.width > 1, size.height > 1 else { return }
            var state: UInt32 = 2463534242 &+ UInt32(truncatingIfNeeded: Int(seed * 10_000))
            let count = min(max(Int((size.width * size.height) / 2000), 12), 1400)
            let speck = max(size.width / 1000, 0.5)
            for _ in 0..<count {
                state = state &* 1664525 &+ 1013904223
                let x = CGFloat((state >> 8) & 0xFFFF) / 65535
                state = state &* 1664525 &+ 1013904223
                let y = CGFloat((state >> 8) & 0xFFFF) / 65535
                state = state &* 1664525 &+ 1013904223
                let v = (state >> 24) & 0xFF
                let light = (v & 1) == 0
                let alpha = CGFloat(v % 22) / 255 * 0.5
                let color = light ? Color.white.opacity(alpha) : Color.black.opacity(alpha)
                context.fill(
                    Path(CGRect(x: x * size.width, y: y * size.height, width: speck, height: speck)),
                    with: .color(color)
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Holo card

private struct ShareCardHoloPoster: View {
    let model: ShareCardModel
    let artwork: UIImage?
    let layout: ShareCardLayout
    let finish: ShareCardFinish
    let seed: Double

    private var isWide: Bool { model.format == .wide }
    private var cardWidth: CGFloat { layout.contentWidth }
    private var cardHeight: CGFloat { layout.contentHeight }
    private var base: CGFloat { min(cardWidth, cardHeight) }
    private var rim: CGFloat { base * 0.03 }
    private var pad: CGFloat { base * 0.055 }
    private var corner: CGFloat { base * 0.06 }
    private var faceCorner: CGFloat { max(corner - rim * 0.55, base * 0.02) }
    private var innerHeight: CGFloat { max(cardHeight - 2 * (rim + pad), 1) }
    private var typeScale: CGFloat { layout.typeScale }

    private var titleSize: CGFloat { 104 * typeScale }
    private var artistSize: CGFloat { 44 * typeScale }
    private var signatureHeight: CGFloat { 62 * typeScale }
    private var clockSize: CGFloat { 25 * typeScale }
    private var serialSize: CGFloat { 27 * typeScale }
    private var brandSize: CGFloat { 33 * typeScale }
    private var siteSize: CGFloat { 22 * typeScale }
    private var markSize: CGFloat { 36 * typeScale }

    var body: some View {
        ZStack {
            CutRect(cut: corner)
                .fill(
                    LinearGradient(
                        colors: [finish.rimA, finish.rimB, finish.rimA],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            face
                .clipShape(CutRect(cut: faceCorner))
                .overlay {
                    if let line = finish.line {
                        CutRect(cut: faceCorner)
                            .strokeBorder(line, lineWidth: max(1, base * 0.003))
                    }
                }
                .padding(rim)
        }
        .frame(width: cardWidth, height: cardHeight)
        .clipShape(CutRect(cut: corner))
        .overlay {
            CutRect(cut: corner)
                .strokeBorder(finish.edge, lineWidth: max(1, base * 0.0035))
        }
    }

    private var face: some View {
        ZStack {
            faceGround
            if isWide {
                HStack(alignment: .center, spacing: base * 0.055) {
                    artPanel(side: innerHeight)
                    infoColumn
                }
                .padding(pad)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    heading
                    GeometryReader { proxy in
                        let side = min(proxy.size.width, proxy.size.height)
                        if side > 1 {
                            artPanel(side: side)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, pad * 0.35)
                    footer
                }
                .padding(pad)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var faceGround: some View {
        GeometryReader { proxy in
            ZStack {
                if let artwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .blur(radius: finish.fullArt ? 0 : max(6, base * 0.075), opaque: true)
                        .opacity(finish.fullArt ? 1 : 0.42)
                    LinearGradient(
                        colors: [
                            SharePosterPalette.deep.opacity(finish.fullArt ? 0.58 : 0.80),
                            SharePosterPalette.deep.opacity(finish.fullArt ? 0.86 : 0.95)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    LinearGradient(
                        colors: [SharePosterPalette.deepLift, SharePosterPalette.deep],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    RadialGradient(
                        colors: [finish.accent.opacity(0.26), Color.clear],
                        center: .topTrailing,
                        startRadius: 0,
                        endRadius: max(proxy.size.width, proxy.size.height) * 0.8
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.title)
                .font(.system(size: titleSize, weight: .bold))
                .tracking(-titleSize * 0.012)
                .foregroundStyle(SharePosterPalette.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.68)
                .multilineTextAlignment(.leading)
            Text(model.artists)
                .font(.system(size: artistSize, weight: .medium))
                .foregroundStyle(SharePosterPalette.ink.opacity(0.82))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .padding(.top, 3 * typeScale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var infoColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading
            Spacer(minLength: 6 * typeScale)
            signatureRow
            serialText
                .padding(.top, 9 * typeScale)
            brandRow
                .padding(.top, 8 * typeScale)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            signatureRow
            serialText
                .padding(.top, 10 * typeScale)
            brandRow
                .padding(.top, 8 * typeScale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var serialText: some View {
        Text(serialLine)
            .font(.system(size: serialSize, weight: .regular, design: .monospaced))
            .tracking(1.2 * typeScale)
            .foregroundStyle(finish.accent)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private var serialLine: String {
        "No. " + String(format: "%04d", min(max(model.serial, 0), 9999)) + " · " + model.rarity.title
    }

    private var signatureRow: some View {
        ShareCardSignatureRow(
            model: model,
            seed: seed,
            height: signatureHeight,
            lit: finish.accent,
            dim: SharePosterPalette.ink.opacity(0.24),
            clockSize: clockSize,
            spacing: 10 * typeScale
        )
    }

    private var brandRow: some View {
        ShareCardBrandRow(
            brandName: model.brandName,
            site: model.site,
            accent: finish.accent,
            markSize: markSize,
            nameSize: brandSize,
            siteSize: siteSize,
            spacing: 9 * typeScale
        )
    }

    private func artPanel(side: CGFloat) -> some View {
        ShareCardArtPanel(
            artwork: artwork,
            side: side,
            cut: side * 0.055,
            stroke: finish.rimB.opacity(0.55),
            accent: ShareCardSeed.accent(seed: seed),
            seed: seed
        )
    }
}

// MARK: - Lyrics card

private struct ShareCardLyricsPoster: View {
    let model: ShareCardModel
    let artwork: UIImage?
    let layout: ShareCardLayout
    let finish: ShareCardFinish
    let seed: Double

    private var typeScale: CGFloat { layout.typeScale }
    private var renderScale: CGFloat { layout.renderScale }
    private var mainSize: CGFloat { lyricMainBase * renderScale }
    private var nextSize: CGFloat { lyricNextBase * renderScale }
    private var tileSide: CGFloat { 112 * typeScale }
    private var footTitleSize: CGFloat { 40 * typeScale }
    private var footArtistSize: CGFloat { 27 * typeScale }
    private var signatureHeight: CGFloat { 52 * typeScale }
    private var clockSize: CGFloat { 23 * typeScale }
    private var brandSize: CGFloat { 32 * typeScale }
    private var siteSize: CGFloat { 22 * typeScale }
    private var markSize: CGFloat { 34 * typeScale }

    private var lyricMainBase: CGFloat {
        switch model.format {
        case .story: return 128
        case .post: return 108
        case .square: return 92
        case .wide: return 76
        }
    }

    private var lyricNextBase: CGFloat {
        switch model.format {
        case .story: return 54
        case .post: return 46
        case .square: return 40
        case .wide: return 34
        }
    }

    private var mainLineLimit: Int {
        switch model.format {
        case .story, .post: return 5
        case .square: return 4
        case .wide: return 3
        }
    }

    private var nextLineLimit: Int {
        model.format == .wide ? 2 : 3
    }

    private var mainLyric: String {
        let line = model.lyricLine?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return line.isEmpty ? model.title : line
    }

    private var nextLyric: String? {
        let line = model.lyricNextLine?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return line.isEmpty ? nil : line
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            lyricBlock
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            foot
            ShareCardBrandRow(
                brandName: model.brandName,
                site: model.site,
                accent: finish.accent,
                markSize: markSize,
                nameSize: brandSize,
                siteSize: siteSize,
                spacing: 9 * typeScale
            )
            .padding(.top, 14 * typeScale)
        }
        .frame(width: layout.contentWidth, height: layout.contentHeight, alignment: .topLeading)
    }

    private var lyricBlock: some View {
        let bladeWidth = max(6 * typeScale, 2)
        let bladeGap = 24 * typeScale
        return VStack(alignment: .leading, spacing: 18 * typeScale) {
            Text(mainLyric)
                .font(.system(size: mainSize, weight: .bold))
                .tracking(-mainSize * 0.018)
                .foregroundStyle(SharePosterPalette.ink)
                .lineLimit(mainLineLimit)
                .minimumScaleFactor(0.42)
                .multilineTextAlignment(.leading)
            if let nextLyric {
                Text(nextLyric)
                    .font(.system(size: nextSize, weight: .medium))
                    .tracking(-nextSize * 0.01)
                    .foregroundStyle(SharePosterPalette.ink.opacity(0.58))
                    .lineLimit(nextLineLimit)
                    .minimumScaleFactor(0.55)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.leading, bladeGap + bladeWidth)
        .overlay(alignment: .leading) {
            CutRect(cut: bladeWidth * 0.45)
                .fill(finish.accent)
                .frame(width: bladeWidth)
                .padding(.vertical, mainSize * 0.12)
        }
    }

    private var foot: some View {
        VStack(alignment: .leading, spacing: 14 * typeScale) {
            HStack(alignment: .center, spacing: 18 * typeScale) {
                ShareCardArtPanel(
                    artwork: artwork,
                    side: tileSide,
                    cut: tileSide * 0.075,
                    stroke: finish.rimB.opacity(0.55),
                    accent: ShareCardSeed.accent(seed: seed),
                    seed: seed
                )
                VStack(alignment: .leading, spacing: 2 * typeScale) {
                    Text(model.title)
                        .font(.system(size: footTitleSize, weight: .bold))
                        .tracking(-footTitleSize * 0.012)
                        .foregroundStyle(SharePosterPalette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.62)
                    Text(model.artists)
                        .font(.system(size: footArtistSize, weight: .medium))
                        .foregroundStyle(SharePosterPalette.ink.opacity(0.78))
                        .lineLimit(1)
                        .minimumScaleFactor(0.68)
                }
                Spacer(minLength: 0)
            }
            ShareCardSignatureRow(
                model: model,
                seed: seed,
                height: signatureHeight,
                lit: finish.accent,
                dim: SharePosterPalette.ink.opacity(0.24),
                clockSize: clockSize,
                spacing: 10 * typeScale
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Art panel

/// The cover in a cut window, or a Lithic gradient with the hatch and a note
/// when there is no cover.
private struct ShareCardArtPanel: View {
    let artwork: UIImage?
    let side: CGFloat
    let cut: CGFloat
    let stroke: Color
    let accent: Color
    let seed: Double

    var body: some View {
        ZStack {
            if let artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipped()
                LinearGradient(
                    colors: [Color.white.opacity(0.10), Color.clear, Color.black.opacity(0.24)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            } else {
                LinearGradient(
                    colors: [
                        accent.opacity(0.92),
                        SharePosterPalette.deepLift,
                        SharePosterPalette.lapis.opacity(0.7)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                HatchPattern(
                    spacing: max(6, side * 0.035),
                    lineWidth: 1,
                    color: SharePosterPalette.ink.opacity(0.12)
                )
                Image(systemName: "music.note")
                    .font(.system(size: side * 0.24, weight: .regular))
                    .foregroundStyle(SharePosterPalette.ink.opacity(0.72))
            }
        }
        .frame(width: side, height: side)
        .clipShape(CutRect(cut: cut))
        .overlay {
            CutRect(cut: cut)
                .strokeBorder(stroke, lineWidth: max(1, side * 0.006))
        }
    }
}

// MARK: - Clocks and signature bars

/// The song's two clocks and its signature between them: bars of a shape
/// only this song has, lit up to the playing position, with a bright head at
/// the fraction (Go `drawCardSignature`). With no duration the clocks stay
/// out and the bars stand at a held fraction.
private struct ShareCardSignatureRow: View {
    let model: ShareCardModel
    let seed: Double
    let height: CGFloat
    let lit: Color
    let dim: Color
    let clockSize: CGFloat
    let spacing: CGFloat

    private var played: CGFloat {
        guard model.duration > 0 else { return 0.38 }
        return CGFloat(min(max(model.position / model.duration, 0), 1))
    }

    private var showsClocks: Bool {
        model.duration > 0
    }

    private var clockInk: Color {
        SharePosterPalette.ink.opacity(0.66)
    }

    var body: some View {
        HStack(spacing: spacing) {
            if showsClocks {
                clockText(TimeFormat.clock(min(max(model.position, 0), model.duration)))
            }
            ShareCardSignatureBars(seed: seed, played: played, barCount: 46, lit: lit, dim: dim)
                .frame(maxWidth: .infinity)
                .frame(height: height)
            if showsClocks {
                clockText(TimeFormat.clock(model.duration))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private func clockText(_ value: String) -> some View {
        Text(value)
            .font(.system(size: clockSize, weight: .regular, design: .monospaced))
            .foregroundStyle(clockInk)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct ShareCardSignatureBars: View {
    let seed: Double
    let played: CGFloat
    let barCount: Int
    let lit: Color
    let dim: Color

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let count = max(barCount, 4)
            let pitch = size.width / CGFloat(count)
            let barWidth = max(pitch * 0.55, 1)
            let mid = size.height / 2
            let clampedPlayed = min(max(played, 0), 1)
            for index in 0..<count {
                let fi = Double(index)
                let shape = abs(sin(fi * 1.7 + seed * 50) * sin(fi * 0.43 + seed * 13))
                let at = fi / Double(count)
                let music = ShareCardSignatureBars.level(at: at, seed: seed)
                let level = 0.10 + 0.90 * music * (0.55 + 0.45 * shape)
                let barHeight = max(CGFloat(level) * size.height, barWidth)
                let x = pitch * CGFloat(index)
                let rect = CGRect(x: x, y: mid - barHeight / 2, width: barWidth, height: barHeight)
                let path = Path(roundedRect: rect, cornerRadius: barWidth / 2)
                context.fill(path, with: .color(at <= Double(clampedPlayed) ? lit : dim))
            }
            let headX = size.width * clampedPlayed
            let dot = max(size.height * 0.10, 1)
            let outer = CGRect(x: headX - dot * 2.2, y: mid - dot * 2.2, width: dot * 4.4, height: dot * 4.4)
            context.fill(Path(ellipseIn: outer), with: .color(SharePosterPalette.ink.opacity(0.18)))
            let inner = CGRect(x: headX - dot, y: mid - dot, width: dot * 2, height: dot * 2)
            context.fill(Path(ellipseIn: inner), with: .color(SharePosterPalette.ink.opacity(0.92)))
        }
        .accessibilityHidden(true)
    }

    /// A deterministic band level, 0 to 1: a slow swell, a tall middle and
    /// the seed's own wave, so the signature reads as sound without a meter.
    static func level(at x: Double, seed: Double) -> Double {
        let edge = abs(2 * x - 1)
        let wave1 = 0.5 + 0.5 * sin(x * 9 + seed * 21)
        let wave2 = 0.5 + 0.5 * sin(x * 23 + seed * 57)
        let value = 0.30 + 0.44 * (1 - edge * 0.55) * (0.55 + 0.45 * wave1) + 0.22 * wave2
        return min(max(value, 0.08), 1)
    }
}

// MARK: - Brand row

/// The brand row: the cut mark and "Ryotunes" at the start, the site in mono
/// at the end (Go `cardBrand`).
private struct ShareCardBrandRow: View {
    let brandName: String
    let site: String
    let accent: Color
    let markSize: CGFloat
    let nameSize: CGFloat
    let siteSize: CGFloat
    let spacing: CGFloat

    var body: some View {
        HStack(alignment: .center, spacing: spacing) {
            ShareCardBrandMark(size: markSize, accent: accent)
            Text(brandName)
                .font(.system(size: nameSize, weight: .bold))
                .tracking(-nameSize * 0.01)
                .foregroundStyle(SharePosterPalette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: spacing)
            Text(site)
                .font(.system(size: siteSize, weight: .regular, design: .monospaced))
                .foregroundStyle(SharePosterPalette.ink.opacity(0.62))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }
}

private struct ShareCardBrandMark: View {
    let size: CGFloat
    let accent: Color

    var body: some View {
        ZStack {
            CutRect(cut: size * 0.28)
                .fill(SharePosterPalette.ink)
            CutRect(cut: size * 0.09)
                .fill(accent)
                .frame(width: size * 0.44, height: size * 0.44)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
