import SwiftUI

// MARK: - CutRect

/// The four corner cuts of a Lithic plane, in points, clockwise from top leading.
struct CutCorners: Equatable {
    var topLeading: CGFloat
    var topTrailing: CGFloat
    var bottomTrailing: CGFloat
    var bottomLeading: CGFloat

    init(topLeading: CGFloat = 0, topTrailing: CGFloat = 0, bottomTrailing: CGFloat = 0, bottomLeading: CGFloat = 0) {
        self.topLeading = topLeading
        self.topTrailing = topTrailing
        self.bottomTrailing = bottomTrailing
        self.bottomLeading = bottomLeading
    }

    init(all cut: CGFloat) {
        self.init(topLeading: cut, topTrailing: cut, bottomTrailing: cut, bottomLeading: cut)
    }
}

/// A rectangle with 45 degree chamfers on any corner: Lithic's `CutRect`.
///
/// `inset(by:)` keeps strokes and nested outlines concentric: the rectangle
/// shrinks by the inset and every cut shrinks by `inset * (2 - sqrt(2))`, the
/// rule Lithic uses for hairlines drawn inside an outline. `strokeBorder`
/// therefore draws an even hairline around a chamfer.
struct CutRect: InsettableShape {
    var corners: CutCorners
    var insetAmount: CGFloat

    init(corners: CutCorners, insetAmount: CGFloat = 0) {
        self.corners = corners
        self.insetAmount = insetAmount
    }

    init(cut: CGFloat) {
        self.init(corners: CutCorners(all: cut), insetAmount: 0)
    }

    init(topLeading: CGFloat, topTrailing: CGFloat, bottomTrailing: CGFloat, bottomLeading: CGFloat) {
        self.init(
            corners: CutCorners(
                topLeading: topLeading,
                topTrailing: topTrailing,
                bottomTrailing: bottomTrailing,
                bottomLeading: bottomLeading
            ),
            insetAmount: 0
        )
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard r.width > 0.5, r.height > 0.5 else { return Path() }

        let shrink = insetAmount * (2 - CGFloat(2).squareRoot())
        var tl = max(0, corners.topLeading - shrink)
        var tr = max(0, corners.topTrailing - shrink)
        var br = max(0, corners.bottomTrailing - shrink)
        var bl = max(0, corners.bottomLeading - shrink)

        // Clamp the cuts to the edges so a tiny plane never folds on itself.
        let limits: [CGFloat] = [
            r.width / max(tl + tr, 0.0001),
            r.width / max(bl + br, 0.0001),
            r.height / max(tl + bl, 0.0001),
            r.height / max(tr + br, 0.0001)
        ]
        let scale = min(1, limits.min() ?? 1)
        tl *= scale
        tr *= scale
        br *= scale
        bl *= scale

        var path = Path()
        path.move(to: CGPoint(x: r.minX + tl, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - tr, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + tr))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - br))
        path.addLine(to: CGPoint(x: r.maxX - br, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + bl, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY - bl))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + tl))
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> CutRect {
        var copy = self
        copy.insetAmount += amount
        return copy
    }
}

// MARK: - Hairline

/// The 1 pt vein rule that separates rows and closes sections.
struct LithicHairline: View {
    var color: Color

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: LithicMetrics.hairline)
            .accessibilityHidden(true)
    }
}

// MARK: - Hatch

/// 45 degree lines, the engraved field Lithic lays under charts and uses as
/// the quiet texture of an empty cover.
struct HatchPattern: View {
    var spacing: CGFloat = 6
    var lineWidth: CGFloat = 1
    var color: Color

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0, spacing > 0 else { return }
            var path = Path()
            var x = -size.height
            while x < size.width + size.height {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += spacing
            }
            context.stroke(path, with: .color(color), lineWidth: lineWidth)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Registration sheet

/// The registration sheet under every page (components/sheet/RegSheet.qml,
/// kit/regsheet.go): a faint 1 pt dot every 24 pt, a 7 pt plus on every fourth
/// crossing, and a 13 pt print-register cross 14 pt in from each corner.
struct RegistrationSheet: View {
    @Environment(\.lithicTheme) private var theme

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let dark = theme.colors.isDark
            let dotInk = theme.colors.fg.opacity(dark ? LithicAlpha.regDotDark : LithicAlpha.regDotLight)
            let plusInk = theme.colors.fg.opacity(dark ? LithicAlpha.regPlusDark : LithicAlpha.regPlusLight)
            let crossInk = theme.colors.fg.opacity(dark ? LithicAlpha.regCrossDark : LithicAlpha.regCrossLight)

            let cell = LithicMetrics.regCell
            let every = LithicMetrics.regEvery
            let columns = Int(size.width / cell) + 1
            let rows = Int(size.height / cell) + 1

            var dots = Path()
            var pluses = Path()
            for row in 0...rows {
                for column in 0...columns {
                    let x = CGFloat(column) * cell
                    let y = CGFloat(row) * cell
                    if column % every == 0 && row % every == 0 {
                        let arm = LithicMetrics.regPlusArm
                        pluses.move(to: CGPoint(x: x - arm, y: y))
                        pluses.addLine(to: CGPoint(x: x + arm, y: y))
                        pluses.move(to: CGPoint(x: x, y: y - arm))
                        pluses.addLine(to: CGPoint(x: x, y: y + arm))
                    } else {
                        dots.addRect(CGRect(x: x - 0.5, y: y - 0.5, width: 1, height: 1))
                    }
                }
            }
            context.fill(dots, with: .color(dotInk))
            context.stroke(pluses, with: .color(plusInk), lineWidth: 1)

            let margin = LithicMetrics.regMargin
            let arm = LithicMetrics.regCrossArm
            let centers = [
                CGPoint(x: margin, y: margin),
                CGPoint(x: size.width - margin, y: margin),
                CGPoint(x: margin, y: size.height - margin),
                CGPoint(x: size.width - margin, y: size.height - margin)
            ]
            var crosses = Path()
            for center in centers {
                crosses.move(to: CGPoint(x: center.x - arm, y: center.y))
                crosses.addLine(to: CGPoint(x: center.x + arm, y: center.y))
                crosses.move(to: CGPoint(x: center.x, y: center.y - arm))
                crosses.addLine(to: CGPoint(x: center.x, y: center.y + arm))
            }
            context.stroke(crosses, with: .color(crossInk), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Tick ruler

/// The masthead's tick ruler (kit/tickruler.go): a 1 pt vein tick every 8 pt,
/// every fifth 7 pt tall and the others 4, on a 1 pt baseline. The 24 x 3
/// accent marker rides it to show where the reader is, easing over 120 ms on
/// OutCubic.
struct TickRuler: View {
    var progress: CGFloat?
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var marker: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .bottomLeading) {
                Canvas { context, size in
                    guard size.width > 0, size.height > 0 else { return }
                    let pitch = LithicMetrics.rulerPitch
                    let count = max(Int(size.width / pitch), 0)

                    var baseline = Path()
                    baseline.move(to: CGPoint(x: 0, y: size.height - 0.5))
                    baseline.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
                    context.stroke(baseline, with: .color(theme.colors.vein), lineWidth: 1)

                    var ticks = Path()
                    for index in 0...count {
                        let x = CGFloat(index) * pitch + 0.5
                        let tall = index % LithicMetrics.rulerEvery == 0
                        let tickHeight = tall ? min(size.height, LithicMetrics.rulerTall) : LithicMetrics.rulerShort
                        ticks.move(to: CGPoint(x: x, y: size.height - tickHeight))
                        ticks.addLine(to: CGPoint(x: x, y: size.height - 1))
                    }
                    context.stroke(ticks, with: .color(theme.colors.vein), lineWidth: 1)
                }
                if progress != nil {
                    Rectangle()
                        .fill(theme.colors.sel)
                        .frame(width: LithicMetrics.rulerMarkerWidth, height: LithicMetrics.rulerMarkerHeight)
                        .offset(x: max(0, (width - LithicMetrics.rulerMarkerWidth) * marker))
                }
            }
            .onAppear {
                marker = clamped(progress ?? 0)
            }
            .onChange(of: progress) { _, newValue in
                let target = clamped(newValue ?? 0)
                if reduceMotion {
                    marker = target
                } else {
                    withAnimation(LithicMotion.quickAnimation) {
                        marker = target
                    }
                }
            }
        }
        .frame(height: LithicMetrics.rulerHeight)
        .accessibilityHidden(true)
    }

    private func clamped(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }
}

// MARK: - Blade

/// A bar with a cut leading edge: Lithic's blade, used for progress and meters.
struct BladeShape: Shape {
    /// 0...1 share of the available width.
    var fraction: CGFloat
    /// How far the 45 degree leading edge leans across the bar's height.
    var cut: CGFloat

    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        let f = min(max(fraction, 0), 1)
        let leading = rect.width * f
        guard leading > 0.5 else { return Path() }
        let c = min(cut, rect.height, rect.width)
        let topX = min(rect.maxX, leading + c / 2)
        let bottomX = max(rect.minX, topX - c)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: topX, y: rect.minY))
        path.addLine(to: CGPoint(x: bottomX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// A field track with a `sel` blade on it: the progress bar of the mini
/// player and the home card.
struct BladeBar: View {
    var fraction: CGFloat
    var height: CGFloat = LithicMetrics.bladeThickness
    var trackColor: Color
    var bladeColor: Color

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            ZStack(alignment: .leading) {
                CutRect(cut: min(height / 2, LithicCut.token))
                    .fill(trackColor)
                    .frame(width: width, height: height)
                BladeShape(fraction: fraction, cut: height)
                    .fill(bladeColor)
                    .frame(width: width, height: height)
            }
            .frame(width: width, height: proxy.size.height, alignment: .center)
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

// MARK: - Working seal

/// The waiting mark: a chamfered seal that turns while work with no honest
/// percentage runs, one loop every 1480 ms (tokens motion.seal). Reduced
/// motion holds the seal still.
struct WorkingSeal: View {
    var size: CGFloat = 16
    var color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        CutRect(cut: max(2, size * 0.2))
            .trim(from: 0, to: 0.72)
            .stroke(color, style: StrokeStyle(lineWidth: max(1.5, size * 0.12), lineCap: .butt))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(LithicMotion.sealAnimation.repeatForever(autoreverses: false)) {
                    spinning = true
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Now playing bars

/// Three blades that move only while a track is playing and motion is not
/// reduced; paused they stand at rest. Replaces the ordinal of the current
/// row in the library and queue.
struct NowPlayingBars: View {
    var isPlaying: Bool
    var tint: Color? = nil
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let restingHeights: [CGFloat] = [5, 11, 8]

    var body: some View {
        let active = isPlaying && !reduceMotion
        let color = tint ?? theme.colors.sel
        TimelineView(.animation(minimumInterval: 0.16, paused: !active)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(restingHeights.indices, id: \.self) { index in
                    CutRect(cut: 1)
                        .fill(color)
                        .frame(width: 3, height: height(index: index, time: time, active: active))
                }
            }
            .frame(width: 13, height: 13, alignment: .bottom)
        }
        .frame(width: 13, height: 13)
        .accessibilityHidden(true)
    }

    private func height(index: Int, time: Double, active: Bool) -> CGFloat {
        guard active else { return restingHeights[index] }
        let phase = time * (3.1 + Double(index) * 0.7) + Double(index) * 1.9
        let wave = sin(phase) * 0.5 + 0.5
        return 4 + CGFloat(wave) * 9
    }
}

// MARK: - Plate ticks

/// One L shaped corner tick of a Lithic plate.
struct TickCorner: Shape {
    enum Corner {
        case topLeading, topTrailing, bottomLeading, bottomTrailing
    }

    let corner: Corner

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch corner {
        case .topLeading:
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        case .topTrailing:
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        case .bottomLeading:
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        case .bottomTrailing:
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
        return path
    }
}

extension View {
    /// Registers the view like a Lithic plate: four 10 pt `edge` corner ticks
    /// set 6 pt outside its corners. Overlays only, so layout is untouched.
    func lithicPlateTicks(color: Color, length: CGFloat = LithicMetrics.plateTickLength, offset: CGFloat = LithicMetrics.plateTickOffset) -> some View {
        self
            .overlay(alignment: .topLeading) {
                TickCorner(corner: .topLeading)
                    .stroke(color, lineWidth: 1)
                    .frame(width: length, height: length)
                    .offset(x: -offset, y: -offset)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                TickCorner(corner: .topTrailing)
                    .stroke(color, lineWidth: 1)
                    .frame(width: length, height: length)
                    .offset(x: offset, y: -offset)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomLeading) {
                TickCorner(corner: .bottomLeading)
                    .stroke(color, lineWidth: 1)
                    .frame(width: length, height: length)
                    .offset(x: -offset, y: offset)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomTrailing) {
                TickCorner(corner: .bottomTrailing)
                    .stroke(color, lineWidth: 1)
                    .frame(width: length, height: length)
                    .offset(x: offset, y: offset)
                    .allowsHitTesting(false)
            }
    }
}
