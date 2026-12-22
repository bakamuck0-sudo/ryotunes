import SwiftUI
import UIKit

// Type roles from tokens.json `type` (design.md section 4).
//
// Ryoku sets Geologica for text and Martian Mono for data. Neither face is
// bundled with Ryotunes on iOS, so the system faces stand in: SF Pro for the
// sans roles (default design) and SF Mono for the mono roles (.monospaced).
// Sizes, weights, line-height ratios, the tracked capitals and the tabular
// figures follow the tokens; tracking is nudged tighter on the display roles
// the way Geologica is set at 52/34/32.
//
// Dynamic Type: each role maps to a system text style and scales with the
// reader's setting, capped per role (display roles stop at xxLarge, ornaments
// at xLarge) so the sheet never breaks. (iOS adaptation.)

enum LithicTypeRole {
    case name        // 52 / 56 bold    the one monument
    case sentence    // 34 / 40 bold    page titles, dialog titles
    case hero        // 28 / 34 bold    iOS: the Now Playing title (sentence, narrowed for a phone)
    case code        // 30 / 36 semibold  iOS: one-time sign-in codes (TIDAL device flow)
    case pageTitle   // 32 / 40 bold    page head title (PageHeader.qml)
    case section     // 21 / 28 bold    section titles
    case title       // 15 / 20 medium  empty-state titles, small headings
    case row         // 15 / 20 medium  row titles
    case proof       // 15 / 21 regular motto and flavour lines
    case body        // 14 / 20 regular page leads, dialog text, placard text
    case label       // 13 / 16 medium  plaque text, slider values (tabular)
    case detail      // 13 / 18 regular details, notes, queue subtitles
    case caption     // 12 / 16 regular captions, glosses
    case group       // 12 / 16 medium  spaced capitals (set tracking at the call site)
    case mono        // 10 / 16 regular data, durations, ordinals (monospaced, tabular)
    case monoSm      //  9 / 15 regular masthead, spec strip, section ordinals (monospaced, tabular)

    var baseSize: CGFloat {
        switch self {
        case .name: return 52
        case .sentence: return 34
        case .hero: return 28
        case .code: return 30
        case .pageTitle: return 32
        case .section: return 21
        case .title, .row, .proof: return 15
        case .body: return 14
        case .label, .detail: return 13
        case .caption, .group: return 12
        case .mono: return 10
        case .monoSm: return 9
        }
    }

    var weight: Font.Weight {
        switch self {
        case .name, .sentence, .hero, .pageTitle, .section: return .bold
        case .code: return .semibold
        case .title, .row, .label, .group: return .medium
        case .proof, .body, .detail, .caption, .mono, .monoSm: return .regular
        }
    }

    var design: Font.Design {
        switch self {
        case .mono, .monoSm, .code: return .monospaced
        default: return .default
        }
    }

    /// The system text style that drives Dynamic Type scaling for this role.
    var textStyle: UIFont.TextStyle {
        switch self {
        case .name: return .largeTitle
        case .sentence, .pageTitle: return .title1
        case .hero, .code: return .title2
        case .section: return .title3
        case .title, .row, .proof, .body: return .body
        case .label, .detail: return .subheadline
        case .caption, .group: return .footnote
        case .mono, .monoSm: return .caption2
        }
    }

    /// The largest Dynamic Type step this role follows.
    var scaleCap: DynamicTypeSize {
        switch self {
        case .name, .sentence, .pageTitle, .hero, .code: return .xxLarge
        case .section: return .xxxLarge
        case .mono, .monoSm: return .xLarge
        default: return .accessibility2
        }
    }

    /// Tracking in points for mixed-case text. Spaced capitals add their own
    /// tracking at the call site (1.2 to 1.6, per design.md).
    var tracking: CGFloat {
        switch self {
        case .name: return -1.0
        case .sentence: return -0.6
        case .pageTitle: return -0.5
        case .hero: return -0.4
        case .section: return -0.2
        case .code: return 2.0
        default: return 0
        }
    }

    /// Live values and data use tabular figures.
    var tabular: Bool {
        switch self {
        case .label, .mono, .monoSm, .code: return true
        default: return false
        }
    }
}

enum LithicType {
    /// The SwiftUI font for a role at a given Dynamic Type size.
    static func font(_ role: LithicTypeRole, dynamicTypeSize: DynamicTypeSize) -> Font {
        let size = scaledSize(role, dynamicTypeSize: dynamicTypeSize)
        let font = Font.system(size: size, weight: role.weight, design: role.design)
        return role.tabular ? font.monospacedDigit() : font
    }

    static func scaledSize(_ role: LithicTypeRole, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let capped = min(dynamicTypeSize, role.scaleCap)
        guard capped != .large else { return role.baseSize }
        let traits = UITraitCollection(preferredContentSizeCategory: capped.uiContentSizeCategory)
        let metrics = UIFontMetrics(forTextStyle: role.textStyle)
        let scaled = metrics.scaledValue(for: role.baseSize, compatibleWith: traits)
        // Never grow past 1.9x: rows and plaques keep their shape at accessibility sizes.
        return min(max(scaled, role.baseSize), role.baseSize * 1.9)
    }
}

extension DynamicTypeSize {
    /// The UIKit category that matches a SwiftUI Dynamic Type size.
    var uiContentSizeCategory: UIContentSizeCategory {
        switch self {
        case .xSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .xLarge: return .extraLarge
        case .xxLarge: return .extraExtraLarge
        case .xxxLarge: return .extraExtraExtraLarge
        case .accessibility1: return .accessibilityMedium
        case .accessibility2: return .accessibilityLarge
        case .accessibility3: return .accessibilityExtraLarge
        case .accessibility4: return .accessibilityExtraExtraLarge
        case .accessibility5: return .accessibilityExtraExtraExtraLarge
        @unknown default: return .large
        }
    }
}

/// A text run in a Lithic role. Capitals are set on the font (`.textCase`),
/// never typed into the string, so every label stays translatable.
struct LithicText: View {
    let text: String
    let role: LithicTypeRole
    var color: Color
    var tracking: CGFloat?
    var uppercase: Bool
    var lineLimit: Int?
    var alignment: TextAlignment

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        _ text: String,
        role: LithicTypeRole,
        color: Color,
        tracking: CGFloat? = nil,
        uppercase: Bool = false,
        lineLimit: Int? = nil,
        alignment: TextAlignment = .leading
    ) {
        self.text = text
        self.role = role
        self.color = color
        self.tracking = tracking
        self.uppercase = uppercase
        self.lineLimit = lineLimit
        self.alignment = alignment
    }

    var body: some View {
        Text(text)
            .font(LithicType.font(role, dynamicTypeSize: dynamicTypeSize))
            .tracking(tracking ?? role.tracking)
            .textCase(uppercase ? Text.Case.uppercase : nil)
            .foregroundStyle(color)
            .lineLimit(lineLimit)
            .multilineTextAlignment(alignment)
    }
}

/// Applies only a Lithic role's font (for TextField and other controls that
/// style their own text).
struct LithicTypeModifier: ViewModifier {
    let role: LithicTypeRole
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.font(LithicType.font(role, dynamicTypeSize: dynamicTypeSize))
    }
}

extension View {
    func lithicType(_ role: LithicTypeRole) -> some View {
        modifier(LithicTypeModifier(role: role))
    }
}
