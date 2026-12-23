import Foundation

// MARK: - Band shape

/// The shape of one parametric equalizer band.
///
/// Raw values match Go's `model.EQBandType` strings so the persisted
/// `equalizer_json` row is shared with the daemon (docs/PERSISTENCE.md).
enum EQBandType: String, Codable, Sendable, CaseIterable {
    case peak
    case lowShelf = "lowshelf"
    case highShelf = "highshelf"
    case lowPass = "lowpass"
    case highPass = "highpass"
    case notch
    case bandPass = "bandpass"
}

// MARK: - Band

/// One parametric filter: its shape, centre or corner frequency in Hz, gain in
/// dB (ignored by the pass, notch and band-pass shapes) and Q.
///
/// Mirrors Go's `model.EQBand` JSON shape. Decoding maps an unknown type to
/// `.peak` (Go's `eq.Normalize` fallback) and uses Go's zero values for absent
/// numeric fields so a partially populated band normalizes the same way.
struct EQBand: Codable, Sendable, Equatable {
    var type: EQBandType
    var frequency: Double
    var gain: Double
    var q: Double
    var enabled: Bool

    init(type: EQBandType, frequency: Double, gain: Double, q: Double, enabled: Bool) {
        self.type = type
        self.frequency = frequency
        self.gain = gain
        self.q = q
        self.enabled = enabled
    }

    /// Whether the band's shape uses its gain.
    var hasGain: Bool {
        switch type {
        case .peak, .lowShelf, .highShelf:
            return true
        case .lowPass, .highPass, .notch, .bandPass:
            return false
        }
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case type, frequency, gain, q, enabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawType = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        self.type = EQBandType(rawValue: rawType) ?? .peak
        self.frequency = try container.decodeIfPresent(Double.self, forKey: .frequency) ?? 0
        self.gain = try container.decodeIfPresent(Double.self, forKey: .gain) ?? 0
        self.q = try container.decodeIfPresent(Double.self, forKey: .q) ?? 0
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type.rawValue, forKey: .type)
        try container.encode(frequency, forKey: .frequency)
        try container.encode(gain, forKey: .gain)
        try container.encode(q, forKey: .q)
        try container.encode(enabled, forKey: .enabled)
    }
}

// MARK: - Preset

/// A named equalizer curve: one of the factory presets or a listener-saved
/// curve. Mirrors Go's `model.EQPreset` JSON shape; `builtin` is encoded only
/// when true, matching `json:"builtin,omitempty"`.
struct EqualizerPreset: Sendable, Equatable, Codable {
    let name: String
    let preamp: Double
    let bands: [EQBand]
    let builtin: Bool

    var isBuiltin: Bool { builtin }

    init(name: String, preamp: Double, bands: [EQBand], builtin: Bool = false) {
        self.name = name
        self.preamp = preamp
        self.bands = bands
        self.builtin = builtin
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case name, builtin, preamp, bands
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.builtin = try container.decodeIfPresent(Bool.self, forKey: .builtin) ?? false
        self.preamp = try container.decodeIfPresent(Double.self, forKey: .preamp) ?? 0
        self.bands = try container.decodeIfPresent([EQBand].self, forKey: .bands) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        if builtin {
            try container.encode(true, forKey: .builtin)
        }
        try container.encode(preamp, forKey: .preamp)
        try container.encode(bands, forKey: .bands)
    }
}

// MARK: - Settings

/// The complete parametric equalizer: up to 20 bands after a preamp.
///
/// Mirrors Go's `model.Equalizer` JSON shape. `preset` is omitted from encoded
/// JSON when empty, matching the daemon's `json:"preset,omitempty"` tag, and is
/// read as `""` when absent.
struct EqualizerSettings: Codable, Sendable, Equatable {

    // MARK: Limits (Go internal/model/equalizer.go)

    static let maxBands = 20
    static let minFrequency = 20.0
    static let maxFrequency = 20000.0
    static let minGain = -12.0
    static let maxGain = 12.0
    static let minQ = 0.1
    static let maxQ = 18.0
    static let minPreamp = -24.0
    static let maxPreamp = 12.0

    // MARK: Stored properties

    var enabled: Bool
    var preamp: Double
    var preset: String
    var bands: [EQBand]

    init(enabled: Bool, preamp: Double, preset: String, bands: [EQBand]) {
        self.enabled = enabled
        self.preamp = preamp
        self.preset = preset
        self.bands = bands
    }

    // MARK: Default

    /// Go `eq.Default()`: the bypassed five-band curve used by a new
    /// installation.
    static let flat = EqualizerSettings(
        enabled: false,
        preamp: 0,
        preset: "Flat",
        bands: [
            EQBand(type: .lowShelf, frequency: 60, gain: 0, q: 0.707, enabled: true),
            EQBand(type: .peak, frequency: 250, gain: 0, q: 1, enabled: true),
            EQBand(type: .peak, frequency: 1000, gain: 0, q: 1, enabled: true),
            EQBand(type: .peak, frequency: 4000, gain: 0, q: 1, enabled: true),
            EQBand(type: .highShelf, frequency: 12000, gain: 0, q: 0.707, enabled: true)
        ]
    )

    // MARK: Normalization

    /// Go `eq.Normalize`: returns a finite equalizer within the model's limits.
    /// Clamps frequency to 20...20000 Hz, gain to -12...12 dB, Q to 0.1...18
    /// and preamp to -24...+12 dB; non-finite values fall back to Go's
    /// `finiteOr` defaults (preamp 0, frequency 1000, gain 0, Q 1). Caps the
    /// band list at 20, trims the preset name and preserves enabled flags.
    func normalized() -> EqualizerSettings {
        var out = self
        out.preamp = Self.clamp(Self.finiteOr(preamp, 0), Self.minPreamp, Self.maxPreamp)
        out.preset = preset.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = min(bands.count, Self.maxBands)
        out.bands = bands.prefix(count).map { raw in
            EQBand(
                type: raw.type,
                frequency: Self.clamp(
                    Self.finiteOr(raw.frequency, 1000),
                    Self.minFrequency,
                    Self.maxFrequency
                ),
                gain: Self.clamp(Self.finiteOr(raw.gain, 0), Self.minGain, Self.maxGain),
                q: Self.clamp(Self.finiteOr(raw.q, 1), Self.minQ, Self.maxQ),
                enabled: raw.enabled
            )
        }
        return out
    }

    // MARK: Applying presets

    /// Copies the preset's preamp, bands and name. Preserves `enabled`.
    mutating func apply(_ preset: EqualizerPreset) {
        preamp = preset.preamp
        bands = preset.bands
        self.preset = preset.name
    }

    /// Applies the built-in preset whose name matches `name` case-insensitively
    /// (Go `eq.IsBuiltin` uses `strings.EqualFold`). Returns `true` when a
    /// preset was applied and `false` when the name is unknown (no-op).
    @discardableResult
    mutating func applyPreset(named name: String) -> Bool {
        guard let preset = EqualizerSettings.builtInPresets.first(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) else {
            return false
        }
        apply(preset)
        return true
    }

    // MARK: Helpers

    private static func finiteOr(_ value: Double, _ fallback: Double) -> Double {
        value.isFinite ? value : fallback
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        max(low, min(high, value))
    }
}

// MARK: - Codable (Go-compatible)

extension EqualizerSettings {
    private enum CodingKeys: String, CodingKey {
        case enabled, preamp, bands, preset
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.preamp = try container.decodeIfPresent(Double.self, forKey: .preamp) ?? 0
        self.bands = try container.decodeIfPresent([EQBand].self, forKey: .bands) ?? []
        self.preset = try container.decodeIfPresent(String.self, forKey: .preset) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(preamp, forKey: .preamp)
        try container.encode(bands, forKey: .bands)
        if !preset.isEmpty {
            try container.encode(preset, forKey: .preset)
        }
    }
}

// MARK: - Built-in presets (Go internal/eq/presets.go)

extension EqualizerSettings {

    /// The ten factory curves from Go's `internal/eq/presets.go`, in order.
    /// Preamp headroom is computed with `EqualizerDSP.curveHeadroom` exactly as
    /// the daemon computes it (never hardcoded).
    static let builtInPresets: [EqualizerPreset] = makeBuiltInPresets()

    private static func makeBuiltInPresets() -> [EqualizerPreset] {
        let raw: [(name: String, bands: [EQBand])] = [
            ("Flat", [
                band(.lowShelf, 60, 0, 0.707),
                band(.peak, 250, 0, 1),
                band(.peak, 1000, 0, 1),
                band(.peak, 4000, 0, 1),
                band(.highShelf, 12000, 0, 0.707)
            ]),
            ("Bass boost", [
                band(.lowShelf, 60, 6, 0.707),
                band(.peak, 150, 4, 1),
                band(.peak, 400, 1, 1),
                band(.peak, 1000, 0, 1),
                band(.highShelf, 12000, 0, 0.707)
            ]),
            ("Bass reducer", [
                band(.lowShelf, 60, -6, 0.707),
                band(.peak, 150, -4, 1),
                band(.peak, 400, -1, 1),
                band(.peak, 1000, 0, 1),
                band(.highShelf, 12000, 0, 0.707)
            ]),
            ("Treble boost", [
                band(.lowShelf, 60, 0, 0.707),
                band(.peak, 1000, 0, 1),
                band(.peak, 4000, 3, 1),
                band(.peak, 8000, 5, 1),
                band(.highShelf, 12000, 6, 0.707)
            ]),
            ("Vocal", [
                band(.lowShelf, 80, -2, 0.707),
                band(.peak, 250, 1, 1),
                band(.peak, 1500, 4, 1.2),
                band(.peak, 4000, 3, 1),
                band(.highShelf, 12000, 1, 0.707)
            ]),
            ("Loudness", [
                band(.lowShelf, 60, 5, 0.707),
                band(.peak, 400, 2, 1),
                band(.peak, 1000, -1, 1),
                band(.peak, 4000, 2, 1),
                band(.highShelf, 12000, 5, 0.707)
            ]),
            ("V-shape", [
                band(.lowShelf, 70, 5, 0.707),
                band(.peak, 250, 2, 1),
                band(.peak, 1000, -3, 1),
                band(.peak, 4000, 2, 1),
                band(.highShelf, 11000, 5, 0.707)
            ]),
            ("Acoustic", [
                band(.lowShelf, 80, 2, 0.707),
                band(.peak, 300, -1, 1),
                band(.peak, 1200, 2, 1),
                band(.peak, 5000, 2, 1),
                band(.highShelf, 12000, 1, 0.707)
            ]),
            ("Electronic", [
                band(.lowShelf, 60, 4, 0.707),
                band(.peak, 500, -1, 1),
                band(.peak, 2000, 2, 1),
                band(.peak, 7000, 4, 1),
                band(.highShelf, 14000, 2, 0.707)
            ]),
            ("Speech", [
                band(.highPass, 70, 0, 0.707),
                band(.peak, 180, -3, 1),
                band(.peak, 1200, 4, 1),
                band(.peak, 3500, 3, 1),
                band(.lowPass, 14000, 0, 0.707)
            ])
        ]
        return raw.map { item in
            EqualizerPreset(
                name: item.name,
                preamp: EqualizerDSP.curveHeadroom(bands: item.bands),
                bands: item.bands,
                builtin: true
            )
        }
    }

    private static func band(
        _ type: EQBandType,
        _ frequency: Double,
        _ gain: Double,
        _ q: Double
    ) -> EQBand {
        EQBand(type: type, frequency: frequency, gain: gain, q: q, enabled: true)
    }
}

// MARK: - Persisted wrapper

/// Versioned storage format for `equalizer_json`, matching the daemon's
/// `persistedEqualizer` (`{"version":1,"active":{...}}`).
///
/// Any read problem — missing key, corrupt JSON, wrong version, invalid shape —
/// decodes as `nil`; callers fall back to `.flat` in memory and never write the
/// raw value back until the next user edit.
enum EqualizerStorage {
    static let key = "equalizer_json"
    static let presetsKey = "equalizer_presets_json"
    static let version = 1

    private struct Envelope: Codable {
        let version: Int
        let active: EqualizerSettings
    }

    private struct PresetsEnvelope: Codable {
        let version: Int
        let presets: [EqualizerPreset]

        init(version: Int, presets: [EqualizerPreset]) {
            self.version = version
            self.presets = presets
        }

        private enum CodingKeys: String, CodingKey {
            case version, presets
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.version = try container.decode(Int.self, forKey: .version)
            self.presets = try container.decodeIfPresent([EqualizerPreset].self, forKey: .presets) ?? []
        }
    }

    static func decode(_ raw: String?) -> EqualizerSettings? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.version == version else {
            return nil
        }
        return envelope.active.normalized()
    }

    static func encode(_ settings: EqualizerSettings) -> String? {
        let envelope = Envelope(version: version, active: settings.normalized())
        guard let data = try? JSONEncoder().encode(envelope) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Decodes `equalizer_presets_json`. Missing, corrupt or unsupported-version
    /// data returns `nil`; valid envelopes normalize user presets the same way
    /// Go's `normalizeUserPresets` does (trim, reject empty/built-in names,
    /// clamp preamp/bands, drop duplicates keeping the last in first position).
    static func decodePresets(_ raw: String?) -> [EqualizerPreset]? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        guard let envelope = try? JSONDecoder().decode(PresetsEnvelope.self, from: data),
              envelope.version == version else {
            return nil
        }
        return normalizeUserPresets(envelope.presets)
    }

    static func encodePresets(_ presets: [EqualizerPreset]) -> String? {
        let envelope = PresetsEnvelope(
            version: version,
            presets: normalizeUserPresets(presets)
        )
        guard let data = try? JSONEncoder().encode(envelope) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func normalizeUserPresets(_ presets: [EqualizerPreset]) -> [EqualizerPreset] {
        var out: [EqualizerPreset] = []
        for raw in presets {
            let name = raw.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  !EqualizerSettings.builtInPresets.contains(where: {
                      $0.name.caseInsensitiveCompare(name) == .orderedSame
                  }) else {
                continue
            }
            let normalized = EqualizerSettings(
                enabled: false,
                preamp: raw.preamp,
                preset: "",
                bands: raw.bands
            ).normalized()
            let preset = EqualizerPreset(
                name: name,
                preamp: normalized.preamp,
                bands: normalized.bands,
                builtin: false
            )
            if let index = out.firstIndex(where: {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
            }) {
                out[index] = preset
            } else {
                out.append(preset)
            }
        }
        return out
    }
}

// MARK: - Preset errors

/// Preset/profile errors matching the daemon's user-facing copy.
enum EqualizerStorageError: Error, LocalizedError, Equatable, Sendable {
    case presetNameEmpty
    case builtinPreset(String)
    case presetNotFound(String)
    case presetsUnsupported
    case profileInvalid(String)

    var errorDescription: String? {
        switch self {
        case .presetNameEmpty:
            return "Equalizer preset name cannot be empty."
        case .builtinPreset(let name):
            return "Equalizer preset “\(name)” is built in and cannot be changed."
        case .presetNotFound(let name):
            return "Equalizer preset “\(name)” was not found."
        case .presetsUnsupported:
            return "Stored equalizer preset data is unsupported and was left untouched."
        case .profileInvalid(let message):
            return message
        }
    }
}
