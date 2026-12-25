public enum LoomSpellingScript: Hashable, Sendable, CaseIterable {
    case latin, greek, cyrillic, armenian, hebrew, arabic, devanagari, bengali, gurmukhi, gujarati, tamil, telugu, kannada, malayalam, sinhala, georgian, hangul

    public init?(_ letter: UInt16) {
        switch letter {
        case 0x41 ... 0x5A, 0x61 ... 0x7A, 0xAA, 0xBA, 0xC0 ... 0xD6, 0xD8 ... 0xF6, 0xF8 ... 0x2AF, 0x1E00 ... 0x1EFF, 0xFB00 ... 0xFB06: self = .latin
        case 0x370 ... 0x3FF, 0x1F00 ... 0x1FFF: self = .greek
        case 0x400 ... 0x52F, 0x1C80 ... 0x1C8F, 0x2DE0 ... 0x2DFF, 0xA640 ... 0xA69F: self = .cyrillic
        case 0x530 ... 0x58F: self = .armenian
        case 0x590 ... 0x5FF: self = .hebrew
        case 0x600 ... 0x6FF, 0x750 ... 0x77F, 0x8A0 ... 0x8FF, 0xFB50 ... 0xFDFF, 0xFE70 ... 0xFEFC: self = .arabic
        case 0x900 ... 0x97F: self = .devanagari
        case 0x980 ... 0x9FF: self = .bengali
        case 0xA00 ... 0xA7F: self = .gurmukhi
        case 0xA80 ... 0xAFF: self = .gujarati
        case 0xB80 ... 0xBFF: self = .tamil
        case 0xC00 ... 0xC7F: self = .telugu
        case 0xC80 ... 0xCFF: self = .kannada
        case 0xD00 ... 0xD7F: self = .malayalam
        case 0xD80 ... 0xDFF: self = .sinhala
        case 0x10A0 ... 0x10FF, 0x1C90 ... 0x1CBF: self = .georgian
        case 0x1100 ... 0x11FF, 0x3130 ... 0x318F, 0xAC00 ... 0xD7AF: self = .hangul
        default: return nil
        }
    }

    public init?(tag: String) {
        let parts = tag.lowercased().split { $0 == "-" || $0 == "_" }
        guard let language = parts.first else { return nil }
        if parts.contains("latn") || parts.contains("latin") {
            self = .latin
        } else if parts.contains("cyrl") {
            self = .cyrillic
        } else if parts.contains("arab") {
            self = .arabic
        } else if parts.contains("mong") {
            return nil
        } else {
            self.init(language: String(language))
        }
    }

    public init?(language: String) {
        switch language.lowercased() {
        case "el": self = .greek
        case "ru", "uk", "be", "bg", "mk", "sr", "kk", "ky", "tg", "tt", "mn", "ba", "cv", "os", "sah", "rue", "ce", "kv", "udm": self = .cyrillic
        case "hy": self = .armenian
        case "he", "iw", "yi": self = .hebrew
        case "ar", "fa", "ur", "ug", "ps", "ckb", "sd": self = .arabic
        case "hi", "mr", "ne", "sa", "bho", "mai": self = .devanagari
        case "bn", "as": self = .bengali
        case "pa": self = .gurmukhi
        case "gu": self = .gujarati
        case "ta": self = .tamil
        case "te": self = .telugu
        case "kn": self = .kannada
        case "ml": self = .malayalam
        case "si": self = .sinhala
        case "ka": self = .georgian
        case "ko": self = .hangul
        case "th", "lo", "km", "my", "bo", "ja", "zh": return nil
        default: self = .latin
        }
    }
}

public struct LoomSpellingWord: Equatable, Sendable {
    static let longestRun = 256

    public let range: Range<Int>
    public let text: String
    public let script: LoomSpellingScript
    let parts: [LoomSpellingWord]

    public static func typed(at caret: Int, in words: [LoomSpellingWord]) -> LoomSpellingWord? {
        words.first { $0.range.lowerBound <= caret && caret <= $0.range.upperBound }
    }

    public static func words(in text: String) -> [LoomSpellingWord] {
        let letters = Array(text.utf16)
        return words(in: letters, 0 ..< letters.count)
    }

    public static func words(in letters: [UInt16], _ range: Range<Int>) -> [LoomSpellingWord] {
        let range = range.clamped(to: letters.indices)
        var result: [LoomSpellingWord] = [], at = range.lowerBound
        while at < range.upperBound {
            guard !isSpace(letters[at]) else {
                at += 1
                continue
            }
            let start = at
            while at < range.upperBound, !isSpace(letters[at]) { at += 1 }
            if at - start <= longestRun, !isAddress(letters[start ..< at]) { gather(letters, start ..< at, &result) }
        }
        return result
    }

    public static func surroundings(of range: Range<Int>, in letters: [UInt16]) -> Range<Int> {
        var start = min(max(0, range.lowerBound), letters.count), end = min(max(start, range.upperBound), letters.count)
        let first = max(0, start - longestRun - 1), last = min(letters.count, end + longestRun + 1)
        while start > first, !isSpace(letters[start - 1]) { start -= 1 }
        while end < last, !isSpace(letters[end]) { end += 1 }
        return start ..< end
    }

    static func isSpace(_ letter: UInt16) -> Bool {
        letter == 0x20 || letter >= 0x09 && letter <= 0x0D || letter == 0xA0 || letter >= 0x2000 && letter <= 0x200A || letter == 0x2028 || letter == 0x2029 || letter == 0x3000
    }

    private static func isAddress(_ part: ArraySlice<UInt16>) -> Bool {
        var slashes = 0
        for at in part.indices {
            switch part[at] {
            case 0x40, 0x23, 0x5C: return true
            case 0x2F:
                if part[..<at].allSatisfy({ $0 == 0x2E || $0 == 0x7E }) || at + 1 < part.endIndex && part[at + 1] == 0x2F { return true }
                slashes += 1
                if slashes > 1 { return true }
            case 0x2E:
                guard at > part.startIndex, at + 1 < part.endIndex, SpellingLetters.isLetter(part[at - 1]), SpellingLetters.isLetter(part[at + 1]) else { continue }
                let letters = SpellingLetters.usual
                let startsSentence = letters.isUpper(part[at + 1]) && !letters.isUpper(part[at - 1]) && at - part.startIndex > 1 && part.endIndex - at > 2
                if !startsSentence { return true }
            default: continue
            }
        }
        return false
    }

    private static func isJoiner(_ letter: UInt16) -> Bool { letter == 0x27 || letter == 0x2019 || letter == 0x2D || letter == 0x2011 || letter == 0xAD || letter == 0x200C || letter == 0x200D }

    private static func isWord(_ letter: UInt16) -> Bool { SpellingLetters.isLetter(letter) }

    private static func gather(_ letters: [UInt16], _ part: Range<Int>, _ result: inout [LoomSpellingWord]) {
        var at = part.lowerBound
        while at < part.upperBound {
            guard isWord(letters[at]) else {
                at += 1
                continue
            }
            let start = at
            while at < part.upperBound, isWord(letters[at]) || isJoiner(letters[at]) && at + 1 < part.upperBound && isWord(letters[at + 1]) { at += 1 }
            let touches = start > part.lowerBound && isCode(letters[start - 1]) || at < part.upperBound && isCode(letters[at])
            guard !touches, let script = script(of: letters[start ..< at]) else { continue }
            let parts = letters[start ..< at].split(whereSeparator: isHyphen).map { word(letters, $0.startIndex ..< $0.endIndex, script, []) }
            result.append(word(letters, start ..< at, script, parts.count > 1 ? parts : []))
        }
    }

    private static func word(_ letters: [UInt16], _ range: Range<Int>, _ script: LoomSpellingScript, _ parts: [LoomSpellingWord]) -> LoomSpellingWord {
        let shown = letters[range].compactMap { $0 == 0xAD ? nil : $0 == 0x2011 ? 0x2D : $0 }
        return LoomSpellingWord(range: range, text: SpellingLetters.composed(String(decoding: shown, as: UTF16.self)), script: script, parts: parts)
    }

    private static func isHyphen(_ letter: UInt16) -> Bool { letter == 0x2D || letter == 0x2011 }

    private static func isCode(_ letter: UInt16) -> Bool { SpellingLetters.isDigit(letter) || letter == 0x5F }

    private static func script(of word: ArraySlice<UInt16>) -> LoomSpellingScript? {
        var result: LoomSpellingScript?, letters = 0, capitals = 0
        let cases = SpellingLetters.usual
        for letter in word where !isJoiner(letter) {
            letters += 1
            if cases.isUpper(letter) { capitals += 1 }
            guard let script = LoomSpellingScript(letter) else {
                if letter >= 0x300, letter <= 0x36F { continue }
                return nil
            }
            if result != nil, result != script { return nil }
            result = script
        }
        return letters < 2 || capitals == letters && letters <= 5 ? nil : result
    }
}
