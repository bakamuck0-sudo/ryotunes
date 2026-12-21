import SwiftUI

// MARK: - Raw sRGB helpers

/// A plain sRGB colour used to derive roles the way the Lithic palette does:
/// contrast checks, the brand ink, the ink on a danger fill.
struct LithicRGB {
    var r: Double
    var g: Double
    var b: Double

    init(hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    var color: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }

    var luminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    func contrast(with other: LithicRGB) -> Double {
        let a = luminance
        let b = other.luminance
        let high = max(a, b)
        let low = min(a, b)
        return (high + 0.05) / (low + 0.05)
    }

    /// Hue in degrees, saturation and lightness in 0...1 (port of `brandRGBToHSL`).
    var hsl: (h: Double, s: Double, l: Double) {
        let maximum = max(r, g, b)
        let minimum = min(r, g, b)
        let lightness = (maximum + minimum) / 2
        guard maximum != minimum else { return (0, 0, lightness) }
        let delta = maximum - minimum
        let saturation = delta / (1 - abs(2 * lightness - 1))
        var hue: Double
        if maximum == r {
            hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
        } else if maximum == g {
            hue = (b - r) / delta + 2
        } else {
            hue = (r - g) / delta + 4
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        return (hue, saturation, lightness)
    }

    /// Port of `brandHSLToRGB`.
    static func fromHSL(h: Double, s: Double, l: Double) -> LithicRGB {
        let chroma = (1 - abs(2 * l - 1)) * s
        let x = chroma * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1))
        var r = 0.0
        var g = 0.0
        var b = 0.0
        switch Int(h / 60) % 6 {
        case 0: r = chroma; g = x
        case 1: r = x; g = chroma
        case 2: g = chroma; b = x
        case 3: g = x; b = chroma
        case 4: r = x; b = chroma
        default: r = chroma; b = x
        }
        let m = l - chroma / 2
        func channel(_ value: Double) -> Double {
            min(max(value + m, 0), 1)
        }
        return LithicRGB(r: channel(r), g: channel(g), b: channel(b))
    }

    /// Black or white, whichever reads better on the fill (`palette.InkOn`).
    static func inkOn(_ background: LithicRGB) -> LithicRGB {
        let black = LithicRGB(r: 0, g: 0, b: 0)
        let white = LithicRGB(r: 1, g: 1, b: 1)
        return background.contrast(with: black) >= background.contrast(with: white) ? black : white
    }
}

// MARK: - Colours

/// Every Lithic role for one mode, plus the washes and derived tones the
/// surfaces use. Names follow Lithic (`ground`, `fg2`, `sel`, `vein`...);
/// the short aliases (`background`, `ink`, `accent`, `hairline`...) are kept
/// for callers that think in jobs rather than roles.
struct LithicColors {
    let isDark: Bool

    // Planes
    let ground: Color
    let stone1: Color
    let stone2: Color
    let stone3: Color
    let stone4: Color
    let slab: Color
    let field: Color
    let vein: Color
    let edge: Color

    // Ink
    let fg: Color
    let fg2: Color
    let fg3: Color

    // Selection (accent) and action
    let sel: Color
    let onSel: Color
    let onSel2: Color
    let gold: Color
    let onGold: Color
    let goldInk: Color

    // Minerals: alive, becoming, needs you, failed
    let jade: Color
    let lapis: Color
    let amber: Color
    let jasper: Color
    let onDanger: Color

    // Scrim and washes
    let scrim: Color
    let container: Color
    let containerInk: Color
    let lineWash: Color
    let guideWash: Color
    let guideLitWash: Color
    let hoverWash: Color
    let pressWash: Color
    let selectWash: Color

    // Job aliases
    var background: Color { ground }
    var panel: Color { stone1 }
    var surface: Color { slab }
    var raised: Color { stone4 }
    var ink: Color { fg }
    var muted: Color { fg2 }
    var faint: Color { fg3 }
    var accent: Color { sel }
    var onAccent: Color { onSel }
    var hairline: Color { vein }
    var success: Color { jade }
    var danger: Color { jasper }

    // MARK: Provider brand identity

    /// The provider's identity fill (`look/brand.go`). Local files and radio
    /// fall back to the lapis mineral.
    func providerFill(_ provider: ProviderID) -> Color {
        let hex = Self.providerHex(provider, fallback: isDark ? 0x8AA2D6 : 0x3D5F99)
        return LithicRGB(hex: hex).color
    }

    /// The provider's identity ink re-toned until it reads at 4.5:1 on the
    /// paper (`look.BrandInk`): unchanged when it already passes, otherwise its
    /// lightness moves toward white in dark mode or black in light mode.
    func providerInk(_ provider: ProviderID) -> Color {
        let fill = LithicRGB(hex: Self.providerHex(provider, fallback: isDark ? 0x8AA2D6 : 0x3D5F99))
        let paper = LithicRGB(hex: isDark ? 0x000000 : 0xE8E6E4)
        return Self.inkForBrand(fill, on: paper, dark: isDark).color
    }

    private static func providerHex(_ provider: ProviderID, fallback: UInt32) -> UInt32 {
        switch provider {
        case .youtube: return 0xFF2D2D
        case .spotify: return 0x1DB954
        case .soundcloud: return 0xFF5500
        case .tidal: return 0x4FC3DC
        case .local, .radio: return fallback
        }
    }

    private static func inkForBrand(_ fill: LithicRGB, on paper: LithicRGB, dark: Bool) -> LithicRGB {
        if fill.contrast(with: paper) >= 4.5 { return fill }
        let hsl = fill.hsl
        let toward = dark ? 1.0 : 0.0
        var best = fill
        for step in 1...100 {
            let fraction = Double(step) / 100
            let candidate = LithicRGB.fromHSL(h: hsl.h, s: hsl.s, l: hsl.l + (toward - hsl.l) * fraction)
            best = candidate
            if candidate.contrast(with: paper) >= 4.5 { return candidate }
        }
        return best
    }
}

// MARK: - Signature palette

/// The raw values of one mode. Dark and light are the `signature` tables of
/// `tokens.json` (Ryoku's own colours: black paper with bone ink in dark, warm
/// grey paper in light, the sun orange #ce5e32 as both selection and action).
private struct PaletteHex {
    let isDark: Bool
    let ground: UInt32
    let stone1: UInt32
    let stone2: UInt32
    let stone3: UInt32
    let stone4: UInt32
    let slab: UInt32
    let field: UInt32
    let vein: UInt32
    let edge: UInt32
    let fg: UInt32
    let fg2: UInt32
    let fg3: UInt32
    let sel: UInt32
    let onSel: UInt32
    let onSel2: UInt32
    let gold: UInt32
    let onGold: UInt32
    let goldInk: UInt32
    let jade: UInt32
    let lapis: UInt32
    let amber: UInt32
    let jasper: UInt32
    let scrimHex: UInt32
    let scrimAlpha: Double
}

private extension LithicColors {
    static func build(_ h: PaletteHex) -> LithicColors {
        let dark = h.isDark
        let fgColor = LithicRGB(hex: h.fg).color
        let selColor = LithicRGB(hex: h.sel).color
        let scrimRGB = LithicRGB(hex: h.scrimHex)
        return LithicColors(
            isDark: dark,
            ground: LithicRGB(hex: h.ground).color,
            stone1: LithicRGB(hex: h.stone1).color,
            stone2: LithicRGB(hex: h.stone2).color,
            stone3: LithicRGB(hex: h.stone3).color,
            stone4: LithicRGB(hex: h.stone4).color,
            slab: LithicRGB(hex: h.slab).color,
            field: LithicRGB(hex: h.field).color,
            vein: LithicRGB(hex: h.vein).color,
            edge: LithicRGB(hex: h.edge).color,
            fg: fgColor,
            fg2: LithicRGB(hex: h.fg2).color,
            fg3: LithicRGB(hex: h.fg3).color,
            sel: selColor,
            onSel: LithicRGB(hex: h.onSel).color,
            onSel2: LithicRGB(hex: h.onSel2).color,
            gold: LithicRGB(hex: h.gold).color,
            onGold: LithicRGB(hex: h.onGold).color,
            goldInk: LithicRGB(hex: h.goldInk).color,
            jade: LithicRGB(hex: h.jade).color,
            lapis: LithicRGB(hex: h.lapis).color,
            amber: LithicRGB(hex: h.amber).color,
            jasper: LithicRGB(hex: h.jasper).color,
            onDanger: LithicRGB.inkOn(LithicRGB(hex: h.jasper)).color,
            scrim: Color(.sRGB, red: scrimRGB.r, green: scrimRGB.g, blue: scrimRGB.b, opacity: h.scrimAlpha),
            container: selColor.opacity(dark ? LithicAlpha.selectDark : LithicAlpha.selectLight),
            containerInk: fgColor,
            lineWash: fgColor.opacity(dark ? LithicAlpha.lineDark : LithicAlpha.lineLight),
            guideWash: fgColor.opacity(dark ? LithicAlpha.guideDark : LithicAlpha.guideLight),
            guideLitWash: fgColor.opacity(dark ? LithicAlpha.guideLitDark : LithicAlpha.guideLitLight),
            hoverWash: fgColor.opacity(dark ? LithicAlpha.hoverDark : LithicAlpha.hoverLight),
            pressWash: fgColor.opacity(dark ? LithicAlpha.pressDark : LithicAlpha.pressLight),
            selectWash: selColor.opacity(dark ? LithicAlpha.selectDark : LithicAlpha.selectLight)
        )
    }
}

extension LithicColors {
    /// tokens.json signature.dark.
    static let dark = LithicColors.build(PaletteHex(
        isDark: true,
        ground: 0x000000, stone1: 0x000000, stone2: 0x000000, stone3: 0x161514,
        stone4: 0x1B1918, slab: 0x000000, field: 0x23211F, vein: 0x46433F, edge: 0x66625E,
        fg: 0xCDC4BA, fg2: 0xB0A9A0, fg3: 0x958F87,
        sel: 0xCE5E32, onSel: 0x000000, onSel2: 0x1A100A,
        gold: 0xCE5E32, onGold: 0x000000, goldInk: 0xDC6A3E,
        jade: 0x7AB8A0, lapis: 0x8AA2D6, amber: 0xD8AD52, jasper: 0xEB596C,
        scrimHex: 0x000000, scrimAlpha: Double(0x9E) / 255.0
    ))

    /// tokens.json signature.light.
    static let light = LithicColors.build(PaletteHex(
        isDark: false,
        ground: 0xE8E6E4, stone1: 0xE8E6E4, stone2: 0xE8E6E4, stone3: 0xF0EEEC,
        stone4: 0xFBF9F7, slab: 0xE8E6E4, field: 0xF6F4F2, vein: 0xCAC7C3, edge: 0xBCB9B5,
        fg: 0x1E1A15, fg2: 0x56504A, fg3: 0x6B655F,
        sel: 0xCE5E32, onSel: 0x000000, onSel2: 0x1A100A,
        gold: 0xCE5E32, onGold: 0x000000, goldInk: 0xB04313,
        jade: 0x25715C, lapis: 0x3D5F99, amber: 0x855D00, jasper: 0xBA334A,
        scrimHex: 0x000000, scrimAlpha: Double(0x73) / 255.0
    ))
}

// MARK: - Theme

/// The resolved Lithic theme for one colour scheme: the colours of every role
/// plus the token namespaces. Injected with `.environment(\.lithicTheme, ...)`.
struct LithicTheme {
    let colorScheme: ColorScheme
    let colors: LithicColors

    var isDark: Bool { colors.isDark }
    var cut: LithicCut.Type { LithicCut.self }
    var space: LithicSpace.Type { LithicSpace.self }
    var metrics: LithicMetrics.Type { LithicMetrics.self }
    var motion: LithicMotion.Type { LithicMotion.self }

    /// Light or dark from the system appearance. High contrast is not read
    /// here: the standard ladders are used in both modes.
    static func system(_ colorScheme: ColorScheme) -> LithicTheme {
        let resolved: ColorScheme = colorScheme == .dark ? .dark : .light
        return LithicTheme(colorScheme: resolved, colors: resolved == .dark ? .dark : .light)
    }
}

private struct LithicThemeKey: EnvironmentKey {
    static let defaultValue: LithicTheme = LithicTheme.system(.dark)
}

extension EnvironmentValues {
    /// The active Lithic theme. RootView sets it from the system colour scheme;
    /// components read it with `@Environment(\.lithicTheme)`.
    var lithicTheme: LithicTheme {
        get { self[LithicThemeKey.self] }
        set { self[LithicThemeKey.self] = newValue }
    }
}
