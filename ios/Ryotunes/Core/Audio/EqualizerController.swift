import AVFoundation
import Foundation
import Observation

/// Owns the equalizer settings, persists them to `equalizer_json` and keeps
/// the processing-tap snapshot in sync for live edits.
///
/// Storage matches the daemon: `{"version":1,"active":{...}}` where `active` is
/// the Go `model.Equalizer` shape. A missing, corrupt or unsupported-version
/// row reads as `.flat` in memory and is never rewritten until the next user
/// edit. User presets live under `equalizer_presets_json`; when that key is
/// present but unreadable, preset writes are blocked and the raw value is left
/// untouched. Every mutation normalizes, persists and publishes a fresh
/// snapshot.
@MainActor
@Observable
final class EqualizerController {

    /// The live equalizer settings.
    private(set) var settings: EqualizerSettings

    /// Listener-saved presets in insertion order.
    private(set) var userPresets: [EqualizerPreset]

    /// True when `equalizer_presets_json` exists but could not be decoded;
    /// preset writes throw `.presetsUnsupported` and leave the key untouched.
    private(set) var presetsBlocked: Bool

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let tapState: EqualizerTapState

    // MARK: Init

    init(settings store: SettingsStore) {
        self.store = store
        let raw = store.string(EqualizerStorage.key)
        let loaded = EqualizerStorage.decode(raw) ?? .flat
        self.settings = loaded
        self.tapState = EqualizerTapState(settings: loaded)

        let presetsRaw = store.string(EqualizerStorage.presetsKey)
        if let presetsRaw {
            if let decoded = EqualizerStorage.decodePresets(presetsRaw) {
                self.userPresets = decoded
                self.presetsBlocked = false
            } else {
                self.userPresets = []
                self.presetsBlocked = true
            }
        } else {
            self.userPresets = []
            self.presetsBlocked = false
        }
    }

    // MARK: Presets

    /// Built-in presets followed by the listener's saved presets.
    var presets: [EqualizerPreset] {
        EqualizerSettings.builtInPresets + userPresets
    }

    /// Applies a built-in or user preset by name (case-insensitive), keeping
    /// `enabled`. The preset's canonical name is stored in `settings.preset`.
    /// Unknown names are a no-op.
    func applyPreset(_ name: String) {
        guard let preset = presets.first(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) else {
            return
        }
        var next = settings
        next.apply(preset)
        commit(next)
    }

    /// Saves the current curve as a user preset, upserting by case-insensitive
    /// name (replacing in place or appending).
    func savePreset(named name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try validatePresetName(trimmed)
        if presetsBlocked {
            throw EqualizerStorageError.presetsUnsupported
        }
        let normalized = settings.normalized()
        let preset = EqualizerPreset(
            name: trimmed,
            preamp: normalized.preamp,
            bands: normalized.bands,
            builtin: false
        )
        let nextUserPresets = upsert(preset, in: userPresets)
        var nextSettings = normalized
        nextSettings.preset = trimmed
        let committed = nextSettings.normalized()
        settings = committed
        tapState.update(with: committed)
        persist(committed)
        userPresets = nextUserPresets
        persistPresets(nextUserPresets)
    }

    /// Deletes a user preset. If it is the active preset name, clears
    /// `settings.preset` without touching preamp, bands or `enabled`.
    func deletePreset(named name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try validatePresetName(trimmed)
        if presetsBlocked {
            throw EqualizerStorageError.presetsUnsupported
        }
        guard let index = userPresets.firstIndex(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) else {
            throw EqualizerStorageError.presetNotFound(trimmed)
        }
        var nextUserPresets = userPresets
        nextUserPresets.remove(at: index)
        userPresets = nextUserPresets
        persistPresets(nextUserPresets)
        if settings.preset.caseInsensitiveCompare(trimmed) == .orderedSame {
            var next = settings
            next.preset = ""
            let committed = next.normalized()
            settings = committed
            tapState.update(with: committed)
            persist(committed)
        }
    }

    /// Imports an Equalizer APO / AutoEQ profile. Optionally saves it as a
    /// user preset and sets it as the active preset name.
    @discardableResult
    func importProfile(
        _ text: String,
        name: String? = nil
    ) throws -> ParsedEqualizerProfile {
        let parsed = try EqualizerProfileParser.parse(text)
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            try validatePresetName(trimmed)
        }
        if presetsBlocked {
            throw EqualizerStorageError.presetsUnsupported
        }
        let candidate = EqualizerSettings(
            enabled: true,
            preamp: parsed.preamp,
            preset: trimmed,
            bands: parsed.bands
        ).normalized()
        var nextUserPresets = userPresets
        if !trimmed.isEmpty {
            let preset = EqualizerPreset(
                name: trimmed,
                preamp: candidate.preamp,
                bands: candidate.bands,
                builtin: false
            )
            nextUserPresets = upsert(preset, in: userPresets)
        }
        settings = candidate
        tapState.update(with: candidate)
        persist(candidate)
        if !trimmed.isEmpty {
            userPresets = nextUserPresets
            persistPresets(nextUserPresets)
        }
        return parsed
    }

    /// Writes the active curve as a stable Equalizer APO profile.
    func exportProfile() -> String {
        EqualizerProfileParser.format(
            preamp: settings.preamp,
            bands: settings.bands
        )
    }

    // MARK: Mutations

    /// Enables or bypasses the equalizer, keeping the current curve and preset
    /// name.
    func setEnabled(_ enabled: Bool) {
        var next = settings
        next.enabled = enabled
        commit(next)
    }

    /// Edits one band's gain. Clamped by normalization; any manual band edit
    /// clears `preset` to `""` (Go client behavior).
    func setBandGain(at index: Int, to gain: Double) {
        guard settings.bands.indices.contains(index) else { return }
        var next = settings
        next.bands[index].gain = gain
        next.preset = ""
        commit(next)
    }

    /// Edits the preamp. Clamped by normalization; clears `preset` to `""`.
    func setPreamp(_ preamp: Double) {
        var next = settings
        next.preamp = preamp
        next.preset = ""
        commit(next)
    }

    /// Restores the bypassed five-band Flat curve, persisted and live.
    func reset() {
        commit(.flat)
    }

    // MARK: Band editor

    /// Adds a `.peak` band at the geometric midpoint of the widest ratio gap
    /// among `[20] + band frequencies + [20000]`, rounded to an integer Hz.
    /// No-op at 20 bands.
    func addBand() {
        guard settings.bands.count < EqualizerSettings.maxBands else { return }
        let points = (
            [EqualizerSettings.minFrequency]
                + settings.bands.map { $0.frequency }
                + [EqualizerSettings.maxFrequency]
        ).sorted()
        var bestRatio = -1.0
        var bestMidpoint = 1000.0
        if points.count >= 2 {
            for index in 0..<(points.count - 1) {
                let low = points[index]
                let high = points[index + 1]
                guard low > 0 else { continue }
                let ratio = high / low
                if ratio > bestRatio {
                    bestRatio = ratio
                    bestMidpoint = sqrt(low * high)
                }
            }
        }
        let frequency = min(
            EqualizerSettings.maxFrequency,
            max(EqualizerSettings.minFrequency, bestMidpoint.rounded())
        )
        let band = EQBand(
            type: .peak,
            frequency: frequency,
            gain: 0,
            q: 1,
            enabled: true
        )
        var next = settings
        let insertionIndex = next.bands.firstIndex(where: {
            $0.frequency > frequency
        }) ?? next.bands.count
        next.bands.insert(band, at: insertionIndex)
        next.preset = ""
        commit(next)
    }

    /// Removes the band at `index`; out-of-range indices are a no-op.
    func removeBand(at index: Int) {
        guard settings.bands.indices.contains(index) else { return }
        var next = settings
        next.bands.remove(at: index)
        next.preset = ""
        commit(next)
    }

    /// Changes the band's shape; clears `preset`.
    func setBandType(at index: Int, to type: EQBandType) {
        guard settings.bands.indices.contains(index) else { return }
        var next = settings
        next.bands[index].type = type
        next.preset = ""
        commit(next)
    }

    /// Changes the band's frequency (clamped by normalization); clears `preset`.
    func setBandFrequency(at index: Int, to frequency: Double) {
        guard settings.bands.indices.contains(index) else { return }
        var next = settings
        next.bands[index].frequency = frequency
        next.preset = ""
        commit(next)
    }

    /// Changes the band's Q (clamped by normalization); clears `preset`.
    func setBandQ(at index: Int, to q: Double) {
        guard settings.bands.indices.contains(index) else { return }
        var next = settings
        next.bands[index].q = q
        next.preset = ""
        commit(next)
    }

    /// Enables or disables the band; clears `preset`.
    func setBandEnabled(at index: Int, _ enabled: Bool) {
        guard settings.bands.indices.contains(index) else { return }
        var next = settings
        next.bands[index].enabled = enabled
        next.preset = ""
        commit(next)
    }

    // MARK: Tap

    /// Attaches the processing tap to a progressive/local `AVPlayerItem`.
    /// No-op for HLS items (asset URL path extension `m3u8`). Safe to call
    /// whenever an item is created, enqueued or rebuilt; live setting changes
    /// need no reattach.
    func attach(to item: AVPlayerItem) {
        EqualizerTap.attach(to: item, state: tapState)
    }

    // MARK: Testing support

    /// The snapshot currently published to the processing tap.
    var currentSnapshot: EqualizerSnapshot {
        tapState.current()
    }

    // MARK: Private

    private func validatePresetName(_ name: String) throws {
        if name.isEmpty {
            throw EqualizerStorageError.presetNameEmpty
        }
        if EqualizerSettings.builtInPresets.contains(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) {
            throw EqualizerStorageError.builtinPreset(name)
        }
    }

    private func upsert(
        _ preset: EqualizerPreset,
        in presets: [EqualizerPreset]
    ) -> [EqualizerPreset] {
        var out = presets
        if let index = out.firstIndex(where: {
            $0.name.caseInsensitiveCompare(preset.name) == .orderedSame
        }) {
            out[index] = preset
        } else {
            out.append(preset)
        }
        return out
    }

    private func commit(_ candidate: EqualizerSettings) {
        let normalized = candidate.normalized()
        settings = normalized
        tapState.update(with: normalized)
        persist(normalized)
    }

    private func persist(_ settings: EqualizerSettings) {
        guard let raw = EqualizerStorage.encode(settings) else { return }
        try? store.set(raw, for: EqualizerStorage.key)
    }

    private func persistPresets(_ presets: [EqualizerPreset]) {
        guard !presetsBlocked else { return }
        guard let raw = EqualizerStorage.encodePresets(presets) else { return }
        try? store.set(raw, for: EqualizerStorage.presetsKey)
    }
}
