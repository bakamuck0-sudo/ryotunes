import XCTest
@testable import Ryotunes

final class RomanizeTests: XCTestCase {

    func testRomanizeMatchesGoPairs() {
        let cases: [(name: String, input: String, expected: String?)] = [
            ("latin", "Hello, world! 123", nil),
            ("korean greeting", "안녕하세요", "annyeonghaseyo"),
            ("korean assimilation", "국내 신라 좋아", "gungnae silla joa"),
            ("korean mixed latin", "너를 사랑해 baby", "neoreul saranghae baby"),
            ("chinese", "我爱你", "wo ai ni"),
            ("chinese punctuation", "「月亮代表我的心」", "「yue liang dai biao wo de xin」"),
            ("chinese mixed latin", "爱你baby", "ai ni baby"),
            ("russian", "Я тебя люблю", "Ya tebya lyublyu"),
            ("russian genitive", "Его нет, много дней", "Yevo net, mnogo dney"),
            ("ukrainian", "Слава Україні, моя земля", "Slava Ukrayini, moya zemlia"),
            ("serbian", "Љубав и живот", "Ljubav i život"),
            ("macedonian", "Сѐ што имам и куќа", "Se shto imam i kukja"),
            ("bulgarian", "Обичам те, България", "Obicham te, Balgariya"),
            ("belarusian", "Я ўсё ведаю", "Ya wsyo vedayu"),
            ("kyrgyz", "Өмүр жашоо", "Ömür zhashoo"),
            ("devanagari schwa", "कमल", "kamal"),
            ("devanagari sentence", "मैं तुमसे प्यार करता हूँ", "main tumse pyaar kartaa hoon"),
            ("devanagari nukta and virama", "फ़िल्म", "film"),
            ("gurmukhi", "ਸਤ ਸ੍ਰੀ ਅਕਾਲ", "sat sree akaal"),
            ("gurmukhi addak", "ਪੱਕਾ", "pakkaa"),
            ("gurmukhi carriers", "ਉਹ ਇੱਥੇ ਹੈ", "uh itthe hai"),
            ("mixed runs", "사랑해 / 我爱你 / Привет", "saranghae / wo ai ni / Privet"),
            ("japanese", "君の名は", nil),
            ("kana", "ありがとう", nil),
        ]
        for test in cases {
            XCTAssertEqual(
                LyricsRomanizer.romanize(test.input),
                test.expected,
                "romanize(\(test.name))"
            )
        }
    }

    func testNeedsMatchesGoPairs() {
        let cases: [(String, Bool)] = [
            ("Plain text 123", false),
            ("사랑해", true),
            ("我爱你", true),
            ("Привет", true),
            ("नमस्ते", true),
            ("ਸਤ", true),
            ("君の名は", false),
            ("カタカナ", false),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(LyricsRomanizer.needs(input), expected, "needs(\(input))")
        }
    }

    func testPunctuationSpacingMatchesGo() {
        XCTAssertEqual(LyricsRomanizer.romanize("你好，世界! 42"), "ni hao，shi jie! 42")
    }

    func testApplySetsPerLineReadingsOnlyWhenChanged() {
        let lyrics = Lyrics(
            source: "Test",
            synced: true,
            instrumental: false,
            lines: [
                LyricsLine(timeMS: 1000, text: "안녕하세요"),
                LyricsLine(timeMS: 2000, text: "Saranghae"),
                LyricsLine(timeMS: 3000, text: "Hello"),
                LyricsLine(timeMS: 4000, text: "사랑해"),
            ]
        )
        let applied = LyricsRomanizer.apply(to: lyrics)
        XCTAssertEqual(applied.source, "Test")
        XCTAssertTrue(applied.synced)
        XCTAssertEqual(applied.lines.map(\.text), lyrics.lines.map(\.text))
        XCTAssertEqual(applied.lines[0].romanized, "annyeonghaseyo")
        XCTAssertNil(applied.lines[1].romanized)
        XCTAssertNil(applied.lines[2].romanized)
        XCTAssertEqual(applied.lines[3].romanized, "saranghae")
        XCTAssertEqual(applied.lines[0].timeMS, 1000)
    }

    func testApplyKeepsLineCountMismatchAndInstrumentalUnchanged() {
        let multiline = Lyrics(
            source: "Test",
            synced: false,
            lines: [LyricsLine(text: "안녕\n하세요")]
        )
        XCTAssertEqual(LyricsRomanizer.apply(to: multiline), multiline)

        let instrumental = Lyrics(source: "LRCLIB", synced: false, instrumental: true, lines: [])
        XCTAssertEqual(LyricsRomanizer.apply(to: instrumental), instrumental)

        let latin = Lyrics(source: "Test", synced: false, lines: [LyricsLine(text: "Hello")])
        XCTAssertEqual(LyricsRomanizer.apply(to: latin), latin)
    }
}
