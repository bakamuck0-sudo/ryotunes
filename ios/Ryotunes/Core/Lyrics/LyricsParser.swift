import Foundation

/// Pure parsers for lyric documents: LRC (including enhanced word timing),
/// TTML (lrc.red word-timed XML) and plain text.
///
/// Mirrors Go `internal/lyrics/parse.go`; all functions are static and free of
/// side effects so they can be unit-tested without any I/O.
enum LyricsParser {

    // MARK: - LRC

    /// Parses an LRC document.
    ///
    /// Supports `[mm:ss]`, `[mm:ss.x]`, `[mm:ss.xx]`, `[mm:ss.xxx]` (fraction
    /// digits 1 → ×100, 2 → ×10, 3 → ms), `[start,duration]` millisecond
    /// stamps, multiple stamps per line, a global `[offset:±ms]` shift applied
    /// after parsing, and enhanced `<mm:ss.xx>` word boundaries (plus the
    /// NetEase-style `(offset,duration)` word form). Metadata tags such as
    /// `[ar:…]` are skipped, empty-text cues are kept, and lines are stably
    /// sorted by start time (untimed lines, if any, last).
    static func parseLRC(_ text: String, source: String) -> Lyrics {
        let lines = parseLRCLines(text)
        return makeLyrics(source: source, lines: lines)
    }

    // MARK: - TTML

    /// Parses a TTML document (`<p begin end>` lines, `<span begin end>`
    /// words, `<br>` newlines, `<body dur>` duration). Returns `nil` when no
    /// lyric lines were found.
    static func parseTTML(_ xml: String, source: String = "TTML") -> Lyrics? {
        guard let result = parseTTMLDocument(xml), !result.lines.isEmpty else { return nil }
        return makeLyrics(source: source, lines: result.lines)
    }

    /// Data overload of `parseTTML(_:source:)`.
    static func parseTTML(_ data: Data, source: String = "TTML") -> Lyrics? {
        guard let result = parseTTMLDocument(data), !result.lines.isEmpty else { return nil }
        return makeLyrics(source: source, lines: result.lines)
    }

    /// Parses TTML into its lines plus the recording length stated by
    /// `<body dur="…">` (seconds), when present.
    static func parseTTMLDocument(_ xml: String) -> TTMLParseResult? {
        guard let data = xml.data(using: .utf8) else { return nil }
        return parseTTMLDocument(data)
    }

    static func parseTTMLDocument(_ data: Data) -> TTMLParseResult? {
        let delegate = TTMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        _ = parser.parse()
        let lines = stableSorted(delegate.lines)
        let duration: Double? = delegate.bodyDurationMS.flatMap { $0 > 0 ? Double($0) / 1000.0 : nil }
        if lines.isEmpty && duration == nil { return nil }
        return TTMLParseResult(lines: lines, bodyDuration: duration)
    }

    /// Reads the recording length (seconds) stated by a TTML document's
    /// `<body dur="…">`, or `nil` when absent/unparseable.
    static func ttmlDuration(_ xml: String) -> Double? {
        parseTTMLDocument(xml)?.bodyDuration
    }

    // MARK: - Plain text

    /// Splits plain lyrics into lines, trimming each line on the right and the
    /// whole document on both ends. Always `synced == false`.
    static func parsePlain(_ text: String, source: String) -> Lyrics {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Lyrics(source: source, synced: false, instrumental: false, lines: [])
        }
        let normalized = trimmed.replacingOccurrences(of: "\r\n", with: "\n")
        let rightTrim = CharacterSet(charactersIn: " \t\r")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> LyricsLine in
            let line = String(raw).trimmingCharacters(in: rightTrim)
            return LyricsLine(timeMS: nil, endTimeMS: nil, text: line, words: [])
        }
        return Lyrics(source: source, synced: false, instrumental: false, lines: lines)
    }

    // MARK: - Instrumental

    /// A definitive "this recording has no vocals" answer.
    static func instrumental(source: String) -> Lyrics {
        Lyrics(source: source, synced: false, instrumental: true, lines: [])
    }

    // MARK: - LRC internals

    fileprivate struct LineStamp {
        let start: Int
        let end: Int?
    }

    private static func makeLyrics(source: String, lines: [LyricsLine]) -> Lyrics {
        let synced = lines.contains { $0.timeMS != nil }
        return Lyrics(source: source, synced: synced, instrumental: false, lines: lines)
    }

    private static func parseLRCLines(_ text: String) -> [LyricsLine] {
        var lines: [LyricsLine] = []
        var offset = 0
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = metadataValue(rest, key: "offset") {
                if let parsed = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    offset = parsed
                }
                continue
            }

            var stamps: [LineStamp] = []
            while rest.hasPrefix("[") {
                guard let end = rest.firstIndex(of: "]") else { break }
                let tag = String(rest[rest.index(after: rest.startIndex)..<end])
                guard let stamp = parseLineStamp(tag) else { break }
                stamps.append(stamp)
                rest = String(rest[rest.index(after: end)...])
                rest = String(rest.drop(while: { $0 == " " || $0 == "\t" }))
            }
            for stamp in stamps {
                lines.append(parseEnhancedLine(rest, stamp: stamp))
            }
        }
        if offset != 0 {
            lines = lines.map { shiftLine($0, offset: offset) }
        }
        return stableSorted(lines)
    }

    private static func metadataValue(_ line: String, key: String) -> String? {
        guard line.count >= 3, line.hasPrefix("["), line.hasSuffix("]") else { return nil }
        let inner = String(line.dropFirst().dropLast())
        guard let colon = inner.firstIndex(of: ":") else { return nil }
        let name = String(inner[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.lowercased() == key.lowercased() else { return nil }
        return String(inner[inner.index(after: colon)...])
    }

    private static func parseLineStamp(_ tag: String) -> LineStamp? {
        if let ms = parseLRCTime(tag) {
            return LineStamp(start: ms, end: nil)
        }
        let parts = tag.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let startText = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let durationText = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = Int(startText), start >= 0,
              let duration = Int(durationText), duration >= 0 else {
            return nil
        }
        let (end, overflow) = start.addingReportingOverflow(duration)
        guard !overflow else { return nil }
        return LineStamp(start: start, end: end)
    }

    /// Parses an LRC timestamp body (`mm:ss`, `mm:ss.x`, `mm:ss.xx`,
    /// `mm:ss.xxx`) into milliseconds. Non-digit characters inside the
    /// fractional part are ignored; at most three fraction digits are used.
    static func parseLRCTime(_ tag: String) -> Int? {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let minuteText = String(trimmed[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let minutes = Int(minuteText), minutes >= 0 else { return nil }

        let rest = trimmed[trimmed.index(after: colon)...]
        var secondText = rest
        var fraction = ""
        var hadFraction = false
        if let dot = rest.firstIndex(of: ".") {
            secondText = rest[..<dot]
            fraction = String(rest[rest.index(after: dot)...])
            hadFraction = true
        }
        let secondsText = String(secondText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let seconds = Int(secondsText), seconds >= 0 else { return nil }

        var digits = ""
        for character in fraction where character.isASCII && character.isNumber {
            digits.append(character)
            if digits.count == 3 { break }
        }
        if hadFraction && digits.isEmpty { return nil }

        var millis = 0
        if !digits.isEmpty {
            guard let parsed = Int(digits) else { return nil }
            millis = parsed
            switch digits.count {
            case 1: millis *= 100
            case 2: millis *= 10
            default: break
            }
        }

        let (minutesSeconds, overflowMinutes) = minutes.multipliedReportingOverflow(by: 60)
        if overflowMinutes { return nil }
        let (totalSeconds, overflowSeconds) = minutesSeconds.addingReportingOverflow(seconds)
        if overflowSeconds { return nil }
        let (totalMillis, overflowMillis) = totalSeconds.multipliedReportingOverflow(by: 1000)
        if overflowMillis { return nil }
        let (result, overflowResult) = totalMillis.addingReportingOverflow(millis)
        if overflowResult { return nil }
        return result
    }

    private static func parseEnhancedLine(_ raw: String, stamp: LineStamp) -> LyricsLine {
        if let parsed = parseParenthesizedWords(raw, stamp: stamp), !parsed.words.isEmpty {
            return LyricsLine(timeMS: stamp.start, endTimeMS: stamp.end, text: parsed.text, words: parsed.words)
        }
        if let parsed = parseAngleWords(raw, stamp: stamp), !parsed.words.isEmpty {
            return LyricsLine(timeMS: stamp.start, endTimeMS: stamp.end, text: parsed.text, words: parsed.words)
        }
        return LyricsLine(timeMS: stamp.start, endTimeMS: stamp.end, text: raw, words: [])
    }

    /// NetEase-style karaoke form: `word (offsetMS,durationMS)word …` where
    /// each word's time is relative to the line's start stamp.
    private static func parseParenthesizedWords(
        _ raw: String,
        stamp: LineStamp
    ) -> (words: [LyricsWord], text: String)? {
        var words: [LyricsWord] = []
        var text = ""
        var pos = raw.startIndex
        let endIndex = raw.endIndex
        while pos < endIndex {
            if raw[pos] != "(" {
                text.append(raw[pos])
                pos = raw.index(after: pos)
                continue
            }
            guard let close = raw[pos...].firstIndex(of: ")") else {
                text.append(raw[pos])
                pos = raw.index(after: pos)
                continue
            }
            let inner = String(raw[raw.index(after: pos)..<close])
            let parts = inner.split(separator: ",", omittingEmptySubsequences: false)
            let offset = parts.count >= 2
                ? Int(String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines))
                : nil
            let duration = parts.count >= 2
                ? Int(String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines))
                : nil
            if let offset, offset >= 0, let duration, duration >= 0 {
                let wordStart = raw.index(after: close)
                let nextOpen = raw[wordStart...].firstIndex(of: "(")
                let wordEnd = nextOpen ?? endIndex
                let word = String(raw[wordStart..<wordEnd])
                text += word
                words.append(LyricsWord(
                    text: word,
                    startMS: stamp.start + offset,
                    endMS: stamp.start + offset + duration
                ))
                pos = wordEnd
            } else {
                text += String(raw[pos...close])
                pos = raw.index(after: close)
            }
        }
        if words.isEmpty { return nil }
        return (words, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Enhanced LRC: `<mm:ss.xx>` word boundaries inside the line text.
    private static func parseAngleWords(
        _ raw: String,
        stamp: LineStamp
    ) -> (words: [LyricsWord], text: String)? {
        var words: [LyricsWord] = []
        var plain = ""
        var start = stamp.start
        var pos = raw.startIndex
        let endIndex = raw.endIndex
        // A line without any `<mm:ss>` boundary is plain LRC, not enhanced:
        // do not wrap its whole text into a single word.
        var sawBoundary = false

        func appendTail(_ tail: String) {
            plain += tail
            if sawBoundary, !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                var end = start
                if let stampEnd = stamp.end, stampEnd > start { end = stampEnd }
                words.append(LyricsWord(text: tail, startMS: start, endMS: end))
            }
        }

        while pos < endIndex {
            guard let open = raw[pos...].firstIndex(of: "<") else {
                appendTail(String(raw[pos...]))
                break
            }
            guard let close = raw[open...].firstIndex(of: ">") else {
                appendTail(String(raw[pos...]))
                break
            }
            let boundaryText = String(raw[raw.index(after: open)..<close])
            guard let boundary = parseLRCTime(boundaryText) else {
                plain += String(raw[pos...close])
                pos = raw.index(after: close)
                continue
            }
            sawBoundary = true
            let text = String(raw[pos..<open])
            plain += text
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                words.append(LyricsWord(text: text, startMS: start, endMS: boundary))
            }
            start = boundary
            pos = raw.index(after: close)
        }
        if !sawBoundary || words.isEmpty { return nil }
        return (words, plain.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func shiftLine(_ line: LyricsLine, offset: Int) -> LyricsLine {
        LyricsLine(
            timeMS: line.timeMS.map { shiftMS($0, by: offset) },
            endTimeMS: line.endTimeMS.map { shiftMS($0, by: offset) },
            text: line.text,
            words: line.words.map { word in
                LyricsWord(
                    text: word.text,
                    startMS: word.startMS.map { shiftMS($0, by: offset) },
                    endMS: word.endMS.map { shiftMS($0, by: offset) }
                )
            }
        )
    }

    private static func shiftMS(_ value: Int, by offset: Int) -> Int {
        if offset >= 0 {
            let (result, overflow) = value.addingReportingOverflow(offset)
            return overflow ? Int.max : result
        }
        let magnitude = offset == Int.min ? Int.max : -offset
        if magnitude >= value { return 0 }
        return value - magnitude
    }

    /// Stable sort by start time: timed lines ascending, untimed lines after
    /// them, original order preserved on ties.
    private static func stableSorted(_ lines: [LyricsLine]) -> [LyricsLine] {
        let decorated = Array(lines.enumerated())
        let sorted = decorated.sorted { lhs, rhs in
            let left = lhs.element.timeMS
            let right = rhs.element.timeMS
            if let left, let right {
                if left != right { return left < right }
                return lhs.offset < rhs.offset
            }
            if left == nil && right == nil { return lhs.offset < rhs.offset }
            return left != nil
        }
        return sorted.map { $0.element }
    }

    // MARK: - TTML time helpers

    /// Parses a TTML clock value: `ms`, seconds (`12.5s`), `hh:mm:ss(.f)`, or
    /// LRC-style `mm:ss.xx`. Returns milliseconds.
    fileprivate static func parseTTMLTime(_ value: String) -> Int? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("ms") {
            let number = String(trimmed.dropLast(2))
            guard let parsed = Double(number), parsed.isFinite, parsed >= 0 else { return nil }
            return intMillis(parsed)
        }
        if trimmed.hasSuffix("s") {
            let number = String(trimmed.dropLast())
            guard let parsed = Double(number), parsed.isFinite, parsed >= 0 else { return nil }
            return intMillis(parsed * 1000)
        }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 3 {
            guard let hours = Double(String(parts[0])),
                  let minutes = Double(String(parts[1])),
                  let seconds = Double(String(parts[2])),
                  hours.isFinite, minutes.isFinite, seconds.isFinite,
                  hours >= 0, minutes >= 0, seconds >= 0 else {
                return nil
            }
            return intMillis((hours * 3600 + minutes * 60 + seconds) * 1000)
        }
        return parseLRCTime(trimmed)
    }

    private static func intMillis(_ value: Double) -> Int? {
        guard value.isFinite, value >= 0, value < Double(Int.max) else { return nil }
        return Int(value)
    }

    fileprivate static func localName(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") {
            return String(name[name.index(after: colon)...])
        }
        return name
    }

    fileprivate static func attribute(_ name: String, in attributes: [String: String]) -> String? {
        if let direct = attributes[name] { return direct }
        for (key, value) in attributes where localName(key) == name {
            return value
        }
        return nil
    }
}

/// Result of scanning a TTML document: lyric lines plus the duration stated
/// on `<body dur="…">` in seconds, when present.
struct TTMLParseResult: Equatable, Sendable {
    let lines: [LyricsLine]
    let bodyDuration: Double?
}

// MARK: - XMLParser delegate

private final class TTMLParserDelegate: NSObject, XMLParserDelegate {

    private struct Paragraph {
        var start: Int?
        var end: Int?
        var text: String = ""
        var words: [LyricsWord] = []
    }

    private struct Span {
        var start: Int?
        var end: Int?
        var text: String = ""
    }

    var lines: [LyricsLine] = []
    var bodyDurationMS: Int?

    private var paragraph: Paragraph?
    private var span: Span?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch LyricsParser.localName(elementName) {
        case "p":
            paragraph = Paragraph(
                start: LyricsParser.parseTTMLTime(LyricsParser.attribute("begin", in: attributeDict) ?? ""),
                end: LyricsParser.parseTTMLTime(LyricsParser.attribute("end", in: attributeDict) ?? "")
            )
        case "span":
            if paragraph != nil {
                span = Span(
                    start: LyricsParser.parseTTMLTime(LyricsParser.attribute("begin", in: attributeDict) ?? ""),
                    end: LyricsParser.parseTTMLTime(LyricsParser.attribute("end", in: attributeDict) ?? "")
                )
            }
        case "br":
            if var current = paragraph {
                current.text += "\n"
                paragraph = current
            }
        case "body":
            if bodyDurationMS == nil,
               let raw = LyricsParser.attribute("dur", in: attributeDict),
               let ms = LyricsParser.parseTTMLTime(raw) {
                bodyDurationMS = ms
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard var current = paragraph else { return }
        current.text += string
        paragraph = current
        if var currentSpan = span {
            currentSpan.text += string
            span = currentSpan
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard let text = String(data: CDATABlock, encoding: .utf8),
              var current = paragraph else {
            return
        }
        current.text += text
        paragraph = current
        if var currentSpan = span {
            currentSpan.text += text
            span = currentSpan
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch LyricsParser.localName(elementName) {
        case "span":
            if let currentSpan = span, var currentParagraph = paragraph {
                let start = currentSpan.start ?? currentParagraph.start
                let end = currentSpan.end ?? currentParagraph.end
                if let start, let end,
                   !currentSpan.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    currentParagraph.words.append(LyricsWord(
                        text: currentSpan.text,
                        startMS: start,
                        endMS: end
                    ))
                }
                paragraph = currentParagraph
            }
            span = nil
        case "p":
            if let currentParagraph = paragraph {
                let text = currentParagraph.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty || currentParagraph.start != nil {
                    lines.append(LyricsLine(
                        timeMS: currentParagraph.start,
                        endTimeMS: currentParagraph.end,
                        text: text,
                        words: currentParagraph.words
                    ))
                }
            }
            paragraph = nil
            span = nil
        default:
            break
        }
    }
}
