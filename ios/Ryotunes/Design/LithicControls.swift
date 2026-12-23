import SwiftUI

// MARK: - Plaque tiers and sizes

/// A plaque's fill recipe (Lithic/PlaqueRecipe.qml, components.md "Plaque tiers").
/// Almost every action is quiet; one gold per view is the consequential action.
enum LithicPlaqueTier {
    case quiet
    case line
    case gold
    case tonal
    case danger
    case dangerLine
    case on

    func fill(_ colors: LithicColors) -> Color {
        switch self {
        case .quiet, .line, .dangerLine: return Color.clear
        case .gold: return colors.gold
        case .tonal: return colors.field
        case .danger: return colors.jasper
        case .on: return colors.sel
        }
    }

    func ink(_ colors: LithicColors) -> Color {
        switch self {
        case .quiet: return colors.fg2
        case .line: return colors.goldInk
        case .gold: return colors.onGold
        case .tonal: return colors.fg
        case .danger: return colors.onDanger
        case .dangerLine: return colors.jasper
        case .on: return colors.onSel
        }
    }

    func stroke(_ colors: LithicColors) -> Color? {
        switch self {
        case .line: return colors.goldInk
        case .dangerLine: return colors.jasper
        default: return nil
        }
    }
}

/// Plaque geometry: 40 tall with 18 inset and a 19 icon, or 32 tall with 13
/// inset and a 17 icon (components.md, plaque geometry).
enum LithicPlaqueSize {
    case regular
    case small

    var height: CGFloat {
        switch self {
        case .regular: return LithicMetrics.plaqueHeight
        case .small: return LithicMetrics.plaqueSmallHeight
        }
    }

    var inset: CGFloat {
        switch self {
        case .regular: return LithicMetrics.plaqueInset
        case .small: return LithicMetrics.plaqueSmallInset
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .regular: return LithicMetrics.plaqueIcon
        case .small: return LithicMetrics.plaqueSmallIcon
        }
    }

    var iconGap: CGFloat {
        switch self {
        case .regular: return LithicMetrics.plaqueGap
        case .small: return LithicMetrics.plaqueSmallGap
        }
    }
}

// MARK: - Plaque button

/// A Lithic plaque: a cut button that deepens its cut by 4 and sinks its
/// content 1 pt on press over 90 ms (chisel). Disabled fades to 0.5.
struct LithicPlaqueButtonStyle: ButtonStyle {
    var tier: LithicPlaqueTier = .quiet
    var size: LithicPlaqueSize = .regular

    func makeBody(configuration: Configuration) -> some View {
        LithicPlaqueButtonBody(configuration: configuration, tier: tier, size: size)
    }
}

private struct LithicPlaqueButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let tier: LithicPlaqueTier
    let size: LithicPlaqueSize

    @Environment(\.lithicTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let pressed = configuration.isPressed
        let cut = pressed ? LithicCut.mid + LithicMetrics.pressCutGrow : LithicCut.mid
        configuration.label
            .font(LithicType.font(.label, dynamicTypeSize: dynamicTypeSize))
            .foregroundStyle(tier.ink(theme.colors))
            .padding(.horizontal, size.inset)
            .frame(height: max(size.height, 1))
            .background {
                CutRect(cut: cut)
                    .fill(tier.fill(theme.colors))
            }
            .overlay {
                if let stroke = tier.stroke(theme.colors) {
                    CutRect(cut: cut)
                        .strokeBorder(stroke, lineWidth: LithicMetrics.hairline)
                }
            }
            .contentShape(CutRect(cut: LithicCut.mid))
            .frame(minHeight: LithicMetrics.hitTarget)
            .contentShape(Rectangle())
            .offset(y: pressed && !reduceMotion ? LithicMetrics.pressSink : 0)
            .opacity(isEnabled ? 1 : LithicAlpha.disabled)
            .animation(reduceMotion ? nil : LithicMotion.pressAnimation, value: pressed)
    }
}

/// A labelled plaque with an optional leading glyph and a working seal while
/// busy. The visual plaque keeps its token height inside a 44 pt hit target.
struct LithicPlaqueButton: View {
    let title: String
    var systemImage: String?
    var tier: LithicPlaqueTier
    var size: LithicPlaqueSize
    var busy: Bool
    var isEnabled: Bool
    let action: () -> Void

    @Environment(\.lithicTheme) private var theme

    init(
        title: String,
        systemImage: String? = nil,
        tier: LithicPlaqueTier = .quiet,
        size: LithicPlaqueSize = .regular,
        busy: Bool = false,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.tier = tier
        self.size = size
        self.busy = busy
        self.isEnabled = isEnabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: size.iconGap) {
                if busy {
                    WorkingSeal(size: size.iconSize, color: tier.ink(theme.colors))
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: size.iconSize, weight: .medium))
                }
                Text(title)
                    .lineLimit(1)
            }
        }
        .buttonStyle(LithicPlaqueButtonStyle(tier: tier, size: size))
        .disabled(!isEnabled || busy)
        .accessibilityLabel(Text(title))
    }
}

// MARK: - Icon button

/// Icon button tiers. `quiet` is the Hub's icon button (fg2 glyph, wash on
/// press); `strong` is the same with fg ink for primary transport glyphs;
/// `gold`, `on` and `tonal` are filled plaques.
enum LithicIconTier {
    case quiet
    case strong
    case gold
    case on
    case tonal
}

/// A square cut-8 glyph button. On press a filled button deepens its cut and
/// sinks 1 pt; a clear one shows the press wash.
struct LithicIconButtonStyle: ButtonStyle {
    var tier: LithicIconTier = .quiet
    var side: CGFloat = LithicMetrics.iconButton
    var glyphSize: CGFloat = LithicMetrics.iconButtonGlyph
    var cut: CGFloat = LithicCut.mid

    func makeBody(configuration: Configuration) -> some View {
        LithicIconButtonBody(configuration: configuration, tier: tier, side: side, glyphSize: glyphSize, cut: cut)
    }
}

private struct LithicIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let tier: LithicIconTier
    let side: CGFloat
    let glyphSize: CGFloat
    let cut: CGFloat

    @Environment(\.lithicTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pressed = configuration.isPressed
        let activeCut = pressed ? cut + LithicMetrics.pressCutGrow : cut
        ZStack {
            if let fill = fillColor {
                CutRect(cut: activeCut).fill(fill)
            } else if pressed {
                CutRect(cut: cut).fill(theme.colors.pressWash)
            }
            configuration.label
                .font(.system(size: glyphSize, weight: .semibold))
                .foregroundStyle(inkColor)
        }
        .frame(width: side, height: side)
        .contentShape(CutRect(cut: cut))
        .offset(y: pressed && !reduceMotion && fillColor != nil ? LithicMetrics.pressSink : 0)
        .opacity(isEnabled ? 1 : LithicAlpha.disabled)
        .animation(reduceMotion ? nil : LithicMotion.pressAnimation, value: pressed)
    }

    private var fillColor: Color? {
        switch tier {
        case .quiet, .strong: return nil
        case .gold: return theme.colors.gold
        case .on: return theme.colors.sel
        case .tonal: return theme.colors.field
        }
    }

    private var inkColor: Color {
        switch tier {
        case .quiet: return theme.colors.fg2
        case .strong: return theme.colors.fg
        case .gold: return theme.colors.onGold
        case .on: return theme.colors.onSel
        case .tonal: return theme.colors.fg
        }
    }
}

/// An icon-only button with an accessible name.
struct LithicIconButton: View {
    let systemImage: String
    let label: String
    var tier: LithicIconTier = .quiet
    var side: CGFloat = LithicMetrics.iconButton
    var glyphSize: CGFloat = LithicMetrics.iconButtonGlyph
    var cut: CGFloat = LithicCut.mid
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
        }
        .buttonStyle(LithicIconButtonStyle(tier: tier, side: side, glyphSize: glyphSize, cut: cut))
        .accessibilityLabel(Text(label))
    }
}

// MARK: - Row button

/// A list row's plane: the selection wash when it is the current row, the
/// press wash while held, both inside the same cut. Rows keep their hitbox
/// still; only the wash moves.
struct LithicRowButtonStyle: ButtonStyle {
    var selected: Bool = false
    var cut: CGFloat = LithicCut.mid

    func makeBody(configuration: Configuration) -> some View {
        LithicRowButtonBody(configuration: configuration, selected: selected, cut: cut)
    }
}

private struct LithicRowButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    let cut: CGFloat

    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .background {
                ZStack {
                    CutRect(cut: cut)
                        .fill(selected ? theme.colors.selectWash : Color.clear)
                    if configuration.isPressed {
                        CutRect(cut: cut)
                            .fill(theme.colors.pressWash)
                    }
                }
            }
            .contentShape(CutRect(cut: cut))
            .animation(reduceMotion ? nil : LithicMotion.pressAnimation, value: configuration.isPressed)
    }
}

// MARK: - Toggle

/// The Lithic switch: a 40 x 22 track cut 4 with a 14 pt knob cut 2 at a 4 pt
/// inset. Off is a `stone4` track with a vein hairline and an `fg2` knob; on
/// is `sel` with an `onSel` knob. The knob glides over 240 ms.
struct LithicToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        LithicToggleBody(isOn: configuration.$isOn)
    }
}

private struct LithicToggleBody: View {
    @Binding var isOn: Bool
    @Environment(\.lithicTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            isOn.toggle()
            LithicHaptics.select()
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                CutRect(cut: LithicCut.toggleTrack)
                    .fill(isOn ? theme.colors.sel : theme.colors.stone4)
                    .overlay {
                        if !isOn {
                            CutRect(cut: LithicCut.toggleTrack)
                                .strokeBorder(theme.colors.vein, lineWidth: LithicMetrics.hairline)
                        }
                    }
                    .frame(width: LithicMetrics.toggleWidth, height: LithicMetrics.toggleHeight)
                CutRect(cut: LithicCut.toggleKnob)
                    .fill(isOn ? theme.colors.onSel : theme.colors.fg2)
                    .frame(width: LithicMetrics.toggleKnob, height: LithicMetrics.toggleKnob)
                    .padding(LithicMetrics.toggleInset)
            }
            .frame(width: LithicMetrics.hitTarget, height: LithicMetrics.hitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : LithicMotion.switchAnimation, value: isOn)
        .accessibilityValue(Text(isOn ? "On" : "Off"))
    }
}

// MARK: - Chip

/// A Lithic chip: 32 pt tall, 13 pt inset, cut 8, `label` type. On is a `sel`
/// fill with `onSel` ink; off is quiet with `fg2` ink. The hit target is
/// 44 pt tall around the 32 pt chip.
struct LithicChipButtonStyle: ButtonStyle {
    var isOn: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        LithicChipButtonBody(configuration: configuration, isOn: isOn)
    }
}

private struct LithicChipButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isOn: Bool

    @Environment(\.lithicTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let pressed = configuration.isPressed
        let cut = pressed ? LithicCut.mid + LithicMetrics.pressCutGrow : LithicCut.mid
        configuration.label
            .font(LithicType.font(.label, dynamicTypeSize: dynamicTypeSize))
            .foregroundStyle(isOn ? theme.colors.onSel : theme.colors.fg2)
            .padding(.horizontal, LithicMetrics.chipInset)
            .frame(height: LithicMetrics.chipHeight)
            .background {
                ZStack {
                    CutRect(cut: cut)
                        .fill(isOn ? theme.colors.sel : Color.clear)
                    if pressed && !isOn {
                        CutRect(cut: cut)
                            .fill(theme.colors.pressWash)
                    }
                }
            }
            .contentShape(CutRect(cut: LithicCut.mid))
            .frame(minHeight: LithicMetrics.hitTarget)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : LithicAlpha.disabled)
            .animation(reduceMotion ? nil : LithicMotion.pressAnimation, value: pressed)
            .animation(reduceMotion ? nil : LithicMotion.switchAnimation, value: isOn)
    }
}

/// A toggle chip whose word names the action it takes, so the state never
/// rests on colour alone.
struct LithicChip: View {
    let title: String
    var systemImage: String?
    var isOn: Bool
    let action: () -> Void

    init(title: String, systemImage: String? = nil, isOn: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isOn = isOn
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(title)
                    .lineLimit(1)
            }
        }
        .buttonStyle(LithicChipButtonStyle(isOn: isOn))
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(isOn ? "On" : "Off"))
        .accessibilityAddTraits(isOn ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }
}

// MARK: - Slider

/// A bounded Lithic slider: a 6 pt `field` band with a `sel` blade ending at
/// the value, and the token's 8 x 20 handle (cut 2) so the value is easy to
/// grab with a thumb. The handle widens 2 pt while held. The hit area is the
/// full 44 pt height and the full width, so a touch slightly off the band
/// still lands.
struct LithicSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var label: String
    /// Accessibility step for increment/decrement; defaults to 5% of the span.
    var step: Double?
    /// Spoken value for VoiceOver; defaults to the percentage of the range.
    var valueText: ((Double) -> String)?

    @Environment(\.lithicTheme) private var theme
    @State private var isDragging = false

    init(
        value: Binding<Double>,
        range: ClosedRange<Double> = 0...1,
        label: String = "Value",
        step: Double? = nil,
        valueText: ((Double) -> String)? = nil
    ) {
        self._value = value
        self.range = range
        self.label = label
        self.step = step
        self.valueText = valueText
    }

    private var span: Double {
        range.upperBound - range.lowerBound
    }

    private var normalized: Double {
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let fraction = CGFloat(normalized)
            let handleWidth = isDragging ? LithicMetrics.sliderHandlePressWidth : LithicMetrics.sliderHandleWidth
            let handleX = min(max(fraction * width - handleWidth / 2, 0), max(width - handleWidth, 0))
            ZStack(alignment: .leading) {
                CutRect(cut: LithicCut.token)
                    .fill(theme.colors.field)
                    .frame(width: width, height: LithicMetrics.sliderTrack)
                BladeShape(fraction: fraction, cut: LithicMetrics.sliderTrack)
                    .fill(theme.colors.sel)
                    .frame(width: width, height: LithicMetrics.sliderTrack)
                CutRect(cut: LithicCut.toggleKnob)
                    .fill(theme.colors.sel)
                    .frame(width: handleWidth, height: LithicMetrics.sliderHandleHeight)
                    .offset(x: handleX)
            }
            .frame(width: width, height: proxy.size.height, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            LithicHaptics.tap()
                        }
                        updateValue(at: gesture.location.x, width: width)
                    }
                    .onEnded { gesture in
                        updateValue(at: gesture.location.x, width: width)
                        isDragging = false
                    }
            )
        }
        .frame(height: LithicMetrics.sliderHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(spokenValue))
        .accessibilityAdjustableAction { direction in
            let delta = step ?? max(span, 0) * 0.05
            switch direction {
            case .increment:
                setValue(value + delta)
            case .decrement:
                setValue(value - delta)
            default:
                break
            }
        }
    }

    private var spokenValue: String {
        if let valueText { return valueText(value) }
        return percentText
    }

    private var percentText: String {
        "\(Int((normalized * 100).rounded()))%"
    }

    private func updateValue(at x: CGFloat, width: CGFloat) {
        guard span > 0 else { return }
        let fraction = min(max(Double(x / width), 0), 1)
        setValue(range.lowerBound + fraction * span)
    }

    private func setValue(_ newValue: Double) {
        let clamped = min(max(newValue, range.lowerBound), range.upperBound)
        if abs(clamped - value) > 0.0001 {
            value = clamped
        }
    }
}

// MARK: - Search field

/// The Lithic search field: `field` fill, `edge` hairline (fg2 while focused),
/// cut 8, 44 tall, a 16 pt search glyph 14 in from the leading edge, a 44 pt
/// clear button while there is text, and the keyboard's Search key wired to
/// `onSubmit`. `accessibilityLabel` names the field for VoiceOver (the prompt
/// stays a placeholder). Pass `isEnabled: false` for a field that cannot run.
struct LithicSearchField: View {
    @Binding var text: String
    var prompt: String
    var isEnabled: Bool
    var accessibilityLabel: String
    var onSubmit: (() -> Void)?

    @Environment(\.lithicTheme) private var theme
    @FocusState private var focused: Bool

    init(
        text: Binding<String>,
        prompt: String = "Search",
        isEnabled: Bool = true,
        accessibilityLabel: String = "Search",
        onSubmit: (() -> Void)? = nil
    ) {
        self._text = text
        self.prompt = prompt
        self.isEnabled = isEnabled
        self.accessibilityLabel = accessibilityLabel
        self.onSubmit = onSubmit
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(theme.colors.fg2)
                .accessibilityHidden(true)
            TextField(
                "",
                text: $text,
                prompt: Text(prompt).foregroundStyle(theme.colors.fg3)
            )
            .lithicType(.body)
            .foregroundStyle(theme.colors.fg)
            .focused($focused)
            .submitLabel(.search)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .onSubmit { onSubmit?() }
            .accessibilityLabel(Text(accessibilityLabel))
            .disabled(!isEnabled)
            if !text.isEmpty && isEnabled {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.colors.fg2)
                        .frame(width: LithicMetrics.hitTarget, height: LithicMetrics.hitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
                .padding(.trailing, -10)
            }
        }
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
        .opacity(isEnabled ? 1 : LithicAlpha.disabled)
    }
}
