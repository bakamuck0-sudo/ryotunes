import XCTest
@testable import Ryotunes

final class KaraokeTests: XCTestCase {

    private func word(_ text: String, _ start: Int, _ end: Int, spaceBefore: Bool = false) -> KaraokeWord {
        KaraokeWord(text: text, startMS: start, endMS: end, spaceBefore: spaceBefore)
    }

    func testPrepareKeepsSaneSourceWords() {
        let line = LyricsLine(
            timeMS: 1_000,
            endTimeMS: 3_000,
            text: "still water",
            words: [
                LyricsWord(text: "still", startMS: 1_100, endMS: 1_700),
                LyricsWord(text: "water", startMS: 1_750, endMS: 2_500),
            ]
        )
        let prepared = LyricsKaraoke.prepare(lines: [line])
        XCTAssertEqual(prepared.count, 1)
        XCTAssertEqual(prepared[0].lineIndex, 0)
        XCTAssertEqual(prepared[0].startMS, 1_000)
        XCTAssertEqual(prepared[0].endMS, 3_000)
        XCTAssertFalse(prepared[0].rtl)
        XCTAssertEqual(prepared[0].words, [
            word("still", 1_100, 1_700),
            word("water", 1_750, 2_500, spaceBefore: true),
        ])
    }

    func testPrepareClampsSmallSourceOvershoot() {
        let line = LyricsLine(
            timeMS: 1_000,
            endTimeMS: 3_000,
            text: "late",
            words: [LyricsWord(text: "late", startMS: 990, endMS: 3_035)]
        )
        let prepared = LyricsKaraoke.prepare(lines: [line])
        XCTAssertEqual(prepared.count, 1)
        XCTAssertEqual(prepared[0].words, [word("late", 1_000, 3_000)])
    }

    func testPrepareRejectsInvalidSourceWordsAndEstimates() {
        let line = LyricsLine(
            timeMS: 1_000,
            endTimeMS: 3_000,
            text: "one two",
            words: [LyricsWord(text: "one", startMS: 900, endMS: 1_500)]
        )
        let prepared = LyricsKaraoke.prepare(lines: [line])
        XCTAssertEqual(prepared.count, 1)
        XCTAssertEqual(prepared[0].words.map(\.text), ["one", "two"])
        XCTAssertEqual(prepared[0].words[1].spaceBefore, true)
    }

    func testPrepareDetectsRTLDirection() {
        let line = LyricsLine(timeMS: 1_000, endTimeMS: 3_000, text: "אחת שתיים שלוש")
        let prepared = LyricsKaraoke.prepare(lines: [line])
        XCTAssertEqual(prepared.count, 1)
        XCTAssertTrue(prepared[0].rtl)
        XCTAssertEqual(prepared[0].words.map(\.text), ["אחת", "שתיים", "שלוש"])
    }

    func testPrepareEstimatesSpacesAndCJK() {
        let lines = [
            LyricsLine(timeMS: 1_000, endTimeMS: 4_000, text: "soft  signal"),
            LyricsLine(timeMS: 5_000, endTimeMS: 7_000, text: "夜汽車"),
        ]
        let prepared = LyricsKaraoke.prepare(lines: lines)
        XCTAssertEqual(prepared.map(\.lineIndex), [0, 1])
        XCTAssertEqual(prepared[0].words.map(\.text), ["soft", "signal"])
        XCTAssertFalse(prepared[0].words[0].spaceBefore)
        XCTAssertTrue(prepared[0].words[1].spaceBefore)
        XCTAssertEqual(prepared[1].words.map(\.text), ["夜", "汽", "車"])
        XCTAssertTrue(prepared[1].words.allSatisfy { !$0.spaceBefore })
    }

    func testPrepareUsesEndBeforeNextLine() {
        let withEnd = [
            LyricsLine(timeMS: 1_000, endTimeMS: 2_000, text: "one two"),
            LyricsLine(timeMS: 9_000, text: "later"),
        ]
        let explicit = LyricsKaraoke.prepare(lines: withEnd)
        XCTAssertEqual(explicit.count, 2)
        let explicitEnd = explicit[0].words.last?.endMS ?? 0
        XCTAssertLessThanOrEqual(explicitEnd, 1_880)

        let withNext = [
            LyricsLine(timeMS: 1_000, text: "one two"),
            LyricsLine(timeMS: 2_100, text: "next"),
        ]
        let next = LyricsKaraoke.prepare(lines: withNext)
        XCTAssertEqual(next.count, 2)
        XCTAssertEqual(next[0].endMS, 2_100)
        XCTAssertLessThanOrEqual(next[0].words.last?.endMS ?? 0, 1_980)
    }

    func testPrepareCapsInstrumentalGapAndLastLine() {
        let lines = [
            LyricsLine(timeMS: 1_000, text: "brief line"),
            LyricsLine(timeMS: 61_000, text: "last line"),
        ]
        let prepared = LyricsKaraoke.prepare(lines: lines)
        XCTAssertEqual(prepared.count, 2)
        let first = prepared[0]
        let firstSpan = (first.words.last?.endMS ?? 0) - (first.words.first?.startMS ?? 0)
        XCTAssertLessThan(firstSpan, 5_000)
        XCTAssertEqual(prepared[1].endMS, 69_000)
        XCTAssertLessThanOrEqual(prepared[1].words.last?.endMS ?? 0, 69_000)
    }

    func testPrepareSkipsUntimedLinesAndPreservesLineIndex() {
        let lines = [
            LyricsLine(text: "untimed"),
            LyricsLine(timeMS: 1_000, endTimeMS: 2_000, text: "one"),
            LyricsLine(text: "also untimed"),
            LyricsLine(timeMS: 3_000, endTimeMS: 4_000, text: "two"),
        ]
        let prepared = LyricsKaraoke.prepare(lines: lines)
        XCTAssertEqual(prepared.map(\.lineIndex), [1, 3])
        XCTAssertEqual(prepared.map { $0.words.map(\.text) }, [["one"], ["two"]])
    }

    func testPrepareSplitKeepsGraphemesAndClosingPunctuation() {
        let cases: [(input: String, expected: [String])] = [
            ("か\u{3099}、き。", ["か\u{3099}、", "き。"]),
            ("\u{1109}\u{1161}\u{1105}\u{1161}\u{11BC}", ["\u{1109}\u{1161}", "\u{1105}\u{1161}\u{11BC}"]),
        ]
        for test in cases {
            let line = LyricsLine(timeMS: 1_000, endTimeMS: 3_000, text: test.input)
            let prepared = LyricsKaraoke.prepare(lines: [line])
            XCTAssertEqual(prepared[0].words.map(\.text), test.expected, "split \(test.input)")
        }
    }

    func testPrepareSplitThaiKeepsMarksWithBase() {
        let line = LyricsLine(timeMS: 1_000, endTimeMS: 3_000, text: "ภาษาไทย")
        let prepared = LyricsKaraoke.prepare(lines: [line])
        let words = prepared[0].words
        XCTAssertGreaterThanOrEqual(words.count, 2)
        for word in words {
            if word.text.unicodeScalars.count == 1,
               let scalar = word.text.unicodeScalars.first {
                XCTAssertNotEqual(scalar.properties.generalCategory, .nonspacingMark)
            }
        }
    }

    func testProgressAtWordEdges() {
        let target = word("x", 1_000, 1_400)
        let cases: [(Int, Double)] = [
            (999, 0), (1_000, 0), (1_100, 0.25), (1_200, 0.5),
            (1_399, 0.9975), (1_400, 1), (1_500, 1),
        ]
        for (position, expected) in cases {
            XCTAssertEqual(
                LyricsKaraoke.progress(word: target, positionMS: position),
                expected,
                accuracy: 0.0001,
                "progress at \(position)"
            )
        }
    }

    func testProgressSettlesZeroLengthWord() {
        let target = word("x", 1_000, 1_000)
        XCTAssertEqual(LyricsKaraoke.progress(word: target, positionMS: 999), 0)
        XCTAssertEqual(LyricsKaraoke.progress(word: target, positionMS: 1_000), 1)
    }
}
