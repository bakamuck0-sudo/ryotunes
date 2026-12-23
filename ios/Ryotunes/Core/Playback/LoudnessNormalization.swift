import Foundation

/// YouTube loudness normalization (mirrors Go `loudnessGain` in
/// `internal/player/audio.go` and the iOS effective-volume rule).
///
/// YouTube Music reports integrated loudness (`loudnessDb`) per stream. A
/// track louder than the ~14 LUFS reference is attenuated so tracks play at a
/// comparable level; quieter tracks are never boosted.
enum LoudnessNormalization {

    /// Attenuation in dB to apply for a provider-reported loudness, or nil
    /// when no attenuation is needed.
    ///
    /// Mirrors Go `loudnessGain`:
    /// - nil / NaN / ±Inf → nil
    /// - `gain = -7 - (loudness - 14)`
    /// - `gain >= -0.05` → nil (never boost or apply a negligible cut)
    /// - clamp to at least -24 dB
    static func gainDB(for loudnessDB: Double?) -> Double? {
        guard let loudnessDB, loudnessDB.isFinite else { return nil }
        var gain = -7 - (loudnessDB - 14)
        if gain >= -0.05 { return nil }
        gain = max(gain, -24)
        return gain
    }

    /// Applies a dB gain to a base volume (0...1). The base is clamped first;
    /// nil (or non-finite) gain returns the clamped base; otherwise the
    /// linear amplitude ratio `pow(10, gain / 20)` scales it, clamped 0...1.
    static func effectiveVolume(base: Double, gainDB: Double?) -> Double {
        let finiteBase = base.isFinite ? base : 0
        let clamped = min(max(finiteBase, 0), 1)
        guard let gainDB, gainDB.isFinite else { return clamped }
        let scaled = clamped * pow(10, gainDB / 20)
        guard scaled.isFinite else { return 0 }
        return min(max(scaled, 0), 1)
    }
}
