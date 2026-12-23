import Foundation

// MARK: - Parsed profile

/// The result of reading an Equalizer APO / AutoEQ ParametricEQ profile.
struct ParsedEqualizerProfile: Equatable, Sendable {
    let preamp: Double
    let bands: [EQBand]
    let warnings: [String]
}

// MARK: - EqualizerProfileParser

/// Port of Go's `internal/eq/text.go`: reads Equalizer APO and AutoEQ
/// ParametricEQ text and writes a stable APO profile that `parse` can read
/// back without loss.
enum EqualizerProfileParser {

    // MARK: Patterns

    private static let preampLine = try! NSRegularExpression(
        pattern: #"(?i)^preamp\s*:\s*([^\s]+)\s*dB(?:\s.*)?$"#
    )
    private static let filterLine = try! NSRegularExpression(
        pattern: #"(?i)^filter(?:\s*\d+)?\s*:\s*(on|off)\s+([^\s]+)\s+(.*)$"#
    )
    private static let channelLine = try! NSRegularExpression(
        pattern: #"(?i)^channel\s*:\s*(.+)$"#
    )

    // MARK: Parse

    static func parse(_ text: String) throws -> ParsedEqualizerProfile {
        let body = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text

        var preamp = 0.0
        var bands: [EQBand] = []
        var warnings: [String] = []
        var lineNumber = 0
        var sawFilter = false
        var firstChannel = ""
        var skipChannel = false

        for rawLine in body.components(separatedBy: "\n") {
            lineNumber += 1
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if let mark = line.firstIndex(of: "#") {
                line = String(line[..<mark]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if line.isEmpty || line.hasPrefix(";") {
                continue
            }

            if let match = firstMatch(preampLine, in: line) {
                guard let value = parseDouble(match[1]), value.isFinite else {
                    warnings.append("Line \(lineNumber) has an invalid preamp; using 0 dB.")
                    preamp = 0
                    continue
                }
                preamp = clamped(
                    value,
                    EqualizerSettings.minPreamp,
                    EqualizerSettings.maxPreamp,
                    "preamp",
                    lineNumber,
                    &warnings
                )
                continue
            }

            if let match = firstMatch(channelLine, in: line) {
                let channel = match[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if equalFold(channel, "all") {
                    skipChannel = false
                    continue
                }
                if firstChannel.isEmpty {
                    firstChannel = channel
                    skipChannel = false
                } else {
                    skipChannel = !equalFold(channel, firstChannel)
                    if skipChannel {
                        warnings.append(
                            "Only channel \(firstChannel) was imported; channel \(channel) was skipped."
                        )
                    }
                }
                continue
            }

            if line.lowercased().hasPrefix("filter") {
                sawFilter = true
            }
            guard let match = firstMatch(filterLine, in: line) else {
                warnings.append("Line \(lineNumber) was not recognised and was skipped.")
                continue
            }
            if skipChannel {
                continue
            }
            guard let typ = parseBandType(match[2]) else {
                warnings.append(
                    "Line \(lineNumber) uses unsupported filter type \(match[2]) and was skipped."
                )
                continue
            }
            if equalFold(match[2], "Modal") {
                warnings.append(
                    "Line \(lineNumber) Modal filter was approximated with a peak filter."
                )
            }

            let (fields, slopeWarning) = shelfFields(
                splitFields(match[3]),
                typ,
                lineNumber
            )
            if !slopeWarning.isEmpty {
                warnings.append(slopeWarning)
            }
            let result = parseFilterFields(
                fields,
                typ,
                equalFold(match[1], "on"),
                lineNumber
            )
            warnings.append(contentsOf: result.warnings)
            if result.ok {
                bands.append(result.band)
            }
        }

        if bands.isEmpty {
            if sawFilter {
                throw EqualizerStorageError.profileInvalid(
                    "No supported Equalizer APO filters were found."
                )
            }
            throw EqualizerStorageError.profileInvalid("The profile contains no filters.")
        }
        if bands.count > EqualizerSettings.maxBands {
            let original = bands.count
            bands = selectBands(bands)
            warnings.append(
                "The profile has \(original) filters; kept the 20 most significant filters."
            )
        }
        return ParsedEqualizerProfile(preamp: preamp, bands: bands, warnings: warnings)
    }

    // MARK: Format

    /// Writes a stable Equalizer APO profile that `parse` can read without loss.
    static func format(preamp: Double, bands: [EQBand]) -> String {
        let equalizer = EqualizerSettings(
            enabled: false,
            preamp: preamp,
            preset: "",
            bands: bands
        ).normalized()
        var out = "# Ryotunes Parametric EQ export\n"
        out += "Preamp: \(number(equalizer.preamp)) dB\n"
        for (index, band) in equalizer.bands.enumerated() {
            let state = band.enabled ? "ON" : "OFF"
            var line = "Filter \(index + 1): \(state) \(formatBandType(band.type)) Fc \(number(band.frequency)) Hz"
            if band.hasGain {
                line += " Gain \(number(band.gain)) dB"
            }
            line += " Q \(number(band.q))\n"
            out += line
        }
        return out
    }

    // MARK: Filter field parsing

    private struct FilterParseResult {
        let band: EQBand
        let warnings: [String]
        let ok: Bool
    }

    private static func parseFilterFields(
        _ fields: [String],
        _ typ: EQBandType,
        _ enabled: Bool,
        _ line: Int
    ) -> FilterParseResult {
        var warnings: [String] = []
        var band = EQBand(
            type: typ,
            frequency: 0,
            gain: 0,
            q: defaultQ(typ),
            enabled: enabled
        )
        guard fields.count >= 3,
              equalFold(fields[0], "Fc"),
              equalFold(fields[2], "Hz") else {
            warnings.append("Line \(line) has no valid Fc value and was skipped.")
            return FilterParseResult(band: band, warnings: warnings, ok: false)
        }
        guard let frequency = parseDouble(fields[1]), frequency.isFinite else {
            warnings.append("Line \(line) has an invalid frequency and was skipped.")
            return FilterParseResult(band: band, warnings: warnings, ok: false)
        }
        band.frequency = clamped(
            frequency,
            EqualizerSettings.minFrequency,
            EqualizerSettings.maxFrequency,
            "frequency",
            line,
            &warnings
        )

        var index = 3
        while index < fields.count {
            if equalFold(fields[index], "Gain") {
                if index + 2 >= fields.count || !equalFold(fields[index + 2], "dB") {
                    warnings.append("Line \(line) has an invalid Gain value; using 0 dB.")
                    index = fields.count
                    continue
                }
                guard let gain = parseDouble(fields[index + 1]), gain.isFinite else {
                    warnings.append("Line \(line) has an invalid Gain value; using 0 dB.")
                    index += 3
                    continue
                }
                band.gain = clamped(
                    gain,
                    EqualizerSettings.minGain,
                    EqualizerSettings.maxGain,
                    "gain",
                    line,
                    &warnings
                )
                index += 3
            } else if equalFold(fields[index], "Q") {
                if index + 1 >= fields.count {
                    warnings.append(
                        "Line \(line) has no Q value; using \(number(band.q))."
                    )
                    index += 1
                    continue
                }
                guard let q = parseDouble(fields[index + 1]), q.isFinite else {
                    warnings.append(
                        "Line \(line) has an invalid Q value; using \(number(band.q))."
                    )
                    index += 2
                    continue
                }
                band.q = clamped(
                    q,
                    EqualizerSettings.minQ,
                    EqualizerSettings.maxQ,
                    "Q",
                    line,
                    &warnings
                )
                index += 2
            } else if equalFold(fields[index], "BW") {
                var valueIndex = index + 1
                var next = index + 2
                if valueIndex < fields.count, equalFold(fields[valueIndex], "Oct") {
                    valueIndex = index + 2
                    next = index + 3
                }
                if valueIndex >= fields.count {
                    warnings.append(
                        "Line \(line) has no bandwidth value; using Q \(number(band.q))."
                    )
                    index = fields.count
                    continue
                }
                guard let bw = parseDouble(fields[valueIndex]),
                      bw.isFinite,
                      bw > 0 else {
                    warnings.append(
                        "Line \(line) has an invalid bandwidth; using Q \(number(band.q))."
                    )
                    index = next
                    continue
                }
                if next < fields.count, equalFold(fields[next], "Oct") {
                    next += 1
                }
                let q = bandwidthQ(band.frequency, bw)
                band.q = clamped(
                    q,
                    EqualizerSettings.minQ,
                    EqualizerSettings.maxQ,
                    "converted Q",
                    line,
                    &warnings
                )
                index = next
            } else {
                warnings.append(
                    "Line \(line) has unsupported trailing fields: \(fields[index...].joined(separator: " "))."
                )
                index = fields.count
            }
        }
        return FilterParseResult(band: band, warnings: warnings, ok: true)
    }

    private static func shelfFields(
        _ fields: [String],
        _ typ: EQBandType,
        _ line: Int
    ) -> ([String], String) {
        guard (typ == .lowShelf || typ == .highShelf), !fields.isEmpty else {
            return (fields, "")
        }
        let first = fields[0]
        let lower = first.lowercased()
        let slopeText: String
        if lower.hasSuffix("db") {
            slopeText = String(lower.dropLast(2))
        } else {
            slopeText = lower
        }
        var consumed = 1
        if slopeText == first {
            guard fields.count >= 2, equalFold(fields[1], "dB") else {
                return (fields, "")
            }
            consumed = 2
        }
        guard let slope = parseDouble(slopeText), slope.isFinite, slope > 0 else {
            return (fields, "")
        }
        let warning = "Line \(line) shelf slope \(number(slope)) dB was approximated with Q 0.707."
        return (Array(fields[consumed...]), warning)
    }

    // MARK: Helpers

    private static func bandwidthQ(_ frequency: Double, _ octaves: Double) -> Double {
        let w0 = 2 * Double.pi * frequency / EqualizerDSP.referenceSampleRate
        let sine = sin(w0)
        if abs(sine) < 1e-12 {
            return 1
        }
        return 1 / (2 * sinh(log(2) / 2 * octaves * w0 / sine))
    }

    private static func clamped(
        _ value: Double,
        _ low: Double,
        _ high: Double,
        _ field: String,
        _ line: Int,
        _ warnings: inout [String]
    ) -> Double {
        let clampedValue = max(low, min(high, value))
        if clampedValue != value {
            warnings.append("Line \(line) \(field) was clamped to \(number(clampedValue)).")
        }
        return clampedValue
    }

    private static func defaultQ(_ typ: EQBandType) -> Double {
        typ == .peak ? 1 : 0.707
    }

    private static func parseBandType(_ value: String) -> EQBandType? {
        switch value.uppercased() {
        case "PK", "PEAK", "PEQ", "MODAL":
            return .peak
        case "LS", "LSC":
            return .lowShelf
        case "HS", "HSC":
            return .highShelf
        case "LP", "LPQ":
            return .lowPass
        case "HP", "HPQ":
            return .highPass
        case "NO", "NOTCH":
            return .notch
        case "BP":
            return .bandPass
        default:
            return nil
        }
    }

    private static func formatBandType(_ typ: EQBandType) -> String {
        switch typ {
        case .lowShelf:
            return "LSC"
        case .highShelf:
            return "HSC"
        case .lowPass:
            return "LP"
        case .highPass:
            return "HP"
        case .notch:
            return "NO"
        case .bandPass:
            return "BP"
        case .peak:
            return "PK"
        }
    }

    /// Go `selectBands`: keep the 20 most significant filters (enabled bands
    /// first, then no-gain filters, then largest |gain|), restoring original
    /// order. Stable on ties.
    private static func selectBands(_ bands: [EQBand]) -> [EQBand] {
        guard bands.count > EqualizerSettings.maxBands else { return bands }
        struct Ranked {
            let index: Int
            let priority: Int
            let gain: Double
        }
        var ranks: [Ranked] = bands.enumerated().map { index, band in
            var priority = band.enabled ? 2 : 0
            if !band.hasGain {
                priority += 1
            }
            return Ranked(index: index, priority: priority, gain: abs(band.gain))
        }
        ranks.sort { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority > rhs.priority
            }
            if lhs.gain != rhs.gain {
                return lhs.gain > rhs.gain
            }
            return lhs.index < rhs.index
        }
        let kept = ranks.prefix(EqualizerSettings.maxBands).sorted { $0.index < $1.index }
        return kept.map { bands[$0.index] }
    }

    /// Go `strconv.FormatFloat(v, 'f', -1, 64)`: shortest round-tripping decimal
    /// without exponent or trailing zeros.
    static func number(_ value: Double) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value.sign == .minus ? "-Inf" : "+Inf" }
        var text = String(value)
        if text.hasSuffix(".0") {
            text.removeLast(2)
        }
        guard let exponentIndex = text.firstIndex(where: { $0 == "e" || $0 == "E" }) else {
            return text
        }
        let mantissa = String(text[..<exponentIndex])
        let exponentText = String(text[text.index(after: exponentIndex)...])
        guard let exponent = Int(exponentText) else { return text }

        let negative = mantissa.hasPrefix("-")
        var digits = negative ? String(mantissa.dropFirst()) : mantissa
        if digits.hasPrefix("+") {
            digits.removeFirst()
        }
        var fractionalDigits = 0
        if let dot = digits.firstIndex(of: ".") {
            fractionalDigits = digits.distance(from: digits.index(after: dot), to: digits.endIndex)
            digits.remove(at: dot)
        }
        let pointPosition = digits.count - fractionalDigits + exponent
        var expanded: String
        if pointPosition <= 0 {
            expanded = "0." + String(repeating: "0", count: -pointPosition) + digits
        } else if pointPosition >= digits.count {
            expanded = digits + String(repeating: "0", count: pointPosition - digits.count)
        } else {
            let split = digits.index(digits.startIndex, offsetBy: pointPosition)
            expanded = String(digits[..<split]) + "." + String(digits[split...])
        }
        if expanded.contains(".") {
            while expanded.hasSuffix("0") {
                expanded.removeLast()
            }
            if expanded.hasSuffix(".") {
                expanded.removeLast()
            }
        }
        return negative ? "-" + expanded : expanded
    }

    private static func parseDouble(_ text: String) -> Double? {
        Double(text)
    }

    private static func equalFold(_ lhs: String, _ rhs: String) -> Bool {
        lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }

    private static func splitFields(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map { String($0) }
    }

    private static func firstMatch(
        _ regex: NSRegularExpression,
        in line: String
    ) -> [String]? {
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let result = regex.firstMatch(in: line, options: [], range: range) else {
            return nil
        }
        var groups: [String] = []
        groups.reserveCapacity(result.numberOfRanges)
        for index in 0..<result.numberOfRanges {
            let matchRange = result.range(at: index)
            if matchRange.location == NSNotFound {
                groups.append("")
            } else {
                groups.append(ns.substring(with: matchRange))
            }
        }
        return groups
    }
}
