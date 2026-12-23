import Foundation

/// Cyrillic language detection and romanization tables, ported from Go
/// `internal/lyrics/romanize/cyrillic.go`.
enum LyricsRomanizerCyrillic {

    enum Language {
        case russian
        case ukrainian
        case belarusian
        case serbian
        case macedonian
        case bulgarian
        case kyrgyz
    }

    static func detectLanguage(_ text: String) -> Language {
        var hasKyrgyz = false
        var hasMacedonian = false
        var hasSerbian = false
        var hasBelarusian = false
        var hasUkrainian = false
        var hasRussianMarker = false
        var hasHardSign = false
        for scalar in text.unicodeScalars {
            if contains("ҢңӨөҮү", scalar) {
                hasKyrgyz = true
            } else if contains("ЃѓЅѕЌќЀѐЍѝ", scalar) {
                hasMacedonian = true
            } else if contains("ЂђЋћЈјЉљЊњЏџ", scalar) {
                hasSerbian = true
            } else if contains("Ўў", scalar) {
                hasBelarusian = true
            } else if contains("ҐґЄєІіЇї", scalar) {
                hasUkrainian = true
            } else if contains("ЫыЭэЁё", scalar) {
                hasRussianMarker = true
            } else if contains("Ъъ", scalar) {
                hasHardSign = true
            }
        }
        if hasKyrgyz { return .kyrgyz }
        if hasMacedonian { return .macedonian }
        if hasSerbian { return .serbian }
        if hasBelarusian { return .belarusian }
        if hasUkrainian { return .ukrainian }
        if !hasRussianMarker && hasHardSign { return .bulgarian }
        return .russian
    }

    private static func contains(_ set: String, _ scalar: Unicode.Scalar) -> Bool {
        set.unicodeScalars.contains(scalar)
    }

    static func romanize(_ text: String, language: Language) -> String {
        var out = String()
        out.reserveCapacity(text.utf8.count * 2)
        var word: [Unicode.Scalar] = []
        word.reserveCapacity(16)
        func flush() {
            if !word.isEmpty {
                romanizeWord(&out, word: word, language: language)
                word.removeAll(keepingCapacity: true)
            }
        }
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x0400 && scalar.value <= 0x04FF && isLetter(scalar) {
                word.append(scalar)
                continue
            }
            flush()
            out.unicodeScalars.append(scalar)
        }
        flush()
        return out
    }

    private static func romanizeWord(_ out: inout String, word: [Unicode.Scalar], language: Language) {
        if word.isEmpty { return }
        var end = word.count
        var genitive = false
        if language == .russian && word.count >= 3 {
            var lower = String()
            lower.reserveCapacity(word.count)
            for scalar in word {
                lower.unicodeScalars.append(scalar)
            }
            lower = lower.lowercased()
            if (lower.hasSuffix("ого") || lower.hasSuffix("его")) && !keepsRussianG(lower) {
                end -= 2
                genitive = true
            }
        }
        for index in 0..<end {
            out += cyrillicRune(language, word: word, index: index, scalar: word[index])
        }
        if genitive {
            out += "vo"
        }
    }

    private static func keepsRussianG(_ word: String) -> Bool {
        switch word {
        case "ого", "много", "немного", "дорого", "строго", "убого", "полого":
            return true
        default:
            return false
        }
    }

    private static func cyrillicRune(
        _ language: Language,
        word: [Unicode.Scalar],
        index: Int,
        scalar: Unicode.Scalar
    ) -> String {
        if (language == .russian || language == .belarusian) && index == 0 {
            if scalar == "е" { return "ye" }
            if scalar == "Е" { return "Ye" }
        }
        if language == .ukrainian && index > 0 && isCyrillicConsonant(word[index - 1]) {
            if scalar == "Ю" { return "Iu" }
            if scalar == "ю" { return "iu" }
            if scalar == "Я" { return "Ia" }
            if scalar == "я" { return "ia" }
        }
        if let reading = languageTable(language)[scalar] {
            return reading
        }
        if let reading = general[scalar] {
            return reading
        }
        return String(scalar)
    }

    private static func isCyrillicConsonant(_ scalar: Unicode.Scalar) -> Bool {
        isLetter(scalar) && !contains("АаЕеЄєИиІіЇїОоУуЮюЯяЫыЭэ", scalar)
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            return true
        default:
            return false
        }
    }

    private static func languageTable(_ language: Language) -> [Unicode.Scalar: String] {
        switch language {
        case .ukrainian: return ukrainianTable
        case .belarusian: return belarusianTable
        case .serbian: return serbianTable
        case .macedonian: return macedonianTable
        case .bulgarian: return bulgarianTable
        case .kyrgyz: return kyrgyzTable
        case .russian: return [:]
        }
    }

    private static let ukrainianTable: [Unicode.Scalar: String] = [
        "Г": "H",
        "г": "h",
        "Ґ": "G",
        "ґ": "g",
        "Є": "Ye",
        "є": "ye",
        "І": "I",
        "і": "i",
        "Ї": "Yi",
        "ї": "yi",
    ]

    private static let belarusianTable: [Unicode.Scalar: String] = [
        "Г": "H",
        "г": "h",
        "Ў": "W",
        "ў": "w",
    ]

    private static let serbianTable: [Unicode.Scalar: String] = [
        "Ж": "Ž",
        "Љ": "Lj",
        "Њ": "Nj",
        "Ц": "C",
        "Ч": "Č",
        "Џ": "Dž",
        "Ш": "Š",
        "Х": "H",
        "ж": "ž",
        "љ": "lj",
        "њ": "nj",
        "ц": "c",
        "ч": "č",
        "џ": "dž",
        "ш": "š",
        "х": "h",
    ]

    private static let macedonianTable: [Unicode.Scalar: String] = [
        "Ѓ": "Gj",
        "Ѕ": "Dz",
        "И": "I",
        "Ј": "J",
        "Љ": "Lj",
        "Њ": "Nj",
        "Ќ": "Kj",
        "Џ": "Dž",
        "Ч": "Č",
        "Ш": "Sh",
        "Ж": "Zh",
        "Ц": "C",
        "Х": "H",
        "ѓ": "gj",
        "ѕ": "dz",
        "и": "i",
        "ј": "j",
        "љ": "lj",
        "њ": "nj",
        "ќ": "kj",
        "џ": "dž",
        "ч": "č",
        "ш": "sh",
        "ж": "zh",
        "ц": "c",
        "х": "h",
        "Ѐ": "E",
        "ѐ": "e",
        "Ѝ": "I",
        "ѝ": "i",
    ]

    private static let bulgarianTable: [Unicode.Scalar: String] = [
        "Ж": "Zh",
        "Ц": "Ts",
        "Ч": "Ch",
        "Ш": "Sh",
        "Щ": "Sht",
        "Ъ": "A",
        "Ь": "Y",
        "Ю": "Yu",
        "Я": "Ya",
        "ж": "zh",
        "ц": "ts",
        "ч": "ch",
        "ш": "sh",
        "щ": "sht",
        "ъ": "a",
        "ь": "y",
        "ю": "yu",
        "я": "ya",
    ]

    private static let kyrgyzTable: [Unicode.Scalar: String] = [
        "Ү": "Ü",
        "ү": "ü",
        "Ы": "Y",
        "ы": "y",
    ]

    private static let general: [Unicode.Scalar: String] = [
        "А": "A",
        "Б": "B",
        "В": "V",
        "Г": "G",
        "Ґ": "G",
        "Д": "D",
        "Ѓ": "Ǵ",
        "Ђ": "Đ",
        "Е": "E",
        "Ё": "Yo",
        "Є": "Ye",
        "Ж": "Zh",
        "З": "Z",
        "Ѕ": "Dz",
        "И": "I",
        "І": "I",
        "Ї": "Yi",
        "Й": "Y",
        "Ј": "Y",
        "К": "K",
        "Л": "L",
        "Љ": "Ly",
        "М": "M",
        "Н": "N",
        "Њ": "Ny",
        "О": "O",
        "П": "P",
        "Р": "R",
        "С": "S",
        "Т": "T",
        "Ћ": "Ć",
        "У": "U",
        "Ў": "Ŭ",
        "Ф": "F",
        "Х": "Kh",
        "Ц": "Ts",
        "Ч": "Ch",
        "Џ": "Dž",
        "Ш": "Sh",
        "Щ": "Shch",
        "Ъ": "ʺ",
        "Ы": "Y",
        "Ь": "ʹ",
        "Э": "E",
        "Ю": "Yu",
        "Я": "Ya",
        "Ѡ": "O",
        "Ѣ": "Ya",
        "Ѧ": "Ya",
        "Ѩ": "Ya",
        "Ѥ": "Ye",
        "Ѫ": "U",
        "Ѭ": "Yu",
        "Ѯ": "Ks",
        "Ѱ": "Ps",
        "Ѳ": "F",
        "Ѵ": "I",
        "Ѷ": "I",
        "Ғ": "Gh",
        "Ҕ": "G",
        "Җ": "Zh",
        "Ҙ": "Dz",
        "Қ": "Q",
        "Ҝ": "K",
        "Ҟ": "K",
        "Ҡ": "K",
        "Ң": "Ng",
        "Ҥ": "Ng",
        "Ҧ": "P",
        "Ҩ": "O",
        "Ҫ": "S",
        "Ҭ": "T",
        "Ү": "U",
        "Ұ": "U",
        "Ҳ": "Kh",
        "Ҵ": "Ts",
        "Ҷ": "Ch",
        "Ҹ": "Ch",
        "Һ": "H",
        "Ҽ": "Ch",
        "Ҿ": "Ch",
        "Ќ": "Ḱ",
        "Ө": "Ö",
        "а": "a",
        "б": "b",
        "в": "v",
        "г": "g",
        "ґ": "g",
        "д": "d",
        "ѓ": "ǵ",
        "ђ": "đ",
        "е": "e",
        "ё": "yo",
        "є": "ye",
        "ж": "zh",
        "з": "z",
        "ѕ": "dz",
        "и": "i",
        "і": "i",
        "ї": "yi",
        "й": "y",
        "ј": "y",
        "к": "k",
        "л": "l",
        "љ": "ly",
        "м": "m",
        "н": "n",
        "њ": "ny",
        "о": "o",
        "п": "p",
        "р": "r",
        "с": "s",
        "т": "t",
        "ћ": "ć",
        "у": "u",
        "ў": "ŭ",
        "ф": "f",
        "х": "kh",
        "ц": "ts",
        "ч": "ch",
        "џ": "dž",
        "ш": "sh",
        "щ": "shch",
        "ъ": "ʺ",
        "ы": "y",
        "ь": "ʹ",
        "э": "e",
        "ю": "yu",
        "я": "ya",
        "ѡ": "o",
        "ѣ": "ya",
        "ѧ": "ya",
        "ѩ": "ya",
        "ѥ": "ye",
        "ѫ": "u",
        "ѭ": "yu",
        "ѯ": "ks",
        "ѱ": "ps",
        "ѳ": "f",
        "ѵ": "i",
        "ѷ": "i",
        "ғ": "gh",
        "ҕ": "g",
        "җ": "zh",
        "ҙ": "dz",
        "қ": "q",
        "ҝ": "k",
        "ҟ": "k",
        "ҡ": "k",
        "ң": "ng",
        "ҥ": "ng",
        "ҧ": "p",
        "ҩ": "o",
        "ҫ": "s",
        "ҭ": "t",
        "ү": "u",
        "ұ": "u",
        "ҳ": "kh",
        "ҵ": "ts",
        "ҷ": "ch",
        "ҹ": "ch",
        "һ": "h",
        "ҽ": "ch",
        "ҿ": "ch",
        "ќ": "ḱ",
        "ө": "ö",
    ]
}
