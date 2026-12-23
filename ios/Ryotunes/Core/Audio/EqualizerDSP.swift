import Foundation

// MARK: - Biquad coefficients

/// One RBJ cookbook biquad section normalized by `a0`.
///
/// The transfer function is
/// `H(z) = (b0 + b1 z^-1 + b2 z^-2) / (1 + a1 z^-1 + a2 z^-2)`, the same form
/// Go's `internal/eq/response.go` uses for the drawn curve and FFmpeg's
/// equalizer/shelf/pass/bandreject/bandpass filters.
struct BiquadCoefficients: Equatable, Sendable {
    let b0: Double
    let b1: Double
    let b2: Double
    let a1: Double
    let a2: Double

    /// Identity section.
    static let passthrough = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    /// The five-double layout expected by Accelerate's `vDSP_biquad`.
    ///
    /// `vDSP_biquad` implements
    /// `y[n] = b0 x[n] + b1 x[n-1] + b2 x[n-2] - a1 y[n-1] - a2 y[n-2]`
    /// (it negates the two feedback coefficients internally), so the RBJ
    /// denominator coefficients `a1`/`a2` are passed through unchanged.
    var vDSP: [Double] { [b0, b1, b2, a1, a2] }
}

// MARK: - EqualizerDSP

/// Pure, testable equalizer math ported from Go's `internal/eq/response.go`:
/// RBJ biquad coefficient computation for all seven band types, magnitude
/// response, preamp gain and the preset `curveHeadroom` calculation.
enum EqualizerDSP {

    /// The sample rate Go's drawn response assumes.
    static let referenceSampleRate: Double = 48000

    /// Keeps a notch's centre finite on the drawn curve.
    static let floorDb: Double = -120

    // MARK: Coefficients

    /// Computes a band's normalized RBJ biquad coefficients at `sampleRate`.
    /// Returns `nil` when the band cannot be realized (non-positive frequency
    /// or Q, non-positive sample rate, or frequency at/above Nyquist), matching
    /// Go's `coefficients` guard.
    static func coefficients(
        for band: EQBand,
        sampleRate: Double = referenceSampleRate
    ) -> BiquadCoefficients? {
        guard band.frequency > 0,
              band.q > 0,
              sampleRate > 0,
              band.frequency < sampleRate / 2 else {
            return nil
        }
        let w0 = 2 * Double.pi * band.frequency / sampleRate
        let c = cos(w0)
        let s = sin(w0)
        let alpha = s / (2 * band.q)
        let a = pow(10, band.gain / 40)

        var b0 = 0.0
        var b1 = 0.0
        var b2 = 0.0
        var a0 = 1.0
        var a1 = 0.0
        var a2 = 0.0

        switch band.type {
        case .peak:
            b0 = 1 + alpha * a
            b1 = -2 * c
            b2 = 1 - alpha * a
            a0 = 1 + alpha / a
            a1 = -2 * c
            a2 = 1 - alpha / a
        case .lowShelf:
            let beta = 2 * sqrt(a) * alpha
            b0 = a * ((a + 1) - (a - 1) * c + beta)
            b1 = 2 * a * ((a - 1) - (a + 1) * c)
            b2 = a * ((a + 1) - (a - 1) * c - beta)
            a0 = (a + 1) + (a - 1) * c + beta
            a1 = -2 * ((a - 1) + (a + 1) * c)
            a2 = (a + 1) + (a - 1) * c - beta
        case .highShelf:
            let beta = 2 * sqrt(a) * alpha
            b0 = a * ((a + 1) + (a - 1) * c + beta)
            b1 = -2 * a * ((a - 1) + (a + 1) * c)
            b2 = a * ((a + 1) + (a - 1) * c - beta)
            a0 = (a + 1) - (a - 1) * c + beta
            a1 = 2 * ((a - 1) - (a + 1) * c)
            a2 = (a + 1) - (a - 1) * c - beta
        case .lowPass:
            b0 = (1 - c) / 2
            b1 = 1 - c
            b2 = (1 - c) / 2
            a0 = 1 + alpha
            a1 = -2 * c
            a2 = 1 - alpha
        case .highPass:
            b0 = (1 + c) / 2
            b1 = -(1 + c)
            b2 = (1 + c) / 2
            a0 = 1 + alpha
            a1 = -2 * c
            a2 = 1 - alpha
        case .notch:
            b0 = 1
            b1 = -2 * c
            b2 = 1
            a0 = 1 + alpha
            a1 = -2 * c
            a2 = 1 - alpha
        case .bandPass:
            b0 = alpha
            b1 = 0
            b2 = -alpha
            a0 = 1 + alpha
            a1 = -2 * c
            a2 = 1 - alpha
        }

        guard a0 != 0 else { return nil }
        return BiquadCoefficients(
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0
        )
    }

    // MARK: Magnitude response

    /// The section's gain in dB at `frequency`, floored at `floorDb` like Go's
    /// `biquad.gainDb`.
    static func gainDb(
        _ coefficients: BiquadCoefficients,
        at frequency: Double,
        sampleRate: Double = referenceSampleRate
    ) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let z1r = cos(-w)
        let z1i = sin(-w)
        let z2r = z1r * z1r - z1i * z1i
        let z2i = 2 * z1r * z1i

        let numeratorReal = coefficients.b0 + coefficients.b1 * z1r + coefficients.b2 * z2r
        let numeratorImag = coefficients.b1 * z1i + coefficients.b2 * z2i
        let denominatorReal = 1 + coefficients.a1 * z1r + coefficients.a2 * z2r
        let denominatorImag = coefficients.a1 * z1i + coefficients.a2 * z2i

        let numeratorMagnitude = hypot(numeratorReal, numeratorImag)
        let denominatorMagnitude = hypot(denominatorReal, denominatorImag)
        let magnitude: Double
        if denominatorMagnitude == 0 {
            magnitude = .nan
        } else {
            magnitude = numeratorMagnitude / denominatorMagnitude
        }
        guard magnitude > 0, !magnitude.isNaN else { return floorDb }
        return max(floorDb, 20 * log10(magnitude))
    }

    /// One band's gain in dB at `frequency`, enabled or not (Go
    /// `BandResponse`).
    static func bandResponse(
        _ band: EQBand,
        at frequency: Double,
        sampleRate: Double = referenceSampleRate
    ) -> Double {
        guard let coefficients = coefficients(for: band, sampleRate: sampleRate) else {
            return 0
        }
        return gainDb(coefficients, at: frequency, sampleRate: sampleRate)
    }

    /// Linear magnitude response of a single band at `frequency`.
    static func bandMagnitude(
        _ band: EQBand,
        at frequency: Double,
        sampleRate: Double = referenceSampleRate
    ) -> Double {
        pow(10, bandResponse(band, at: frequency, sampleRate: sampleRate) / 20)
    }

    /// The summed response in dB of the enabled bands plus the preamp at each
    /// frequency (Go `Curve`). Does not consult `EqualizerSettings.enabled`.
    static func curve(
        preamp: Double,
        bands: [EQBand],
        frequencies: [Double],
        sampleRate: Double = referenceSampleRate
    ) -> [Double] {
        var out = [Double](repeating: preamp, count: frequencies.count)
        for band in bands where band.enabled {
            guard let coefficients = coefficients(for: band, sampleRate: sampleRate) else {
                continue
            }
            for index in frequencies.indices {
                out[index] += gainDb(
                    coefficients,
                    at: frequencies[index],
                    sampleRate: sampleRate
                )
            }
        }
        return out
    }

    /// Summed response in dB of the preamp and enabled bands at one frequency.
    static func curveDb(
        preamp: Double,
        bands: [EQBand],
        at frequency: Double,
        sampleRate: Double = referenceSampleRate
    ) -> Double {
        var value = preamp
        for band in bands where band.enabled {
            guard let coefficients = coefficients(for: band, sampleRate: sampleRate) else {
                continue
            }
            value += gainDb(coefficients, at: frequency, sampleRate: sampleRate)
        }
        return value
    }

    /// Linear magnitude of the complete settings curve at `frequency`.
    /// Returns unity when the equalizer is disabled.
    static func magnitudeResponse(
        for settings: EqualizerSettings,
        at frequency: Double,
        sampleRate: Double = referenceSampleRate
    ) -> Double {
        guard settings.enabled else { return 1 }
        let db = curveDb(
            preamp: settings.preamp,
            bands: settings.bands,
            at: frequency,
            sampleRate: sampleRate
        )
        return pow(10, db / 20)
    }

    // MARK: Preamp and presets

    /// Linear preamp gain: `10^(preamp/20)`.
    static func linearPreamp(_ preamp: Double) -> Double {
        pow(10, preamp / 20)
    }

    /// `n` frequencies spaced evenly on a log axis from 20 Hz to 20 kHz
    /// (Go `LogFrequencies`).
    static func logFrequencies(_ count: Int) -> [Double] {
        guard count > 0 else { return [] }
        if count == 1 { return [EqualizerSettings.minFrequency] }
        let span = log(EqualizerSettings.maxFrequency / EqualizerSettings.minFrequency)
        return (0..<count).map { index in
            EqualizerSettings.minFrequency
                * exp(span * Double(index) / Double(count - 1))
        }
    }

    /// Go `curveHeadroom`: the preamp needed to keep the curve's peak at or
    /// below 0 dB, sampled at 2048 log-spaced frequencies at 48 kHz and
    /// clamped to -24...0 dB.
    static func curveHeadroom(bands: [EQBand]) -> Double {
        let values = curve(
            preamp: 0,
            bands: bands,
            frequencies: logFrequencies(2048)
        )
        var peak = 0.0
        for value in values {
            peak = max(peak, value)
        }
        if peak == 0 { return 0 }
        return max(EqualizerSettings.minPreamp, min(0, -peak))
    }

    // MARK: Filter chain

    /// The enabled bands that can be realized at `sampleRate`, capped at 20,
    /// in the order they are cascaded by the processing tap.
    static func sections(
        for settings: EqualizerSettings,
        sampleRate: Double = referenceSampleRate
    ) -> [BiquadCoefficients] {
        var result: [BiquadCoefficients] = []
        result.reserveCapacity(EqualizerSettings.maxBands)
        for band in settings.bands where band.enabled {
            guard result.count < EqualizerSettings.maxBands else { break }
            if let coefficients = coefficients(for: band, sampleRate: sampleRate) {
                result.append(coefficients)
            }
        }
        return result
    }
}
