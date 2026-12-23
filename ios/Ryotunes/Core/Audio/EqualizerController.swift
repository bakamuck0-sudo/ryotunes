import AVFoundation
import Foundation
import Observation

/// Owns the equalizer settings, persists them to `equalizer_json` and keeps
/// the processing-tap snapshot in sync for live edits.
///
/// Storage matches the daemon: `{"version":1,"active":{...}}` where `active` is
/// the Go `model.Equalizer` shape. A missing, corrupt or unsupported-version
/// row reads as `.flat` in memory and is never rewritten until the next user
/// edit. Every mutation normalizes, persists and publishes a fresh snapshot.
@MainActor
@Observable
final class EqualizerController {

    /// The live equalizer settings.
    private(set) var settings: EqualizerSettings

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let tapState: EqualizerTapState

    // MARK: Init

    init(settings store: SettingsStore) {
        self.store = store
        let raw = store.string(EqualizerStorage.key)
        let loaded = EqualizerStorage.decode(raw) ?? .flat
        self.settings = loaded
        self.tapState = EqualizerTapState(settings: loaded)
    }

    // MARK: Mutations

    /// Enables or bypasses the equalizer, keeping the current curve and preset
    /// name.
    func setEnabled(_ enabled: Bool) {
        var next = settings
        next.enabled = enabled
        commit(next)
    }

    /// Applies a built-in preset by name (case-insensitive), keeping `enabled`.
    /// Unknown names are a no-op.
    func applyPreset(_ name: String) {
        var next = settings
        guard next.applyPreset(named: name) else { return }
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
}
