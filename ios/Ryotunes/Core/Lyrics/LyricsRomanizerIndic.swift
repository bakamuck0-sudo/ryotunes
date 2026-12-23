import Foundation

/// Devanagari and Gurmukhi romanization, ported from Go
/// `internal/lyrics/romanize/indic.go`.
enum LyricsRomanizerIndic {

    private enum Vowel: Equatable {
        case inherent
        case explicit
        case dead
    }

    private struct Entry {
        let key: String
        let latin: String
    }

    private struct VowelSign {
        let scalar: Unicode.Scalar
        let latin: String
    }

    private struct Carrier {
        let scalar: Unicode.Scalar
        let alone: String
    }

    private struct Script {
        let consonants: [Entry]
        let vowelSigns: [VowelSign]
        let others: [Entry]
        let virama: Unicode.Scalar
        let gemination: Unicode.Scalar?
        let carriers: [Carrier]
        let modifiers: String
        let vowels: String
    }

    private struct Syllable {
        var consonant: String
        var vowel: Vowel
        var sign: String
        var tail: String
        var doubled: Bool
        var silent: Bool

        init(
            consonant: String = "",
            vowel: Vowel = .inherent,
            sign: String = "",
            tail: String = "",
            doubled: Bool = false,
            silent: Bool = false
        ) {
            self.consonant = consonant
            self.vowel = vowel
            self.sign = sign
            self.tail = tail
            self.doubled = doubled
            self.silent = silent
        }

        var voiced: Bool { vowel != .dead }
    }

    static func romanizeDevanagari(_ text: String) -> String {
        romanize(text, script: devanagari)
    }

    static func romanizeGurmukhi(_ text: String) -> String {
        romanize(text, script: gurmukhi)
    }

    private static func romanize(_ text: String, script: Script) -> String {
        let chars = Array(text.unicodeScalars)
        var out = String()
        out.reserveCapacity(text.utf8.count)
        var word: [Syllable] = []
        word.reserveCapacity(16)
        var doubleNext = false
        var i = 0
        while i < chars.count {
            let r = chars[i]
            if let matched = longestIndic(chars, from: i, script.consonants) {
                i += matched.length
                var syllable = Syllable(consonant: matched.latin, vowel: .inherent, doubled: doubleNext)
                doubleNext = false
                if i < chars.count && chars[i] == script.virama {
                    syllable.vowel = .dead
                    i += 1
                } else if i < chars.count {
                    if let sign = findVowelSign(script.vowelSigns, r: chars[i]) {
                        syllable.vowel = .explicit
                        syllable.sign = sign
                        i += 1
                    }
                }
                word.append(syllable)
                continue
            }
            if let alone = findCarrier(script.carriers, r: r) {
                i += 1
                var carrier = alone
                if i < chars.count {
                    if let sign = findVowelSign(script.vowelSigns, r: chars[i]) {
                        carrier = sign
                        i += 1
                    }
                }
                word.append(Syllable(vowel: .explicit, sign: carrier))
                continue
            }
            if let gemination = script.gemination, r == gemination {
                doubleNext = true
                i += 1
                continue
            }
            if let sign = findVowelSign(script.vowelSigns, r: r) {
                word.append(Syllable(vowel: .explicit, sign: sign))
                i += 1
                continue
            }
            if let matched = longestIndic(chars, from: i, script.others) {
                i += matched.length
                if script.modifiers.unicodeScalars.contains(r),
                   !word.isEmpty,
                   word[word.count - 1].tail.isEmpty {
                    word[word.count - 1].tail = matched.latin
                } else if script.vowels.unicodeScalars.contains(r) {
                    word.append(Syllable(vowel: .explicit, sign: matched.latin))
                } else {
                    flushIndicWord(&out, &word)
                    word.removeAll(keepingCapacity: true)
                    out += matched.latin
                }
                continue
            }
            flushIndicWord(&out, &word)
            word.removeAll(keepingCapacity: true)
            out.unicodeScalars.append(r)
            i += 1
        }
        flushIndicWord(&out, &word)
        return out
    }

    private static func flushIndicWord(_ out: inout String, _ word: inout [Syllable]) {
        if !word.isEmpty {
            for i in stride(from: word.count - 1, through: 0, by: -1) {
                if word[i].vowel != .inherent || word[i].consonant.isEmpty || !word[i].tail.isEmpty {
                    continue
                }
                if i == word.count - 1 {
                    word[i].silent = word.count > 1
                } else {
                    word[i].silent = i > 0
                        && word[i - 1].voiced
                        && !word[i + 1].consonant.isEmpty
                        && word[i + 1].voiced
                        && !word[i + 1].silent
                }
            }
        }
        for syllable in word {
            if syllable.doubled && !syllable.consonant.isEmpty {
                if let first = syllable.consonant.unicodeScalars.first {
                    out.unicodeScalars.append(first)
                }
            }
            out += syllable.consonant
            switch syllable.vowel {
            case .inherent:
                if !syllable.silent {
                    out += "a"
                }
            case .explicit:
                out += syllable.sign
            case .dead:
                break
            }
            out += syllable.tail
        }
    }

    private static func longestIndic(
        _ chars: [Unicode.Scalar],
        from start: Int,
        _ entries: [Entry]
    ) -> (length: Int, latin: String)? {
        var bestLength = 0
        var bestLatin = ""
        for entry in entries {
            var matched = 0
            for r in entry.key.unicodeScalars {
                if start + matched >= chars.count || chars[start + matched] != r {
                    matched = 0
                    break
                }
                matched += 1
            }
            if matched > bestLength {
                bestLength = matched
                bestLatin = entry.latin
            }
        }
        return bestLength > 0 ? (bestLength, bestLatin) : nil
    }

    private static func findVowelSign(_ signs: [VowelSign], r: Unicode.Scalar) -> String? {
        for sign in signs where sign.scalar == r {
            return sign.latin
        }
        return nil
    }

    private static func findCarrier(_ carriers: [Carrier], r: Unicode.Scalar) -> String? {
        for item in carriers where item.scalar == r {
            return item.alone
        }
        return nil
    }

    private static let devanagari = Script(
        consonants: [
            Entry(key: "क", latin: "k"), Entry(key: "ख", latin: "kh"), Entry(key: "ग", latin: "g"), Entry(key: "घ", latin: "gh"), Entry(key: "ङ", latin: "ng"),
            Entry(key: "च", latin: "ch"), Entry(key: "छ", latin: "chh"), Entry(key: "ज", latin: "j"), Entry(key: "झ", latin: "jh"), Entry(key: "ञ", latin: "ny"),
            Entry(key: "ट", latin: "t"), Entry(key: "ठ", latin: "th"), Entry(key: "ड", latin: "d"), Entry(key: "ढ", latin: "dh"), Entry(key: "ण", latin: "n"),
            Entry(key: "त", latin: "t"), Entry(key: "थ", latin: "th"), Entry(key: "द", latin: "d"), Entry(key: "ध", latin: "dh"), Entry(key: "न", latin: "n"),
            Entry(key: "प", latin: "p"), Entry(key: "फ", latin: "ph"), Entry(key: "ब", latin: "b"), Entry(key: "भ", latin: "bh"), Entry(key: "म", latin: "m"),
            Entry(key: "य", latin: "y"), Entry(key: "र", latin: "r"), Entry(key: "ल", latin: "l"), Entry(key: "व", latin: "v"), Entry(key: "श", latin: "sh"),
            Entry(key: "ष", latin: "sh"), Entry(key: "स", latin: "s"), Entry(key: "ह", latin: "h"), Entry(key: "क्ष", latin: "ksh"), Entry(key: "त्र", latin: "tr"),
            Entry(key: "ज्ञ", latin: "gy"), Entry(key: "श्र", latin: "shr"), Entry(key: "क़", latin: "q"), Entry(key: "ख़", latin: "kh"), Entry(key: "ग़", latin: "g"),
            Entry(key: "ज़", latin: "z"), Entry(key: "ड़", latin: "r"), Entry(key: "ढ़", latin: "rh"), Entry(key: "फ़", latin: "f"), Entry(key: "य़", latin: "y"),
        ],
        vowelSigns: [
            VowelSign(scalar: "ा", latin: "aa"), VowelSign(scalar: "ि", latin: "i"), VowelSign(scalar: "ी", latin: "ee"), VowelSign(scalar: "ु", latin: "u"), VowelSign(scalar: "ू", latin: "oo"),
            VowelSign(scalar: "ृ", latin: "ri"), VowelSign(scalar: "े", latin: "e"), VowelSign(scalar: "ै", latin: "ai"), VowelSign(scalar: "ो", latin: "o"), VowelSign(scalar: "ौ", latin: "au"),
        ],
        others: [
            Entry(key: "अ", latin: "a"), Entry(key: "आ", latin: "aa"), Entry(key: "इ", latin: "i"), Entry(key: "ई", latin: "ee"), Entry(key: "उ", latin: "u"),
            Entry(key: "ऊ", latin: "oo"), Entry(key: "ऋ", latin: "ri"), Entry(key: "ए", latin: "e"), Entry(key: "ऐ", latin: "ai"), Entry(key: "ओ", latin: "o"),
            Entry(key: "औ", latin: "au"), Entry(key: "ं", latin: "n"), Entry(key: "ः", latin: "h"), Entry(key: "ँ", latin: "n"), Entry(key: "़", latin: ""),
            Entry(key: "्", latin: ""), Entry(key: "०", latin: "0"), Entry(key: "१", latin: "1"), Entry(key: "२", latin: "2"), Entry(key: "३", latin: "3"),
            Entry(key: "४", latin: "4"), Entry(key: "५", latin: "5"), Entry(key: "६", latin: "6"), Entry(key: "७", latin: "7"), Entry(key: "८", latin: "8"),
            Entry(key: "९", latin: "9"), Entry(key: "ॐ", latin: "Om"), Entry(key: "ऽ", latin: ""), Entry(key: "।", latin: "."), Entry(key: "॥", latin: "."),
        ],
        virama: "्",
        gemination: nil,
        carriers: [],
        modifiers: "ंँः",
        vowels: "अआइईउऊऋएऐओऔ"
    )

    private static let gurmukhi = Script(
        consonants: [
            Entry(key: "ਸ", latin: "s"), Entry(key: "ਹ", latin: "h"), Entry(key: "ਕ", latin: "k"), Entry(key: "ਖ", latin: "kh"), Entry(key: "ਗ", latin: "g"),
            Entry(key: "ਘ", latin: "gh"), Entry(key: "ਙ", latin: "ng"), Entry(key: "ਚ", latin: "ch"), Entry(key: "ਛ", latin: "chh"), Entry(key: "ਜ", latin: "j"),
            Entry(key: "ਝ", latin: "jh"), Entry(key: "ਞ", latin: "ny"), Entry(key: "ਟ", latin: "t"), Entry(key: "ਠ", latin: "th"), Entry(key: "ਡ", latin: "d"),
            Entry(key: "ਢ", latin: "dh"), Entry(key: "ਣ", latin: "n"), Entry(key: "ਤ", latin: "t"), Entry(key: "ਥ", latin: "th"), Entry(key: "ਦ", latin: "d"),
            Entry(key: "ਧ", latin: "dh"), Entry(key: "ਨ", latin: "n"), Entry(key: "ਪ", latin: "p"), Entry(key: "ਫ", latin: "ph"), Entry(key: "ਬ", latin: "b"),
            Entry(key: "ਭ", latin: "bh"), Entry(key: "ਮ", latin: "m"), Entry(key: "ਯ", latin: "y"), Entry(key: "ਰ", latin: "r"), Entry(key: "ਲ", latin: "l"),
            Entry(key: "ਵ", latin: "v"), Entry(key: "ੜ", latin: "r"), Entry(key: "ਸ਼", latin: "sh"), Entry(key: "ਖ਼", latin: "kh"), Entry(key: "ਗ਼", latin: "g"),
            Entry(key: "ਜ਼", latin: "z"), Entry(key: "ਫ਼", latin: "f"), Entry(key: "ਲ਼", latin: "l"),
        ],
        vowelSigns: [
            VowelSign(scalar: "ਾ", latin: "aa"), VowelSign(scalar: "ਿ", latin: "i"), VowelSign(scalar: "ੀ", latin: "ee"), VowelSign(scalar: "ੁ", latin: "u"), VowelSign(scalar: "ੂ", latin: "oo"),
            VowelSign(scalar: "ੇ", latin: "e"), VowelSign(scalar: "ੈ", latin: "ai"), VowelSign(scalar: "ੋ", latin: "o"), VowelSign(scalar: "ੌ", latin: "au"),
        ],
        others: [
            Entry(key: "ਅ", latin: "a"), Entry(key: "ਆ", latin: "aa"), Entry(key: "ਇ", latin: "i"), Entry(key: "ਈ", latin: "ee"), Entry(key: "ਉ", latin: "u"),
            Entry(key: "ਊ", latin: "oo"), Entry(key: "ਏ", latin: "e"), Entry(key: "ਐ", latin: "ai"), Entry(key: "ਓ", latin: "o"), Entry(key: "ਔ", latin: "au"),
            Entry(key: "ੰ", latin: "n"), Entry(key: "ਂ", latin: "n"), Entry(key: "੍", latin: ""), Entry(key: "਼", latin: ""), Entry(key: "ੴ", latin: "Ek Onkar"),
            Entry(key: "੦", latin: "0"), Entry(key: "੧", latin: "1"), Entry(key: "੨", latin: "2"), Entry(key: "੩", latin: "3"), Entry(key: "੪", latin: "4"),
            Entry(key: "੫", latin: "5"), Entry(key: "੬", latin: "6"), Entry(key: "੭", latin: "7"), Entry(key: "੮", latin: "8"), Entry(key: "੯", latin: "9"),
        ],
        virama: "੍",
        gemination: "ੱ",
        carriers: [Carrier(scalar: "ੳ", alone: "o"), Carrier(scalar: "ੲ", alone: "e")],
        modifiers: "ੰਂ",
        vowels: "ਅਆਇਈਉਊਏਐਓਔ"
    )
}
