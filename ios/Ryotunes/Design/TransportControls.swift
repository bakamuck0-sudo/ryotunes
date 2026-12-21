import SwiftUI

// MARK: - Play / pause

/// The one gold action of the player: a cut-8 `gold` plaque with `onGold`
/// glyph (64 pt on Now Playing, 44 pt in the mini player and on the home
/// card). Pressing deepens the cut by 4 and sinks the glyph 1 pt; the glyph
/// crossfades between play and pause over 200 ms on chisel.
struct PlayPauseButton: View {
    let isPlaying: Bool
    var side: CGFloat
    var glyphSize: CGFloat
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(isPlaying: Bool, side: CGFloat = 64, glyphSize: CGFloat = 26, action: @escaping () -> Void) {
        self.isPlaying = isPlaying
        self.side = side
        self.glyphSize = glyphSize
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .contentTransition(.opacity)
                .animation(
                    reduceMotion ? nil : LithicCurve.chisel.animation(duration: LithicMotion.navigate),
                    value: isPlaying
                )
        }
        .buttonStyle(LithicIconButtonStyle(tier: .gold, side: side, glyphSize: glyphSize))
        .accessibilityLabel(Text(isPlaying ? "Pause" : "Play"))
    }
}

// MARK: - Toggle transport button

/// Shuffle and repeat: a 44 pt glyph button that is quiet (`fg2`) when off and
/// a solid `sel` plane with an `onSel` glyph when on, so the state is a plane
/// and not only a colour. The accessibility value names the state as well.
struct TransportIconButton: View {
    let systemImage: String
    let isOn: Bool
    let label: String
    var value: String?
    let action: () -> Void

    init(systemImage: String, isOn: Bool, label: String, value: String? = nil, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.isOn = isOn
        self.label = label
        self.value = value
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
        }
        .buttonStyle(LithicIconButtonStyle(tier: isOn ? .on : .quiet, side: 44, glyphSize: 18))
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(value ?? (isOn ? "On" : "Off")))
        .accessibilityAddTraits(isOn ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }
}

// MARK: - Step button

/// Previous and next: a 48 pt glyph button in `fg` with the press wash
/// (cut 8) while held.
struct TransportStepButton: View {
    let systemImage: String
    let label: String
    var side: CGFloat
    var glyphSize: CGFloat
    let action: () -> Void

    init(systemImage: String, label: String, side: CGFloat = 48, glyphSize: CGFloat = 22, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.label = label
        self.side = side
        self.glyphSize = glyphSize
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
        }
        .buttonStyle(LithicIconButtonStyle(tier: .strong, side: side, glyphSize: glyphSize))
        .accessibilityLabel(Text(label))
    }
}
