import Foundation

/// What a lyrics request names: the song every remote provider searches for
/// and the matcher compares candidates against. Mirrors Go's `query` in
/// `internal/lyrics/clean.go`.
struct LyricsQuery: Equatable, Sendable {
    let title: String
    let artists: String
    let album: String?
    let duration: Double?
    /// True for a slowed/sped-up/nightcore/reverb/8D upload, whose timing does
    /// not follow the original recording.
    let variant: Bool

    init(title: String, artists: String, album: String? = nil, duration: Double? = nil, variant: Bool = false) {
        self.title = title
        self.artists = artists
        self.album = album
        self.duration = duration
        self.variant = variant
    }
}

/// What a provider says about one candidate result.
struct LyricsCandidate: Equatable, Sendable {
    let title: String
    let artists: String
    /// Seconds; `nil` or `<= 0` means unknown.
    let duration: Double?

    init(title: String, artists: String = "", duration: Double? = nil) {
        self.title = title
        self.artists = artists
        self.duration = duration
    }
}

/// How a matched candidate's timings relate to the requested recording.
struct LyricsTiming: Equatable, Sendable {
    /// Multiplies every time; `nil` keeps them as they are.
    let ratio: Double?
    /// Drops all timings: they cannot follow this recording.
    let unsynced: Bool

    static let asIs = LyricsTiming(ratio: nil, unsynced: false)

    func apply(to lyrics: Lyrics) -> Lyrics {
        if unsynced { return LyricsMatcher.stripTiming(lyrics) }
        if let ratio = ratio { return LyricsMatcher.retime(lyrics, ratio: ratio) }
        return lyrics
    }
}

/// Pure text matching and timing helpers for lyrics lookup. Mirrors Go
/// `internal/lyrics/{match.go,clean.go,lrcred.go}`.
enum LyricsMatcher {

    /// How far a candidate's length may sit from ours and still be the same
    /// cut of the same recording.
    static let durationTolerance: Double = 5.0

    /// A tempo variant is retimed from the original only when its length is a
    /// plausible slowdown or speedup of the original's.
    static let variantRatio: ClosedRange<Double> = 0.6...1.5

    // MARK: - Normalization

    /// Folds text for comparison: lowercase → NFKD → drop combining marks →
    /// keep letters and digits → collapse every other scalar to a single
    /// space → trim.
    static func normalize(_ value: String) -> String {
        let folded = value.lowercased().decomposedStringWithCompatibilityMapping
        var out = String()
        out.reserveCapacity(folded.utf8.count)
        var pendingSpace = false
        for scalar in folded.unicodeScalars {
            let category = scalar.properties.generalCategory
            if category == .nonspacingMark { continue }
            if isLetter(category) || category == .decimalNumber {
                if pendingSpace && !out.isEmpty {
                    out.append(" ")
                }
                out.unicodeScalars.append(scalar)
                pendingSpace = false
            } else {
                pendingSpace = true
            }
        }
        return out
    }

    private static func isLetter(_ category: Unicode.GeneralCategory) -> Bool {
        switch category {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            return true
        default:
            return false
        }
    }

    // MARK: - Title cleaning

    /// Cleans a title the same way for requests and candidates so
    /// "Song (Remastered 2011)" and "Song" compare equal. Strips channel
    /// decoration (` - Topic`, `VEVO`), bracketed decoration `()[]【】`
    /// (including nested brackets), trailing ` - ` / ` | ` decoration
    /// segments, and `feat.` / `ft.` tails. Reports whether a tempo variant
    /// word (slowed, reverb, nightcore, daycore, 8D, sped up) was found.
    static func cleanTitle(_ title: String) -> (title: String, variant: Bool) {
        let channel = cleanChannel(title)
        let (decorated, decorationVariant) = stripDecoration(channel)
        let (cleaned, tailVariant) = stripTail(decorated)
        let variant = decorationVariant || tailVariant
        if cleaned.isEmpty {
            return (title.trimmingCharacters(in: .whitespacesAndNewlines), variant)
        }
        return (cleaned, variant)
    }

    /// Drops what YouTube adds to an artist channel name: a trailing
    /// ` - Topic` or `VEVO` suffix.
    static func cleanChannel(_ artists: String) -> String {
        var value = artists.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = value.lowercased()
        if value.count > 8, lower.hasSuffix(" - topic") {
            value = String(value.dropLast(8)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if value.count > 4, value.lowercased().hasSuffix("vevo") {
            value = String(value.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    /// Builds the request query for a track: cleans the artist channel, strips
    /// title decoration, splits an "Artist - Title" upload title when the
    /// credit supports it, and cuts `feat.` / tempo tails.
    static func makeQuery(title: String, artists: [String], album: String?, duration: Double?) -> LyricsQuery {
        let rawArtists = artists.joined(separator: ", ")
        var artistText = cleanChannel(rawArtists)
        let trimmedAlbum = (album ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let channelTitle = cleanChannel(title)
        let (strippedTitle, decorationVariant) = stripDecoration(channelTitle)
        var titleText = strippedTitle
        if let split = splitArtistTitle(titleText) {
            if !artistText.isEmpty && artistsOverlap(split.left, artistText) {
                titleText = split.right
            } else if trimmedAlbum.isEmpty {
                titleText = split.right
                artistText = split.left
            }
        }
        let (tailTitle, tailVariant) = stripTail(titleText)
        titleText = tailTitle
        if titleText.isEmpty {
            titleText = title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if artistText.isEmpty {
            artistText = rawArtists.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let knownDuration: Double?
        if let duration, duration > 0 {
            knownDuration = duration
        } else {
            knownDuration = nil
        }
        return LyricsQuery(
            title: titleText,
            artists: artistText,
            album: trimmedAlbum.isEmpty ? nil : trimmedAlbum,
            duration: knownDuration,
            variant: decorationVariant || tailVariant
        )
    }

    private static let bracketPairs: [Character: Character] = [
        "(": ")",
        "[": "]",
        "【": "】",
    ]

    private static func stripDecoration(_ title: String) -> (title: String, variant: Bool) {
        var variant = false
        var out = ""
        let runes = Array(title)
        var i = 0
        while i < runes.count {
            let current = runes[i]
            guard let closer = bracketPairs[current] else {
                out.append(current)
                i += 1
                continue
            }
            var end = -1
            var depth = 0
            var j = i + 1
            while j < runes.count && end < 0 {
                if runes[j] == current {
                    depth += 1
                } else if runes[j] == closer {
                    if depth == 0 { end = j }
                    depth -= 1
                }
                j += 1
            }
            if end < 0 {
                out.append(current)
                i += 1
                continue
            }
            let inner = String(runes[(i + 1)..<end])
            let (decoration, isVariant) = classifyDecoration(inner)
            if decoration {
                variant = variant || isVariant
                out.append(" ")
            } else {
                out += String(runes[i...end])
            }
            i = end + 1
        }
        var cleaned = out.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let separators = [" - ", " \u{2013} ", " \u{2014} ", " | ", " // "]
        while true {
            var cut = -1
            var width = 0
            for separator in separators {
                guard let range = cleaned.range(of: separator, options: .backwards) else { continue }
                let index = cleaned.distance(from: cleaned.startIndex, to: range.lowerBound)
                if index > cut {
                    cut = index
                    width = separator.count
                }
            }
            if cut <= 0 { break }
            let tailStart = cleaned.index(cleaned.startIndex, offsetBy: cut + width)
            let tail = String(cleaned[tailStart...])
            let (decoration, isVariant) = classifyDecoration(tail)
            if !decoration { break }
            variant = variant || isVariant
            let headEnd = cleaned.index(cleaned.startIndex, offsetBy: cut)
            cleaned = String(cleaned[..<headEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (cleaned, variant)
    }

    private static func classifyDecoration(_ text: String) -> (decoration: Bool, variant: Bool) {
        let words = normalize(text).split(separator: " ").map { String($0) }
        if words.isEmpty {
            return (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, false)
        }
        var decoration = false
        var variant = false
        for (index, word) in words.enumerated() {
            let next = index + 1 < words.count ? words[index + 1] : ""
            if variantWord(word, next: next) {
                variant = true
            } else if word == "m" && next == "v" {
                decoration = true
            }
            switch word {
            case "official", "video", "audio", "lyric", "lyrics", "visualizer", "visualiser",
                 "mv", "hd", "hq", "4k", "remaster", "remastered", "explicit", "letra", "coded":
                decoration = true
            default:
                break
            }
        }
        switch words[0] {
        case "feat", "ft", "featuring", "prod":
            decoration = true
        default:
            break
        }
        return (decoration || variant, variant)
    }

    private static func variantWord(_ word: String, next: String) -> Bool {
        switch word {
        case "slowed", "reverb", "reverbed", "nightcore", "daycore", "8d", "spedup":
            return true
        case "sped", "speed":
            return next == "up"
        default:
            return false
        }
    }

    /// Splits "Artist - Title" at the first dash.
    private static func splitArtistTitle(_ title: String) -> (left: String, right: String)? {
        var cut: String.Index?
        var width = 0
        for separator in [" - ", " \u{2013} ", " \u{2014} "] {
            guard let range = title.range(of: separator), range.lowerBound > title.startIndex else { continue }
            if cut == nil || range.lowerBound < cut! {
                cut = range.lowerBound
                width = separator.count
            }
        }
        guard let cut else { return nil }
        let left = String(title[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rightStart = title.index(cut, offsetBy: width)
        let right = String(title[rightStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, !right.isEmpty else { return nil }
        return (left, right)
    }

    /// Cuts an unbracketed `ft.`/`feat.` tail and trailing tempo words
    /// ("Song slowed + reverb"), reporting the latter as a variant.
    private static func stripTail(_ title: String) -> (title: String, variant: Bool) {
        var working = title
        for marker in [" feat. ", " feat ", " featuring ", " ft. ", " ft "] {
            if let range = working.range(of: marker, options: .caseInsensitive),
               range.lowerBound > working.startIndex {
                working = String(working[..<range.lowerBound])
            }
        }
        let fields = working.split(whereSeparator: { $0.isWhitespace }).map { String($0) }
        var keep = fields.count
        var strong = false
        while keep > 1 {
            let word = normalize(fields[keep - 1])
            let next = keep < fields.count ? normalize(fields[keep]) : ""
            if variantWord(word, next: next) {
                strong = true
            } else if !word.isEmpty && word != "up" {
                break
            }
            keep -= 1
        }
        if !strong {
            return (fields.joined(separator: " "), false)
        }
        return (fields[0..<keep].joined(separator: " "), true)
    }

    // MARK: - Artists

    /// True when two artist credits share an artist. An empty credit matches
    /// anything: the title then decides alone.
    static func artistsOverlap(_ want: String, _ got: String) -> Bool {
        let wantNames = splitArtists(want)
        let gotNames = splitArtists(got)
        if wantNames.isEmpty || gotNames.isEmpty { return true }
        for name in wantNames {
            for other in gotNames where name == other {
                return true
            }
        }
        return false
    }

    /// Every credited artist, folded to letters and digits without spaces so
    /// "TaylorSwift" and "Taylor Swift" agree.
    private static func splitArtists(_ value: String) -> [String] {
        var lower = " " + value.lowercased() + " "
        let separators = [
            " feat. ", " feat ", " featuring ", " ft. ", " ft ",
            " & ", ",", ";", " x ", "、", "/", " with ", " vs. ", " vs ",
        ]
        for separator in separators {
            lower = lower.replacingOccurrences(of: separator, with: "\u{0}")
        }
        var names: [String] = []
        let whole = normalize(value).replacingOccurrences(of: " ", with: "")
        if !whole.isEmpty { names.append(whole) }
        for part in lower.components(separatedBy: "\u{0}") {
            let name = normalize(part).replacingOccurrences(of: " ", with: "")
            if !name.isEmpty && name != whole {
                names.append(name)
            }
        }
        return names
    }

    /// The leading artist of a credit string, split on the usual separators.
    static func firstArtist(_ artists: String) -> String {
        let trimmed = artists.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        for separator in [",", ";", " & ", " feat. ", " feat ", " ft. ", " ft ", " / "] {
            if let range = trimmed.range(of: separator, options: .caseInsensitive),
               range.lowerBound > trimmed.startIndex {
                return String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return trimmed
    }

    // MARK: - Similarity

    /// Dice coefficient over letter/digit bigrams of normalized titles. Exact
    /// equals score 1; lrc.red's title gate is 0.72.
    static func diceSimilarity(_ a: String, _ b: String) -> Double {
        let left = normalize(a)
        let right = normalize(b)
        if left == right { return 1 }
        if left.isEmpty || right.isEmpty { return 0 }
        let leftGrams = bigrams(left)
        let rightGrams = bigrams(right)
        let leftCount = leftGrams.values.reduce(0, +)
        let rightCount = rightGrams.values.reduce(0, +)
        if leftCount == 0 || rightCount == 0 { return 0 }
        var overlap = 0
        for (gram, count) in leftGrams {
            overlap += min(count, rightGrams[gram] ?? 0)
        }
        return 2 * Double(overlap) / Double(leftCount + rightCount)
    }

    private static func bigrams(_ value: String) -> [String: Int] {
        let characters = Array(value)
        if characters.count < 2 {
            return [value: 1]
        }
        var out: [String: Int] = [:]
        out.reserveCapacity(characters.count - 1)
        for index in 0..<(characters.count - 1) {
            let gram = String(characters[index...index + 1])
            out[gram, default: 0] += 1
        }
        return out
    }

    // MARK: - Timing

    /// Scales line and word times by `ratio`. When `ratio` is outside
    /// `variantRatio` (or not finite) the timing is dropped instead: it cannot
    /// follow this recording.
    static func retime(_ lyrics: Lyrics, ratio: Double) -> Lyrics {
        guard !lyrics.instrumental else { return lyrics }
        guard ratio.isFinite, variantRatio.contains(ratio) else {
            return stripTiming(lyrics)
        }
        if ratio == 1 { return lyrics }
        let lines = lyrics.lines.map { line -> LyricsLine in
            LyricsLine(
                timeMS: scaled(line.timeMS, ratio: ratio),
                endTimeMS: scaled(line.endTimeMS, ratio: ratio),
                text: line.text,
                words: line.words.map { word in
                    LyricsWord(
                        text: word.text,
                        startMS: scaled(word.startMS, ratio: ratio),
                        endMS: scaled(word.endMS, ratio: ratio)
                    )
                },
                romanized: line.romanized
            )
        }
        return Lyrics(source: lyrics.source, synced: lyrics.synced, instrumental: false, lines: lines)
    }

    private static func scaled(_ value: Int?, ratio: Double) -> Int? {
        guard let value else { return nil }
        let result = (Double(value) * ratio).rounded()
        guard result.isFinite, result >= 0, result < Double(Int.max) else { return Int.max }
        return Int(result)
    }

    /// Drops all timing: `synced` becomes false, lines keep their text.
    static func stripTiming(_ lyrics: Lyrics) -> Lyrics {
        guard !lyrics.instrumental else { return lyrics }
        let lines = lyrics.lines.map { line in
            LyricsLine(timeMS: nil, endTimeMS: nil, text: line.text, words: [], romanized: line.romanized)
        }
        return Lyrics(source: lyrics.source, synced: false, instrumental: false, lines: lines)
    }

    // MARK: - Matching

    /// True when the candidate names the requested song (same cleaned title,
    /// shared artist) and its length is compatible (within `durationTolerance`,
    /// unknown, or a plausible tempo-variant ratio).
    static func matches(query: LyricsQuery, candidateTitle: String, artist: String, duration: Double?) -> Bool {
        match(query: query, candidateTitle: candidateTitle, artist: artist, duration: duration) != nil
    }

    /// Timing decision for a single candidate, or `nil` when it is not the
    /// requested song.
    static func match(query: LyricsQuery, candidateTitle: String, artist: String, duration: Double?) -> LyricsTiming? {
        match(
            query: query,
            candidate: LyricsCandidate(title: candidateTitle, artists: artist, duration: duration)
        )
    }

    static func match(query: LyricsQuery, candidate: LyricsCandidate) -> LyricsTiming? {
        pick(query: query, candidates: [candidate])?.timing
    }

    /// Chooses the candidate whose lyrics belong to `query` and how to retime
    /// them. Mirrors Go's `pick`: a name mismatch never matches; among name
    /// matches the one within `durationTolerance` wins as-is; a tempo variant
    /// takes the first name match whose length makes a plausible tempo change
    /// and scales its times, or failing that any name match without its times.
    static func pick(query: LyricsQuery, candidates: [LyricsCandidate]) -> (index: Int, timing: LyricsTiming)? {
        var named: [(index: Int, candidate: LyricsCandidate)] = []
        for (index, raw) in candidates.enumerated() {
            var candidate = raw
            if let duration = candidate.duration, duration <= 0 {
                candidate = LyricsCandidate(title: candidate.title, artists: candidate.artists, duration: nil)
            }
            if candidateMatches(query: query, candidate: candidate) {
                named.append((index, candidate))
            }
        }
        guard let first = named.first else { return nil }
        guard let ours = query.duration else {
            return (first.index, LyricsTiming(ratio: nil, unsynced: query.variant))
        }

        var best: Int?
        var bestDistance = Double.infinity
        var unknown: Int?
        for (position, item) in named.enumerated() {
            guard let duration = item.candidate.duration else {
                if unknown == nil { unknown = position }
                continue
            }
            let distance = abs(duration - ours)
            if distance <= durationTolerance && distance < bestDistance {
                best = position
                bestDistance = distance
            }
        }
        if let best {
            return (named[best].index, .asIs)
        }
        if !query.variant {
            if let unknown {
                return (named[unknown].index, .asIs)
            }
            return nil
        }
        for item in named {
            guard let duration = item.candidate.duration, duration > 0 else { continue }
            let ratio = ours / duration
            if variantRatio.contains(ratio) {
                return (item.index, LyricsTiming(ratio: ratio, unsynced: false))
            }
        }
        return (first.index, LyricsTiming(ratio: nil, unsynced: true))
    }

    private static func candidateMatches(query: LyricsQuery, candidate: LyricsCandidate) -> Bool {
        let wanted = normalize(cleanTitle(query.title).title)
        let got = normalize(cleanTitle(candidate.title).title)
        guard wanted == got else { return false }
        return artistsOverlap(query.artists, candidate.artists)
    }
}
