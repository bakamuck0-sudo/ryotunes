import Foundation

/// Chinese Han romanization using Foundation's ICU transliteration, with the
/// spacing rules of Go `internal/lyrics/romanize/chinese.go`.
enum LyricsRomanizerChinese {

    static func romanize(_ text: String) -> String {
        var out = String()
        out.reserveCapacity(text.utf8.count * 2)
        var last: Unicode.Scalar?
        var afterSyllable = false

        func writeScalar(_ scalar: Unicode.Scalar) {
            out.unicodeScalars.append(scalar)
            last = scalar
        }
        func writeString(_ value: String) {
            out += value
            if let ending = value.unicodeScalars.last {
                last = ending
            }
        }

        for scalar in text.unicodeScalars {
            if isHan(scalar), let syllable = reading(for: scalar) {
                if let previous = last,
                   !lyricsIsWhitespace(previous),
                   !isOpeningPunctuation(previous),
                   !(previous.value > 0x7F && isClosingPunctuation(previous)) {
                    writeScalar(" ")
                }
                writeString(syllable)
                afterSyllable = true
                continue
            }
            if afterSyllable && !lyricsIsWhitespace(scalar) && !isClosingPunctuation(scalar) {
                writeScalar(" ")
            }
            writeScalar(scalar)
            afterSyllable = false
        }
        return out
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (value >= 0x4E00 && value <= 0x9FFF) || (value >= 0x3400 && value <= 0x4DBF)
    }

    /// Transliterates a single Han scalar through ICU, strips tone marks, and
    /// compacts it to one syllable. Returns `nil` when ICU leaves it unchanged.
    private static func reading(for scalar: Unicode.Scalar) -> String? {
        let original = String(scalar)
        guard let latin = original.applyingTransform(.toLatin, reverse: false) else {
            return nil
        }
        let stripped = latin.applyingTransform(.stripDiacritics, reverse: false)
            ?? latin.folding(options: .diacriticInsensitive, locale: nil)
        var compact = String()
        for value in stripped.unicodeScalars where !lyricsIsWhitespace(value) {
            compact.unicodeScalars.append(value)
        }
        if compact.isEmpty || compact == original {
            return nil
        }
        return compact
    }

    private static func isOpeningPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        "([{（《〈【『「“‘".unicodeScalars.contains(scalar)
    }

    private static func isClosingPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        ",.!?;:)]}，。！？；：、）》〉】』」…".unicodeScalars.contains(scalar)
    }
}
