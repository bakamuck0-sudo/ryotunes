import SwiftUI
import UIKit
import Foundation

// MARK: - Formatting

/// Number formatting for the equalizer controls: frequencies as "60 Hz",
/// "250 Hz", "1 kHz", "4 kHz" or "12 kHz"; gains as "+3 dB", "−3.5 dB" or
/// "0 dB" (with a typographic minus); the preamp as "Preamp −6.0 dB"; Q as
/// "Q 0.71".
enum EqualizerFormat {
    static func frequency(_ hz: Double) -> String {
        guard hz.isFinite, hz > 0 else { return "0 Hz" }
        if hz >= 1000 {
            let khz = hz / 1000
            if abs(khz - khz.rounded()) < 0.05 {
                return "\(Int(khz.rounded())) kHz"
            }
            return String(format: "%.1f kHz", khz)
        }
        return "\(Int(hz.rounded())) Hz"
    }

    static func gain(_ gain: Double) -> String {
        guard gain.isFinite else { return "0 dB" }
        let value = (gain * 10).rounded() / 10
        if abs(value) < 0.05 { return "0 dB" }
        let sign = value > 0 ? "+" : "−"
        let magnitude = abs(value)
        if abs(magnitude - magnitude.rounded()) < 0.05 {
            return "\(sign)\(Int(magnitude.rounded())) dB"
        }
        return String(format: "%@%.1f dB", sign, magnitude)
    }

    static func preamp(_ value: Double) -> String {
        "Preamp \(preampValue(value))"
    }

    static func preampValue(_ value: Double) -> String {
        guard value.isFinite else { return "0.0 dB" }
        let rounded = (value * 10).rounded() / 10
        if abs(rounded) < 0.05 { return "0.0 dB" }
        let sign = rounded > 0 ? "+" : "−"
        return String(format: "%@%.1f dB", sign, abs(rounded))
    }

    static func q(_ value: Double) -> String {
        "Q \(qValue(value))"
    }

    static func qValue(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "0.1" }
        return trimmed(value, decimals: 2)
    }

    /// A decimal number without trailing zeros: 1.50 -> "1.5", 1.00 -> "1".
    static func trimmed(_ value: Double, decimals: Int) -> String {
        var text = String(format: "%.\(decimals)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }
}

// MARK: - Copy

/// Wording shared by the equalizer editor and its import sheet.
enum EqualizerCopy {
    /// The band shape names in the picker and the band header.
    static func shapeName(_ type: EQBandType) -> String {
        switch type {
        case .peak: return "Bell"
        case .lowShelf: return "Low shelf"
        case .highShelf: return "High shelf"
        case .lowPass: return "Low pass"
        case .highPass: return "High pass"
        case .notch: return "Notch"
        case .bandPass: return "Band pass"
        }
    }

    /// The toast after an imported profile: "Imported 5 band(s)." plus
    /// " Skipped 2 line(s)." when the parser dropped or adjusted lines.
    static func importMessage(_ parsed: ParsedEqualizerProfile) -> String {
        var message = "Imported \(parsed.bands.count) band(s)."
        if !parsed.warnings.isEmpty {
            message += " Skipped \(parsed.warnings.count) line(s)."
        }
        return message
    }
}

// MARK: - Equalizer section

/// The equalizer slab: an enable switch, preset chips (the ten built-ins plus
/// saved presets) with save and remove, up to twenty parametric band editors
/// (shape, frequency, Q, gain, enable, remove), the preamp slider and Reset,
/// a clipping warning with "Lower preamp", profile import/export and the
/// honest caption about where the equalizer applies: local files and
/// progressive streams, while HLS streams play flat on iOS 17.
///
/// Every control writes straight to `EqualizerController`, so the sound
/// changes while the thumb moves and the choice is persisted.
struct SettingsEqualizerSection: View {
    let onSavePreset: () -> Void
    let onImportProfile: () -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(LithicOverlayCenter.self) private var overlays
    @Environment(\.lithicTheme) private var theme

    private var settings: EqualizerSettings {
        env.equalizer.settings
    }

    private var bands: [EQBand] {
        settings.bands
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { env.equalizer.settings.enabled },
            set: { newValue in env.equalizer.setEnabled(newValue) }
        )
    }

    private var currentPresetName: String {
        let name = settings.preset.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Custom" : name
    }

    /// The saved (non-built-in) preset the current curve came from, if any.
    private var activeUserPreset: EqualizerPreset? {
        let name = settings.preset.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return env.equalizer.userPresets.first {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    /// The highest point of the current curve including the preamp, when it
    /// rises above 0 dB. Sampled on the log frequency axis with the same
    /// response math the preset headroom uses; nil when the curve has headroom.
    private var clipPeak: Double? {
        let current = settings
        let values = EqualizerDSP.curve(
            preamp: current.preamp,
            bands: current.bands,
            frequencies: EqualizerDSP.logFrequencies(512)
        )
        guard let peak = values.max(), peak > 0.05 else { return nil }
        return peak
    }

    private var preampBinding: Binding<Double> {
        Binding(
            get: { env.equalizer.settings.preamp },
            set: { newValue in
                let stepped = (newValue * 2).rounded() / 2
                env.equalizer.setPreamp(
                    min(max(stepped, EqualizerSettings.minPreamp), EqualizerSettings.maxPreamp)
                )
            }
        )
    }

    private var canAddBand: Bool {
        bands.count < EqualizerSettings.maxBands
    }

    var body: some View {
        LithicSlab {
            VStack(alignment: .leading, spacing: LithicMetrics.sectionTitleGap) {
                LithicSettingRow(
                    title: "Equalizer",
                    detail: "Up to twenty bands with presets and profiles."
                ) {
                    Toggle("Equalizer", isOn: enabledBinding)
                        .labelsHidden()
                        .toggleStyle(LithicToggleStyle())
                        .accessibilityLabel(Text("Equalizer"))
                }
                LithicHairline(color: theme.colors.vein)
                presetBlock
                LithicHairline(color: theme.colors.vein)
                bandEditor
                LithicHairline(color: theme.colors.vein)
                preampBlock
                if let peak = clipPeak {
                    clipWarning(peak: peak)
                }
                LithicHairline(color: theme.colors.vein)
                profileBlock
                LithicText(
                    "Equalizer applies to local files and progressive streams. HLS streams play flat on iOS 17.",
                    role: .caption,
                    color: theme.colors.fg3
                )
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Presets

    private var presetBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText("Preset", role: .monoSm, color: theme.colors.fg3, tracking: 1.2, uppercase: true, lineLimit: 1)
                Spacer(minLength: 8)
                LithicText(currentPresetName, role: .monoSm, color: theme.colors.fg2, tracking: 1.0, lineLimit: 1)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LithicMetrics.chipGap) {
                    ForEach(env.equalizer.presets, id: \.name) { preset in
                        presetChip(preset)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            presetActions
        }
    }

    @ViewBuilder
    private func presetChip(_ preset: EqualizerPreset) -> some View {
        let isOn = settings.preset.caseInsensitiveCompare(preset.name) == .orderedSame
        if preset.builtin {
            LithicChip(title: preset.name, isOn: isOn) {
                apply(preset)
            }
        } else {
            LithicChip(title: preset.name, isOn: isOn) {
                apply(preset)
            }
            .contextMenu {
                Button(role: .destructive) {
                    requestDeletePreset(preset.name)
                } label: {
                    Label("Remove preset", systemImage: "trash")
                }
            }
        }
    }

    private var presetActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                savePresetButton
                if let active = activeUserPreset {
                    removePresetButton(name: active.name)
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                savePresetButton
                if let active = activeUserPreset {
                    removePresetButton(name: active.name)
                }
            }
        }
    }

    private var savePresetButton: some View {
        LithicPlaqueButton(
            title: "Save as preset",
            systemImage: "plus",
            tier: .line,
            size: .small
        ) {
            onSavePreset()
        }
        .accessibilityHint(Text("Saves the current curve under a name you choose"))
    }

    private func removePresetButton(name: String) -> some View {
        LithicPlaqueButton(
            title: "Remove preset",
            systemImage: "trash",
            tier: .dangerLine,
            size: .small
        ) {
            requestDeletePreset(name)
        }
        .accessibilityHint(Text("Removes the saved preset “\(name)” from the list"))
    }

    @MainActor
    private func apply(_ preset: EqualizerPreset) {
        env.equalizer.applyPreset(preset.name)
        LithicHaptics.select()
    }

    @MainActor
    private func requestDeletePreset(_ name: String) {
        let equalizer = env.equalizer
        let overlayCenter = overlays
        overlayCenter.present(LithicDialogModel(
            title: "Remove saved preset?",
            message: "“\(name)” leaves the preset list. The curve you hear now stays as it is.",
            actions: [
                LithicDialogAction(title: "Cancel", kind: .quiet, action: {}),
                LithicDialogAction(title: "Remove", kind: .danger) {
                    do {
                        try equalizer.deletePreset(named: name)
                        overlayCenter.showPlacard("Preset removed")
                        LithicHaptics.select()
                    } catch {
                        overlayCenter.present(LithicDialogModel(
                            title: "Could not remove the preset",
                            message: error.localizedDescription,
                            actions: [LithicDialogAction(title: "Dismiss", kind: .quiet, action: {})]
                        ))
                    }
                }
            ]
        ))
    }

    // MARK: Bands

    private var bandEditor: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText("Bands", role: .monoSm, color: theme.colors.fg3, tracking: 1.2, uppercase: true, lineLimit: 1)
                Spacer(minLength: 8)
                LithicText(
                    "\(bands.count) / \(EqualizerSettings.maxBands)",
                    role: .monoSm,
                    color: theme.colors.fg2,
                    tracking: 1.0,
                    lineLimit: 1
                )
            }
            .padding(.bottom, 4)
            ForEach(Array(bands.enumerated()), id: \.offset) { pair in
                if pair.offset > 0 {
                    LithicHairline(color: theme.colors.vein)
                }
                EqualizerBandEditorRow(index: pair.offset, band: pair.element)
                    .padding(.vertical, 13)
            }
            addBandRow
                .padding(.top, bands.isEmpty ? 8 : 0)
        }
    }

    private var addBandRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                LithicPlaqueButton(
                    title: "Add band",
                    systemImage: "plus",
                    tier: .line,
                    size: .small,
                    isEnabled: canAddBand
                ) {
                    env.equalizer.addBand()
                    LithicHaptics.select()
                }
                .accessibilityHint(Text(canAddBand ? "Adds a bell band in the widest gap" : "Twenty bands is the most"))
                Spacer(minLength: 0)
            }
            if !canAddBand {
                LithicText("Twenty bands is the most", role: .caption, color: theme.colors.fg3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Preamp and reset

    private var preampBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    preampReadout
                    Spacer(minLength: 8)
                    resetButton
                }
                VStack(alignment: .leading, spacing: 4) {
                    preampReadout
                    resetButton
                }
            }
            LithicSlider(
                value: preampBinding,
                range: EqualizerSettings.minPreamp...EqualizerSettings.maxPreamp,
                label: "Preamp",
                step: 0.5,
                valueText: { value in EqualizerFormat.preampValue(value) }
            )
        }
    }

    private var preampReadout: some View {
        LithicText(EqualizerFormat.preamp(settings.preamp), role: .label, color: theme.colors.fg2, lineLimit: 1)
    }

    private var resetButton: some View {
        LithicPlaqueButton(
            title: "Reset",
            systemImage: "arrow.counterclockwise",
            tier: .line,
            size: .small
        ) {
            env.equalizer.reset()
            LithicHaptics.select()
        }
        .accessibilityHint(Text("Returns the equalizer to flat and turns it off"))
    }

    // MARK: Headroom warning

    private func clipWarning(peak: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.colors.jasper)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    LithicText("May clip", role: .row, color: theme.colors.fg)
                    LithicText(
                        "Peaks reach \(EqualizerFormat.gain(peak)), so loud passages may clip.",
                        role: .detail,
                        color: theme.colors.fg2
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                LithicPlaqueButton(
                    title: "Lower preamp",
                    systemImage: "arrow.down",
                    tier: .line,
                    size: .small
                ) {
                    lowerPreamp(by: peak)
                }
                .accessibilityHint(Text("Lowers the preamp so the curve's peak stays at or below 0 dB"))
                Spacer(minLength: 0)
            }
        }
        .padding(LithicMetrics.contentInsetCompact)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            CutRect(cut: LithicCut.mid)
                .fill(theme.colors.field)
        }
        .overlay {
            CutRect(cut: LithicCut.mid)
                .strokeBorder(theme.colors.jasper.opacity(0.6), lineWidth: LithicMetrics.hairline)
        }
    }

    @MainActor
    private func lowerPreamp(by peak: Double) {
        let target = env.equalizer.settings.preamp - peak
        env.equalizer.setPreamp(target)
        LithicHaptics.select()
    }

    // MARK: Profile

    private var profileBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            LithicText("Profile", role: .monoSm, color: theme.colors.fg3, tracking: 1.2, uppercase: true, lineLimit: 1)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    importProfileButton
                    exportProfileButton
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    importProfileButton
                    exportProfileButton
                }
            }
        }
    }

    private var importProfileButton: some View {
        LithicPlaqueButton(
            title: "Import profile",
            systemImage: "square.and.arrow.down",
            tier: .line,
            size: .small
        ) {
            onImportProfile()
        }
        .accessibilityHint(Text("Pastes an AutoEQ or Equalizer APO parametric profile"))
    }

    private var exportProfileButton: some View {
        LithicPlaqueButton(
            title: "Export profile",
            systemImage: "square.and.arrow.up",
            tier: .line,
            size: .small
        ) {
            exportProfile()
        }
        .accessibilityHint(Text("Copies this curve as an Equalizer APO profile"))
    }

    @MainActor
    private func exportProfile() {
        UIPasteboard.general.string = env.equalizer.exportProfile()
        overlays.showPlacard("Copied the profile")
        LithicHaptics.select()
    }
}

// MARK: - Band editor row

/// One parametric band: its ordinal, the shape picker (Bell, Low shelf, High
/// shelf, Low pass, High pass, Notch, Band pass), an enable toggle and a
/// remove button, then the frequency (log 20 Hz...20 kHz), Q (log 0.1...18)
/// and gain (-12...12 dB in half-step moves) sliders. The gain slider is
/// disabled for shapes that do not use gain. Every edit writes straight to
/// `EqualizerController` by band index.
private struct EqualizerBandEditorRow: View {
    let index: Int
    let band: EQBand

    @Environment(AppEnvironment.self) private var env
    @Environment(\.lithicTheme) private var theme

    private static let minLogFrequency = log10(EqualizerSettings.minFrequency)
    private static let maxLogFrequency = log10(EqualizerSettings.maxFrequency)
    private static let minLogQ = log10(EqualizerSettings.minQ)
    private static let maxLogQ = log10(EqualizerSettings.maxQ)

    private var currentBand: EQBand {
        let all = env.equalizer.settings.bands
        return index < all.count ? all[index] : band
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { currentBand.enabled },
            set: { newValue in env.equalizer.setBandEnabled(at: index, newValue) }
        )
    }

    private var frequencyBinding: Binding<Double> {
        Binding(
            get: {
                let hz = min(max(currentBand.frequency, EqualizerSettings.minFrequency), EqualizerSettings.maxFrequency)
                return log10(hz)
            },
            set: { newValue in
                let raw = pow(10, newValue)
                let rounded = raw >= 1000 ? (raw / 10).rounded() * 10 : raw.rounded()
                let hz = min(max(rounded, EqualizerSettings.minFrequency), EqualizerSettings.maxFrequency)
                env.equalizer.setBandFrequency(at: index, to: hz)
            }
        )
    }

    private var qBinding: Binding<Double> {
        Binding(
            get: {
                let q = min(max(currentBand.q, EqualizerSettings.minQ), EqualizerSettings.maxQ)
                return log10(q)
            },
            set: { newValue in
                let raw = pow(10, newValue)
                let rounded = (raw * 100).rounded() / 100
                let q = min(max(rounded, EqualizerSettings.minQ), EqualizerSettings.maxQ)
                env.equalizer.setBandQ(at: index, to: q)
            }
        )
    }

    private var gainBinding: Binding<Double> {
        Binding(
            get: { currentBand.gain },
            set: { newValue in
                guard currentBand.hasGain else { return }
                let stepped = (newValue * 2).rounded() / 2
                env.equalizer.setBandGain(
                    at: index,
                    to: min(max(stepped, EqualizerSettings.minGain), EqualizerSettings.maxGain)
                )
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            frequencyControl
            qControl
            gainControl
        }
    }

    // MARK: Header

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ordinal
                shapeMenu
                Spacer(minLength: 4)
                enabledToggle
                removeButton
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    ordinal
                    shapeMenu
                    Spacer(minLength: 4)
                }
                HStack(spacing: 8) {
                    LithicText("Enabled", role: .detail, color: theme.colors.fg3, lineLimit: 1)
                    Spacer(minLength: 4)
                    enabledToggle
                    removeButton
                }
            }
        }
    }

    private var ordinal: some View {
        LithicText(String(format: "%02d", index + 1), role: .mono, color: theme.colors.fg3, tracking: 0.4, lineLimit: 1)
            .frame(width: 22, alignment: .leading)
    }

    private var shapeMenu: some View {
        Menu {
            ForEach(EQBandType.allCases, id: \.rawValue) { type in
                Button {
                    env.equalizer.setBandType(at: index, to: type)
                    LithicHaptics.select()
                } label: {
                    if type == currentBand.type {
                        Label(EqualizerCopy.shapeName(type), systemImage: "checkmark")
                    } else {
                        Text(EqualizerCopy.shapeName(type))
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                LithicText(EqualizerCopy.shapeName(currentBand.type), role: .label, color: theme.colors.fg, lineLimit: 1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.colors.fg2)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, LithicMetrics.chipInset)
            .frame(height: LithicMetrics.hitTarget)
            .background {
                CutRect(cut: LithicCut.mid)
                    .fill(theme.colors.field)
            }
            .overlay {
                CutRect(cut: LithicCut.mid)
                    .strokeBorder(theme.colors.edge, lineWidth: LithicMetrics.hairline)
            }
            .contentShape(CutRect(cut: LithicCut.mid))
        }
        .accessibilityLabel(Text("Band \(index + 1) shape"))
        .accessibilityValue(Text(EqualizerCopy.shapeName(currentBand.type)))
    }

    private var enabledToggle: some View {
        Toggle("Band \(index + 1) enabled", isOn: enabledBinding)
            .labelsHidden()
            .toggleStyle(LithicToggleStyle())
            .accessibilityLabel(Text("Band \(index + 1) enabled"))
            .accessibilityHint(Text(currentBand.enabled ? "Includes this band in the curve" : "Leaves this band out of the curve"))
    }

    private var removeButton: some View {
        LithicIconButton(
            systemImage: "trash",
            label: "Remove band \(index + 1)",
            tier: .quiet,
            side: LithicMetrics.iconButton,
            glyphSize: LithicMetrics.iconButtonGlyphSmall
        ) {
            env.equalizer.removeBand(at: index)
            LithicHaptics.select()
        }
    }

    // MARK: Controls

    private var frequencyControl: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText("Frequency", role: .detail, color: theme.colors.fg3, lineLimit: 1)
                Spacer(minLength: 8)
                LithicText(
                    EqualizerFormat.frequency(currentBand.frequency),
                    role: .mono,
                    color: theme.colors.fg2,
                    tracking: 0.4,
                    lineLimit: 1
                )
            }
            LithicSlider(
                value: frequencyBinding,
                range: Self.minLogFrequency...Self.maxLogFrequency,
                label: "Band \(index + 1) frequency",
                step: 0.05,
                valueText: { value in EqualizerFormat.frequency(pow(10, value)) }
            )
        }
    }

    private var qControl: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText("Q", role: .detail, color: theme.colors.fg3, lineLimit: 1)
                Spacer(minLength: 8)
                LithicText(
                    EqualizerFormat.qValue(currentBand.q),
                    role: .mono,
                    color: theme.colors.fg2,
                    tracking: 0.4,
                    lineLimit: 1
                )
            }
            LithicSlider(
                value: qBinding,
                range: Self.minLogQ...Self.maxLogQ,
                label: "Band \(index + 1) Q",
                step: 0.05,
                valueText: { value in EqualizerFormat.q(pow(10, value)) }
            )
        }
    }

    private var gainControl: some View {
        let hasGain = currentBand.hasGain
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LithicText("Gain", role: .detail, color: theme.colors.fg3, lineLimit: 1)
                Spacer(minLength: 8)
                LithicText(
                    hasGain ? EqualizerFormat.gain(currentBand.gain) : "No gain",
                    role: .mono,
                    color: theme.colors.fg2,
                    tracking: 0.4,
                    lineLimit: 1
                )
            }
            LithicSlider(
                value: gainBinding,
                range: EqualizerSettings.minGain...EqualizerSettings.maxGain,
                label: "Band \(index + 1) gain",
                step: 0.5,
                valueText: { gain in EqualizerFormat.gain(gain) }
            )
            .disabled(!hasGain)
            .allowsHitTesting(hasGain)
            .opacity(hasGain ? 1 : LithicAlpha.disabled)
            .accessibilityValue(Text(hasGain ? EqualizerFormat.gain(currentBand.gain) : "No gain"))
        }
    }
}

// MARK: - Save as preset prompt

/// A request to name and save the current curve. `onSave` receives the trimmed
/// name and may throw a storage error (a built-in name, blocked preset data);
/// the prompt shows that message inline and stays open. `onSaved` runs after
/// the prompt closes on success.
struct EqualizerSavePrompt: Identifiable {
    let id: UUID
    let onSave: (String) throws -> Void
    let onSaved: () -> Void

    init(onSave: @escaping (String) throws -> Void, onSaved: @escaping () -> Void) {
        self.id = UUID()
        self.onSave = onSave
        self.onSaved = onSaved
    }
}

/// The Lithic prompt for saving a preset: `stone4` plane cut 8 with a vein
/// hairline over the scrim, the title in `section`, the body in `body` `fg2`,
/// a mono "Preset name" label over a field cut 8, an inline error line, then
/// Cancel and a gold Save plaque. A press on the scrim cancels; the keyboard's
/// return key saves; the field focuses as the dialog lands.
struct EqualizerSavePromptView: View {
    let prompt: EqualizerSavePrompt
    let onDismiss: () -> Void

    @Environment(\.lithicTheme) private var theme
    @FocusState private var focused: Bool
    @State private var name = ""
    @State private var errorMessage: String?

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            theme.colors.scrim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                LithicText("Save as preset", role: .section, color: theme.colors.fg)
                    .accessibilityAddTraits(.isHeader)
                LithicText(
                    "Keep this curve in the preset list, under a name you choose.",
                    role: .body,
                    color: theme.colors.fg2
                )
                .padding(.top, LithicMetrics.dialogTitleGap)
                .fixedSize(horizontal: false, vertical: true)

                LithicText(
                    "Preset name",
                    role: .monoSm,
                    color: theme.colors.fg3,
                    tracking: 1.2,
                    uppercase: true,
                    lineLimit: 1
                )
                .padding(.top, LithicMetrics.dialogActionsGap)

                field
                    .padding(.top, 8)

                if let errorMessage {
                    LithicText(errorMessage, role: .detail, color: theme.colors.jasper)
                        .padding(.top, 8)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Text("Error: \(errorMessage)"))
                }

                HStack(spacing: LithicMetrics.dialogActionGap) {
                    Button("Cancel") {
                        onDismiss()
                    }
                    .buttonStyle(LithicPlaqueButtonStyle(tier: .quiet, size: .small))
                    Button("Save") {
                        save()
                    }
                    .buttonStyle(LithicPlaqueButtonStyle(tier: .gold, size: .small))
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

    private var field: some View {
        TextField(
            "",
            text: $name,
            prompt: Text("My headphones").foregroundStyle(theme.colors.fg3)
        )
        .lithicType(.body)
        .foregroundStyle(theme.colors.fg)
        .focused($focused)
        .submitLabel(.done)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.words)
        .onSubmit { save() }
        .onChange(of: name) { _, _ in
            if errorMessage != nil {
                errorMessage = nil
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
        .accessibilityLabel(Text("Preset name"))
    }

    /// Lets the dialog land before raising the keyboard, so the focus request
    /// is not dropped while the overlay is still being added.
    @MainActor
    private func focusField() async {
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        focused = true
    }

    @MainActor
    private func save() {
        let value = trimmed
        guard !value.isEmpty else {
            errorMessage = "Name the preset first."
            return
        }
        do {
            try prompt.onSave(value)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        onDismiss()
        prompt.onSaved()
    }
}
