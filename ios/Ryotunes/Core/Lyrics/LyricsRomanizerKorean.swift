import Foundation

/// Korean Hangul romanization, ported from Go `internal/lyrics/romanize/korean.go`.
enum LyricsRomanizerKorean {

    private static let initial: [String] = [
        "g", "kk", "n", "d", "tt", "r", "m", "b", "pp", "s", "ss", "", "j", "jj", "ch", "k", "t", "p", "h",
    ]

    private static let vowel: [String] = [
        "a", "ae", "ya", "yae", "eo", "e", "yeo", "ye", "o", "wa", "wae", "oe", "yo", "u", "wo", "we", "wi", "yu", "eu", "eui", "i",
    ]

    private static let finalConsonant: [String] = [
        "", "k", "kk", "k", "n", "n", "n", "t", "l", "k", "m", "p", "t", "t", "p", "l", "m", "p", "p", "t", "t", "ng", "t", "t", "k", "t", "p", "t",
    ]

    static func romanize(_ text: String) -> String {
        var out = String()
        out.reserveCapacity(text.utf8.count)
        var pendingFinal = 0
        for scalar in text.unicodeScalars {
            let value = Int(scalar.value)
            if value < 0xAC00 || value > 0xD7A3 {
                if pendingFinal != 0 {
                    out += finalConsonant[pendingFinal]
                    pendingFinal = 0
                }
                out.unicodeScalars.append(scalar)
                continue
            }

            let index = value - 0xAC00
            let initialIndex = index / (21 * 28)
            let vowelIndex = index % (21 * 28) / 28
            let finalIndex = index % 28
            var skipInitial = false
            if pendingFinal != 0 {
                if let merged = finalBefore(pendingFinal, initialIndex) {
                    out += merged
                    skipInitial = true
                } else {
                    out += finalConsonant[pendingFinal]
                }
            }
            if !skipInitial {
                out += initial[initialIndex]
            }
            out += vowel[vowelIndex]
            pendingFinal = finalIndex
        }
        if pendingFinal != 0 {
            out += finalConsonant[pendingFinal]
        }
        return out
    }

    private static func finalBefore(_ finalIndex: Int, _ nextInitial: Int) -> String? {
        switch (finalIndex, nextInitial) {
        case (1, 2), (1, 5): return "ngn"
        case (1, 6): return "ngm"
        case (1, 11): return "g"
        case (1, 18): return "kh"
        case (2, 2), (2, 5): return "ngn"
        case (2, 6): return "ngm"
        case (2, 11): return "kk"
        case (2, 18): return "kh"
        case (3, 2), (3, 5): return "ngn"
        case (3, 6): return "ngm"
        case (3, 11): return "ks"
        case (3, 18): return "kch"
        case (4, 5): return "ll"
        case (5, 2), (5, 5): return "nn"
        case (5, 6): return "nm"
        case (5, 11): return "nj"
        case (5, 18): return "nch"
        case (6, 5): return "nn"
        case (6, 11): return "nh"
        case (7, 2), (7, 5): return "nn"
        case (7, 6): return "nm"
        case (7, 11): return "d"
        case (7, 18): return "th"
        case (8, 2), (8, 5): return "ll"
        case (8, 11): return "r"
        case (9, 2), (9, 5): return "ngn"
        case (9, 6): return "ngm"
        case (9, 11): return "lg"
        case (9, 18): return "lkh"
        case (10, 2), (10, 5): return "mn"
        case (10, 6): return "mm"
        case (10, 11): return "lm"
        case (10, 18): return "lmh"
        case (11, 2), (11, 5): return "mn"
        case (11, 6): return "mm"
        case (11, 11): return "lb"
        case (11, 18): return "lph"
        case (12, 2), (12, 5): return "nn"
        case (12, 6): return "nm"
        case (12, 11): return "ls"
        case (12, 18): return "lsh"
        case (13, 2), (13, 5): return "nn"
        case (13, 6): return "nm"
        case (13, 11): return "lt"
        case (13, 18): return "lth"
        case (14, 2), (14, 5): return "mn"
        case (14, 6): return "mm"
        case (14, 11): return "lp"
        case (14, 18): return "lph"
        case (15, 2), (15, 5): return "ll"
        case (15, 6): return "lm"
        case (15, 11), (15, 18): return "lh"
        case (16, 5): return "mn"
        case (17, 2), (17, 5): return "mn"
        case (17, 6): return "mm"
        case (17, 11): return "b"
        case (17, 18): return "ph"
        case (18, 2), (18, 5): return "mn"
        case (18, 6): return "mm"
        case (18, 11): return "ps"
        case (18, 18): return "psh"
        case (19, 2), (19, 5): return "nn"
        case (19, 6): return "nm"
        case (19, 11): return "s"
        case (19, 18): return "sh"
        case (20, 2), (20, 5): return "nn"
        case (20, 6): return "nm"
        case (20, 11): return "ss"
        case (20, 18): return "th"
        case (22, 2), (22, 5): return "nn"
        case (22, 6): return "nm"
        case (22, 11): return "j"
        case (22, 18): return "ch"
        case (23, 2), (23, 5): return "nn"
        case (23, 6): return "nm"
        case (23, 11), (23, 18): return "ch"
        case (24, 2), (24, 5): return "ngn"
        case (24, 6): return "ngm"
        case (24, 11): return "k"
        case (24, 18): return "kh"
        case (25, 2), (25, 5): return "nn"
        case (25, 6): return "nm"
        case (25, 11): return "t"
        case (25, 18): return "th"
        case (26, 2), (26, 5): return "mn"
        case (26, 6): return "mm"
        case (26, 11): return "p"
        case (26, 18): return "ph"
        case (27, 0): return "k"
        case (27, 2), (27, 5): return "nn"
        case (27, 6): return "mm"
        case (27, 11): return ""
        case (27, 18): return "t"
        default: return nil
        }
    }
}
