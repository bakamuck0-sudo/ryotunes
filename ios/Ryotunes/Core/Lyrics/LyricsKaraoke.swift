import Foundation

/// One measured lyric token and its playback interval.
struct KaraokeWord: Equatable, Sendable {
    let text: String
    let startMS: Int
    let endMS: Int
    let spaceBefore: Bool

    init(text: String, startMS: Int, endMS: Int, spaceBefore: Bool = false) {
        self.text = text
        self.startMS = startMS
        self.endMS = endMS
        self.spaceBefore = spaceBefore
    }
}

/// One lyric line with resolved word timings and direction.
struct KaraokeLine: Equatable, Sendable {
    let lineIndex: Int
    let startMS: Int
    let endMS: Int
    let rtl: Bool
    let words: [KaraokeWord]

    init(lineIndex: Int, startMS: Int, endMS: Int, rtl: Bool, words: [KaraokeWord]) {
        self.lineIndex = lineIndex
        self.startMS = startMS
        self.endMS = endMS
        self.rtl = rtl
        self.words = words
    }
}

/// Resolves real or estimated word timings once for a lyric document and
/// reports wipe progress through a word. Ported from Go
/// `internal/client/ui/look/karaoke_timing.go` and `KaraokeFillProgress`.
enum LyricsKaraoke {

    static let tailPauseMS = 120
    static let minSpanMS = 500
    static let lastCapMS = 8_000
    static let timingToleranceMS = 50

    private struct Token {
        var text: String
        var spaceBefore: Bool
    }

    /// Resolves every timed line with words; untimed or empty lines are omitted
    /// while `lineIndex` still refers to the original document position.
    static func prepare(lines: [LyricsLine]) -> [KaraokeLine] {
        var prepared: [KaraokeLine] = []
        for index in lines.indices {
            let line = lines[index]
            guard let start = line.timeMS else { continue }
            let end = lineEnd(lines, index: index)
            guard end > start else { continue }
            let rtl = lineRTL(line)
            let words: [KaraokeWord]
            if let source = sourceWords(line: line, lineEnd: end, rtl: rtl) {
                words = source
            } else {
                words = estimateWords(line: line, lineEnd: end, rtl: rtl)
            }
            guard !words.isEmpty else { continue }
            prepared.append(KaraokeLine(
                lineIndex: index,
                startMS: start,
                endMS: end,
                rtl: rtl,
                words: words
            ))
        }
        return prepared
    }

    /// Clock position of the wipe through one word.
    static func progress(word: KaraokeWord, positionMS: Int) -> Double {
        if positionMS >= word.endMS { return 1 }
        if word.endMS <= word.startMS || positionMS <= word.startMS { return 0 }
        return Double(positionMS - word.startMS) / Double(word.endMS - word.startMS)
    }

    // MARK: - Line timing

    private static func lineEnd(_ lines: [LyricsLine], index: Int) -> Int {
        guard let start = lines[index].timeMS else { return 0 }
        if let end = lines[index].endTimeMS, end > start {
            return end
        }
        var next = index + 1
        while next < lines.count {
            if let nextStart = lines[next].timeMS, nextStart > start {
                return nextStart
            }
            next += 1
        }
        return start + lastCapMS
    }

    // MARK: - Source words

    private static func sourceWords(line: LyricsLine, lineEnd: Int, rtl: Bool) -> [KaraokeWord]? {
        guard let lineStart = line.timeMS,
              lineEnd > lineStart,
              !line.words.isEmpty else {
            return nil
        }
        var words: [KaraokeWord] = []
        words.reserveCapacity(line.words.count)
        var remaining = line.text
        var previousStart = 0
        var previousEnd = 0
        for (index, word) in line.words.enumerated() {
            let trimmed = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let wordStart = word.startMS,
                  let wordEnd = word.endMS else {
                return nil
            }
            if wordStart < lineStart && lineStart - wordStart > timingToleranceMS {
                return nil
            }
            if wordEnd > lineEnd && wordEnd - lineEnd > timingToleranceMS {
                return nil
            }
            let start = max(lineStart, wordStart)
            let end = min(lineEnd, wordEnd)
            if start >= lineEnd || end <= start {
                return nil
            }
            if index > 0 && (start < previousStart || end < previousEnd) {
                return nil
            }
            var spaceBefore = !words.isEmpty && needsSpace(words[words.count - 1].text, trimmed)
            if let range = remaining.range(of: trimmed) {
                let prefix = remaining[remaining.startIndex..<range.lowerBound]
                let hadSpace = prefix.unicodeScalars.contains(where: lyricsIsWhitespace)
                spaceBefore = !words.isEmpty && hadSpace
                remaining = String(remaining[range.upperBound...])
            }
            var pieces = [trimmed]
            if containsNoSpaceScript(trimmed) {
                let tokens = splitText(trimmed)
                if tokens.count > 1 {
                    pieces = tokens.map(\.text)
                }
            }
            for (pieceIndex, piece) in pieces.enumerated() {
                words.append(KaraokeWord(
                    text: piece,
                    startMS: start,
                    endMS: end,
                    spaceBefore: pieceIndex == 0 && spaceBefore
                ))
            }
            previousStart = start
            previousEnd = end
        }
        return words
    }

    // MARK: - Estimation

    private static func estimateWords(line: LyricsLine, lineEnd: Int, rtl: Bool) -> [KaraokeWord] {
        guard let lineStart = line.timeMS, lineEnd > lineStart else { return [] }
        let tokens = splitText(line.text)
        if tokens.isEmpty { return [] }
        var totalWeight = 0
        for token in tokens {
            totalWeight += token.text.unicodeScalars.count + 1
        }
        let target = max(minSpanMS, (875 * totalWeight + 5) / 10)
        var available = lineEnd - lineStart
        if available > tailPauseMS {
            available -= tailPauseMS
        }
        let span = min(available, target)
        if span == 0 { return [] }

        var words: [KaraokeWord] = []
        words.reserveCapacity(tokens.count)
        var elapsedWeight = 0
        for (index, token) in tokens.enumerated() {
            let start = lineStart + span * elapsedWeight / totalWeight
            elapsedWeight += token.text.unicodeScalars.count + 1
            var end = lineStart + span * elapsedWeight / totalWeight
            if index == tokens.count - 1 {
                end = lineStart + span
            }
            words.append(KaraokeWord(
                text: token.text,
                startMS: start,
                endMS: end,
                spaceBefore: token.spaceBefore
            ))
        }
        return words
    }

    private static func splitText(_ value: String) -> [Token] {
        var words: [Token] = []
        var token = String()
        var spaceBefore = false
        var pendingSpace = false
        var clustered = false

        func flush() {
            if token.isEmpty { return }
            words.append(Token(text: token, spaceBefore: spaceBefore))
            token = ""
            spaceBefore = false
            clustered = false
        }
        func startToken(_ scalar: Unicode.Scalar, cluster: Bool) {
            if token.isEmpty {
                spaceBefore = pendingSpace
                pendingSpace = false
            }
            token.unicodeScalars.append(scalar)
            clustered = cluster
        }

        for scalar in value.unicodeScalars {
            if lyricsIsWhitespace(scalar) {
                flush()
                pendingSpace = !words.isEmpty
            } else if isCombiningMark(scalar) {
                if !token.isEmpty {
                    token.unicodeScalars.append(scalar)
                } else if !words.isEmpty {
                    var updated = words[words.count - 1].text
                    updated.unicodeScalars.append(scalar)
                    words[words.count - 1].text = updated
                } else {
                    startToken(scalar, cluster: false)
                }
            } else if isClosingPunctuation(scalar) {
                flush()
                if !words.isEmpty {
                    var updated = words[words.count - 1].text
                    updated.unicodeScalars.append(scalar)
                    words[words.count - 1].text = updated
                } else {
                    startToken(scalar, cluster: false)
                }
            } else if isHangulJamo(scalar) {
                if !token.isEmpty && (!isHangulContinuation(scalar) || !clustered) {
                    flush()
                }
                startToken(scalar, cluster: true)
            } else if isNoSpaceScript(scalar) {
                if !token.isEmpty && !(clustered && clusterJoinsNext(token)) {
                    flush()
                }
                startToken(scalar, cluster: true)
            } else if isCJK(scalar) {
                flush()
                words.append(Token(text: String(scalar), spaceBefore: pendingSpace))
                pendingSpace = false
            } else {
                if clustered {
                    flush()
                }
                startToken(scalar, cluster: false)
            }
        }
        flush()
        return words
    }

    // MARK: - Character classes

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        if (value >= 0x4E00 && value <= 0x9FFF)
            || (value >= 0x3400 && value <= 0x4DBF)
            || (value >= 0xF900 && value <= 0xFAFF)
            || (value >= 0x20000 && value <= 0x2A6DF)
            || (value >= 0x2A700 && value <= 0x2EBEF)
            || (value >= 0x30000 && value <= 0x323AF) {
            return true
        }
        if value >= 0x3040 && value <= 0x309F { return true } // Hiragana
        if (value >= 0x30A0 && value <= 0x30FF)
            || (value >= 0x31F0 && value <= 0x31FF)
            || (value >= 0xFF65 && value <= 0xFF9F) {
            return true // Katakana
        }
        if (value >= 0x1100 && value <= 0x11FF)
            || (value >= 0x3130 && value <= 0x318F)
            || (value >= 0xA960 && value <= 0xA97F)
            || (value >= 0xAC00 && value <= 0xD7A3)
            || (value >= 0xD7B0 && value <= 0xD7FF) {
            return true // Hangul
        }
        return false
    }

    private static func isNoSpaceScript(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (value >= 0x0E00 && value <= 0x0E7F) // Thai
            || (value >= 0x0E80 && value <= 0x0EFF) // Lao
            || (value >= 0x1000 && value <= 0x109F) // Myanmar
            || (value >= 0x1780 && value <= 0x17FF) // Khmer
            || (value >= 0xA9E0 && value <= 0xA9FF)
            || (value >= 0xAA60 && value <= 0xAA7F)
    }

    private static func containsNoSpaceScript(_ value: String) -> Bool {
        value.unicodeScalars.contains(where: isNoSpaceScript)
    }

    private static func isHangulJamo(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (value >= 0x1100 && value <= 0x11FF)
            || (value >= 0xA960 && value <= 0xA97F)
            || (value >= 0xD7B0 && value <= 0xD7FF)
    }

    private static func isHangulContinuation(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (value >= 0x1160 && value <= 0x11FF)
            || (value >= 0xD7B0 && value <= 0xD7FF)
    }

    private static func clusterJoinsNext(_ value: String) -> Bool {
        guard let last = value.unicodeScalars.last else { return false }
        return last.value == 0x17D2 || last.value == 0x1039
    }

    private static func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .spacingMark:
            return true
        default:
            return false
        }
    }

    private static func isClosingPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value > 0x7F && scalar.properties.generalCategory == .closePunctuation {
            return true
        }
        return "、。，．！？：；」』】〕〉》〗〙〛".unicodeScalars.contains(scalar)
    }

    private static func lineRTL(_ line: LyricsLine) -> Bool {
        var value = line.text
        if value.unicodeScalars.allSatisfy(lyricsIsWhitespace) {
            value = line.words.map(\.text).joined()
        }
        for scalar in value.unicodeScalars {
            if isRTLScript(scalar) {
                return true
            }
            if isLetter(scalar) {
                return false
            }
        }
        return false
    }

    private static func isRTLScript(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (value >= 0x0590 && value <= 0x05FF) // Hebrew
            || (value >= 0xFB1D && value <= 0xFB4F)
            || (value >= 0x0600 && value <= 0x06FF) // Arabic
            || (value >= 0x0750 && value <= 0x077F)
            || (value >= 0x08A0 && value <= 0x08FF)
            || (value >= 0xFB50 && value <= 0xFDFF)
            || (value >= 0xFE70 && value <= 0xFEFF)
            || (value >= 0x1EE00 && value <= 0x1EEFF)
            || (value >= 0x0700 && value <= 0x074F) // Syriac
            || (value >= 0x0780 && value <= 0x07BF) // Thaana
            || (value >= 0x07C0 && value <= 0x07FF) // Nko
            || (value >= 0x0800 && value <= 0x083F) // Samaritan
            || (value >= 0x0840 && value <= 0x085F) // Mandaic
            || (value >= 0x10AC0 && value <= 0x10AFF) // Manichaean
            || (value >= 0x1E900 && value <= 0x1E95F) // Adlam
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            return true
        default:
            return false
        }
    }

    private static func needsSpace(_ left: String, _ right: String) -> Bool {
        let leftTrimmed = left.trimmingCharacters(in: .whitespacesAndNewlines)
        let rightTrimmed = right.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let leftScalar = leftTrimmed.unicodeScalars.last,
              let rightScalar = rightTrimmed.unicodeScalars.first else {
            return false
        }
        return !isCJK(leftScalar) && !isCJK(rightScalar)
    }
}
