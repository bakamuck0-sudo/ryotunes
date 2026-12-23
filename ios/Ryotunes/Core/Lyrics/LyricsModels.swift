import Foundation

/// One word-level karaoke timing inside a lyric line.
struct LyricsWord: Codable, Equatable, Sendable {
    let text: String
    let startMS: Int?
    let endMS: Int?

    init(text: String, startMS: Int? = nil, endMS: Int? = nil) {
        self.text = text
        self.startMS = startMS
        self.endMS = endMS
    }
}

/// One plain or timed lyric line.
struct LyricsLine: Codable, Equatable, Sendable {
    let timeMS: Int?
    let endTimeMS: Int?
    let text: String
    let words: [LyricsWord]
    /// Output-only romanized reading of `text`; never persisted in the cache.
    let romanized: String?

    init(
        timeMS: Int? = nil,
        endTimeMS: Int? = nil,
        text: String,
        words: [LyricsWord] = [],
        romanized: String? = nil
    ) {
        self.timeMS = timeMS
        self.endTimeMS = endTimeMS
        self.text = text
        self.words = words
        self.romanized = romanized
    }
}

/// A resolved lyric document (contract type, see ios/ARCHITECTURE.md).
///
/// `source` is the display credit ("LRCLIB", "lrc.red", "Local file");
/// `synced` is true when any line carries a start time; `instrumental` marks
/// a timed-less answer that the recording has no vocals.
struct Lyrics: Codable, Equatable, Sendable {
    let source: String
    let synced: Bool
    let instrumental: Bool
    let lines: [LyricsLine]

    init(source: String, synced: Bool, instrumental: Bool = false, lines: [LyricsLine]) {
        self.source = source
        self.synced = synced
        self.instrumental = instrumental
        self.lines = lines
    }

    /// True when the document carries no content at all (an instrumental
    /// answer has no lines but is still a definitive result).
    var isEmpty: Bool {
        !instrumental && lines.isEmpty
    }
}
