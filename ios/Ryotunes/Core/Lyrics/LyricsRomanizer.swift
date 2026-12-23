import Foundation

/// Converts supported lyric scripts to readable Latin text. Ported from Go
/// `internal/lyrics/romanize`; Chinese readings come from Foundation's ICU
/// transliteration instead of the Go pinyin dictionary.
enum LyricsRomanizer {

    struct ScriptInfo {
        var han = 0
        var kana = 0
        var hangul = false
        var cyrillic = false
        var devanagari = false
        var gurmukhi = false

        var needsRomanization: Bool {
            if hangul || cyrillic || devanagari || gurmukhi { return true }
            return han > 0 && (kana == 0 || kana * 10 < han + kana)
        }
    }

    /// Reports whether a line contains a supported script that may need
    /// romanization.
    static func needs(_ text: String) -> Bool {
        inspectScripts(text).needsRomanization
    }

    /// Romanizes each supported script run, preserving Japanese text
    /// identified by kana because its kanji require a morphological dictionary.
    /// Returns `nil` when the text is unchanged.
    static func romanize(_ text: String) -> String? {
        let info = inspectScripts(text)
        if text.isEmpty || !info.needsRomanization {
            return nil
        }

        let japanese = info.kana > 0 && info.kana * 10 >= info.han + info.kana
        var out = text
        if info.hangul {
            out = LyricsRomanizerKorean.romanize(out)
        }
        if info.han > 0 && !japanese {
            out = LyricsRomanizerChinese.romanize(out)
        }
        if info.cyrillic {
            out = LyricsRomanizerCyrillic.romanize(
                out,
                language: LyricsRomanizerCyrillic.detectLanguage(text)
            )
        }
        if info.devanagari {
            out = LyricsRomanizerIndic.romanizeDevanagari(out)
        }
        if info.gurmukhi {
            out = LyricsRomanizerIndic.romanizeGurmukhi(out)
        }
        if sameFoldedText(out, text) {
            return nil
        }
        return out
    }

    /// Returns a copy of `lyrics` with per-line `romanized` readings attached.
    static func apply(to lyrics: Lyrics) -> Lyrics {
        if lyrics.instrumental || lyrics.lines.isEmpty {
            return lyrics
        }
        let joined = lyrics.lines.map(\.text).joined(separator: "\n")
        guard let reading = romanize(joined) else {
            return lyrics
        }
        let parts = reading.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == lyrics.lines.count else {
            return lyrics
        }
        var lines: [LyricsLine] = []
        lines.reserveCapacity(lyrics.lines.count)
        for (line, part) in zip(lyrics.lines, parts) {
            var romanized: String?
            if !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !sameFoldedText(part, line.text) {
                romanized = part
            }
            lines.append(LyricsLine(
                timeMS: line.timeMS,
                endTimeMS: line.endTimeMS,
                text: line.text,
                words: line.words,
                romanized: romanized
            ))
        }
        return Lyrics(
            source: lyrics.source,
            synced: lyrics.synced,
            instrumental: lyrics.instrumental,
            lines: lines
        )
    }

    static func inspectScripts(_ text: String) -> ScriptInfo {
        var info = ScriptInfo()
        for scalar in text.unicodeScalars {
            let value = scalar.value
            switch value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF:
                info.han += 1
            case 0x3040...0x30FF:
                info.kana += 1
            case 0xAC00...0xD7A3:
                info.hangul = true
            case 0x0400...0x04FF:
                info.cyrillic = true
            case 0x0900...0x097F:
                info.devanagari = true
            case 0x0A00...0x0A7F:
                info.gurmukhi = true
            default:
                break
            }
        }
        return info
    }

    /// Case-insensitive comparison that ignores whitespace (Go `sameText` /
    /// `sameFoldedText`).
    static func sameFoldedText(_ a: String, _ b: String) -> Bool {
        foldedText(a) == foldedText(b)
    }

    private static func foldedText(_ value: String) -> String {
        var out = String()
        out.reserveCapacity(value.utf8.count)
        for scalar in value.unicodeScalars where !lyricsIsWhitespace(scalar) {
            out += String(scalar).lowercased()
        }
        return out
    }
}

/// Matches Go `unicode.IsSpace` for a scalar.
func lyricsIsWhitespace(_ scalar: Unicode.Scalar) -> Bool {
    let value = scalar.value
    if value == 0x20 || (value >= 0x09 && value <= 0x0D) || value == 0x85 || value == 0xA0 {
        return true
    }
    if value == 0x2028 || value == 0x2029 {
        return true
    }
    return scalar.properties.generalCategory == .spaceSeparator
}
