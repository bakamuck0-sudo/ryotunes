import SwiftUI
import UIKit

/// A cubic-bezier curve from the Lithic tokens (x1, y1, x2, y2).
struct LithicCurve {
    let x1: Double
    let y1: Double
    let x2: Double
    let y2: Double

    /// The library's curve, `[0.2, 0, 0, 1]`: "chisel". Used by library controls,
    /// Reveal, the play/pause swap and colour changes.
    static let chisel = LithicCurve(x1: 0.2, y1: 0, x2: 0, y2: 1)
    /// The Hub's working curve, OutCubic: rows, page changes, the selection wash,
    /// the ruler marker.
    static let outCubic = LithicCurve(x1: 0.33, y1: 1, x2: 0.68, y2: 1)
    /// tokens.json motion.curveOpen / curveClose / curveMorph.
    static let open = LithicCurve(x1: 0.23, y1: 0.72, x2: 0.28, y2: 1)
    static let close = LithicCurve(x1: 0.55, y1: 0.02, x2: 0.72, y2: 0.55)
    static let morph = LithicCurve(x1: 0.28, y1: 0.11, x2: 0.22, y2: 1)

    func animation(duration: Double) -> Animation {
        .timingCurve(x1, y1, x2, y2, duration: duration)
    }
}

/// Durations in seconds. Sources: tokens.json `motion.*` and the Hub's own
/// quick 120, move 240, unfold 260, stagger 18 (design.md section 9).
/// Every animation passes through `accessibilityReduceMotion`: with motion
/// reduced, changes land at once and nothing loops.
enum LithicMotion {
    // Feedback
    static let press: Double = 0.09
    static let hoverIn: Double = 0.16
    static let hoverOut: Double = 0.10
    static let focusIn: Double = 0.12
    static let focusOut: Double = 0.10
    static let quick: Double = 0.12
    static let select: Double = 0.24
    static let move: Double = 0.24
    static let switchMove: Double = 0.24

    // Arrivals and departures
    static let navigate: Double = 0.20
    static let notch: Double = 0.20
    static let reveal: Double = 0.20
    static let revealStagger: Double = 0.04
    static let unfold: Double = 0.26
    static let dialogIn: Double = 0.30
    static let dialogOut: Double = 0.16
    static let placardIn: Double = 0.30
    static let placardOut: Double = 0.22
    static let placardLife: Double = 5.0

    // Colour and data
    static let tint: Double = 0.32
    static let countUp: Double = 0.64
    static let highlight: Double = 1.6

    // Loops (only while their cause lasts)
    static let bladeFlex: Double = 0.28
    static let seal: Double = 1.48
    static let sweep: Double = 1.28

    // Ready-made animations for the common causes. Use `nil` instead when
    // `accessibilityReduceMotion` is true.
    static let pressAnimation = LithicCurve.chisel.animation(duration: LithicMotion.press)
    static let dialogInAnimation = LithicCurve.chisel.animation(duration: LithicMotion.dialogIn)
    static let dialogOutAnimation = LithicCurve.chisel.animation(duration: LithicMotion.dialogOut)
    static let placardInAnimation = LithicCurve.chisel.animation(duration: LithicMotion.placardIn)
    static let selectAnimation = LithicCurve.outCubic.animation(duration: LithicMotion.select)
    static let navigateAnimation = LithicCurve.outCubic.animation(duration: LithicMotion.navigate)
    static let quickAnimation = LithicCurve.outCubic.animation(duration: LithicMotion.quick)
    static let switchAnimation = LithicCurve.chisel.animation(duration: LithicMotion.switchMove)
    static let tintAnimation = LithicCurve.chisel.animation(duration: LithicMotion.tint)
    static let sealAnimation = Animation.linear(duration: LithicMotion.seal)
    static let drainAnimation = Animation.linear(duration: LithicMotion.placardLife)
}

/// Small haptic answers to a touch. The desktop's pointer feedback has no
/// haptics; on iPhone a press and a selection each get one light tap.
@MainActor
enum LithicHaptics {
    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func select() {
        UISelectionFeedbackGenerator().selectionChanged()
    }
}

// MARK: - Reveal

/// Lithic's Reveal (library/qml/Lithic/Reveal.qml): the blocks of a page rise
/// 8 pt and fade in over 200 ms on chisel, 40 ms apart, the first five only.
/// With motion reduced every block stands at once.
private struct LithicRevealModifier: ViewModifier {
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 8)
            .onAppear {
                guard !shown else { return }
                if reduceMotion {
                    shown = true
                } else {
                    let delay = Double(min(max(index, 0), 4)) * LithicMotion.revealStagger
                    withAnimation(LithicCurve.chisel.animation(duration: LithicMotion.reveal).delay(delay)) {
                        shown = true
                    }
                }
            }
    }
}

extension View {
    /// Gives a page block its place in the Reveal order (0 to 4).
    func lithicReveal(_ index: Int) -> some View {
        modifier(LithicRevealModifier(index: index))
    }
}
