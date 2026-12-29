import CLoomBridge
import LoomBridge

public enum LoomSpellingScript: Hashable, Sendable, CaseIterable {
    case latin, greek, cyrillic, armenian, hebrew, arabic, devanagari, bengali, gurmukhi, gujarati, tamil, telugu, kannada, malayalam, sinhala, georgian, hangul

    var code: UInt8 { UInt8(Self.allCases.firstIndex(of: self) ?? 0) }

    init?(code: UInt8) {
        let all = Self.allCases
        guard Int(code) < all.count else { return nil }
        self = all[Int(code)]
    }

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
        self.init(code: tag.withCString { loom_spelling_script($0, tag.utf8.count, true) })
    }

    public init?(language: String) {
        self.init(code: language.withCString { loom_spelling_script($0, language.utf8.count, false) })
    }
}

public struct LoomSpellingWord: Equatable, Sendable {
    public let range: Range<Int>
    public let text: String
    public let script: LoomSpellingScript
    let parts: [LoomSpellingWord]
    let joined: [LoomSpellingWord]

    public static func typed(at caret: Int, in words: [LoomSpellingWord]) -> LoomSpellingWord? {
        words.first { $0.range.lowerBound <= caret && caret <= $0.range.upperBound }
    }

    public static func words(in text: String) -> [LoomSpellingWord] {
        let letters = Array(text.utf16)
        return words(in: letters, 0 ..< letters.count)
    }

    public static func words(in letters: [UInt16], _ range: Range<Int>) -> [LoomSpellingWord] {
        let range = range.clamped(to: letters.indices)
        guard !range.isEmpty, let bytes = LoomSpellingDictionary.read(loom_spelling_scan(letters, letters.count, range.lowerBound, range.upperBound)), !bytes.isEmpty else { return [] }
        var result: [LoomSpellingWord] = [], at = 0
        while let word = decode(bytes, &at) { result.append(word) }
        return result
    }

    public static func surroundings(of range: Range<Int>, in letters: [UInt16]) -> Range<Int> {
        let start = min(max(0, range.lowerBound), letters.count), end = min(max(start, range.upperBound), letters.count)
        let found = loom_spelling_surroundings(letters, letters.count, start, end)
        return found.ok ? found.start ..< found.end : start ..< end
    }

    static func decode(_ bytes: [UInt8], _ at: inout Int) -> LoomSpellingWord? {
        guard at + 12 < bytes.count, let script = LoomSpellingScript(code: bytes[at + 8]) else { return nil }
        let start = Int(LoomSpellingDictionary.u32(bytes, at)), end = Int(LoomSpellingDictionary.u32(bytes, at + 4))
        let partCount = Int(bytes[at + 9]), joinedCount = Int(bytes[at + 10])
        let textCount = Int(LoomSpellingDictionary.u16(bytes, at + 11))
        at += 13
        guard at + textCount <= bytes.count else { return nil }
        let text = LoomSpellingDictionary.decodeUTF8(bytes, at, textCount)
        at += textCount
        func children(_ count: Int) -> [LoomSpellingWord]? {
            var result: [LoomSpellingWord] = []
            for _ in 0 ..< count {
                guard let word = decode(bytes, &at) else { return nil }
                result.append(word)
            }
            return result
        }
        guard let parts = children(partCount), let joined = children(joinedCount) else { return nil }
        return LoomSpellingWord(range: start ..< end, text: text, script: script, parts: parts, joined: joined)
    }
}
