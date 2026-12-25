#if LOOM_PORTABLE
import Foundation
import LoomSpelling

struct LoomQuoteMarks: Equatable {
    let open: String
    let close: String
    let innerOpen: String
    let innerClose: String

    var nestsDoubles: Bool { !["\u{2018}", "\u{2019}", "\u{201A}", "\u{2039}", "\u{203A}"].contains(innerOpen) }

    init(open: String, close: String, innerOpen: String, innerClose: String) {
        (self.open, self.close, self.innerOpen, self.innerClose) = (open, close, innerOpen, innerClose)
    }

    init(language: String) {
        let locale = Locale(identifier: language)
        self.init(open: locale.quotationBeginDelimiter ?? "\u{201C}", close: locale.quotationEndDelimiter ?? "\u{201D}",
                  innerOpen: locale.alternateQuotationBeginDelimiter ?? "\u{2018}", innerClose: locale.alternateQuotationEndDelimiter ?? "\u{2019}")
    }
}

enum LoomTypingRules {
    typealias Kinds = LoomTextCheckingSession.SubstitutionKinds
    typealias Candidate = LoomTextCheckingSession.SubstitutionCandidate

    private static let (doubleQuote, quote, hyphen): (UInt16, UInt16, UInt16) = (0x22, 0x27, 0x2D)

    static func substitutions(_ kinds: Kinds, in text: NSString, range: NSRange, languages: [String] = Locale.preferredLanguages) -> [Candidate] {
        guard kinds.contains(.quote) || kinds.contains(.dash) else { return [] }
        let start = text.paragraphRange(for: NSRange(location: range.location, length: 0)).location, shift = range.location - start
        let letters = Array(text.substring(with: NSRange(location: start, length: NSMaxRange(range) - start)).utf16)
        let found = (kinds.contains(.quote) ? quotes(in: letters, languages: languages) : []) + (kinds.contains(.dash) ? dashes(in: letters) : [])
        return found.filter { $0.range.location >= shift }
            .map { Candidate(kind: $0.kind, range: NSRange(location: $0.range.location + start, length: $0.range.length), replacement: $0.replacement) }
    }

    static func dashes(in letters: [UInt16]) -> [Candidate] {
        guard letters.count > 3 else { return [] }
        return (1 ..< letters.count - 2).compactMap { at in
            guard letters[at] == hyphen, letters[at + 1] == hyphen else { return nil }
            let before = letters[at - 1], after = letters[at + 2]
            guard ![hyphen, 0x3C, 0x21].contains(before), ![hyphen, 0x3E].contains(after), !isNewline(before), !isSpace(before) || isSpace(after) else { return nil }
            return Candidate(kind: .dash, range: NSRange(location: at, length: 2), replacement: "\u{2014}")
        }
    }

    static func quotes(in letters: [UInt16], languages: [String]) -> [Candidate] {
        guard letters.contains(where: { $0 == doubleQuote || $0 == quote }) else { return [] }
        var result: [Candidate] = [], known: [LoomSpellingScript?: LoomQuoteMarks] = [:]
        var opened: [Bool] = [], script: LoomSpellingScript?
        for (at, letter) in letters.enumerated() {
            if let found = LoomSpellingScript(letter) { script = found }
            if isNewline(letter) { opened = [] }
            let marks = known[script] ?? LoomQuoteMarks(language: language(of: script, languages))
            known[script] = marks
            guard letter == doubleQuote || letter == quote else {
                let shown = String(decoding: [letter], as: UTF16.self)
                if let place = opened.lastIndex(where: { shown == ($0 ? marks.innerClose : marks.close) }) {
                    if !isInsideWord(at, letters) { opened.removeSubrange(place...) }
                } else if shown == marks.open || shown == marks.innerOpen {
                    opened.append(shown != marks.open)
                }
                continue
            }
            let before = at > 0 ? letters[at - 1] : nil
            func add(_ replacement: String) { result.append(Candidate(kind: .quote, range: NSRange(location: at, length: 1), replacement: replacement)) }
            if before.map({ isOpening($0, marks) }) ?? true {
                let isInner = letter == quote || marks.nestsDoubles && !opened.isEmpty
                add(isInner ? marks.innerOpen : marks.open)
                opened.append(isInner)
            } else if !isInsideWord(at, letters), let place = opened.lastIndex(where: { letter == quote ? $0 : marks.nestsDoubles || !$0 }) {
                add(opened[place] ? marks.innerClose : marks.close)
                opened.removeSubrange(place...)
            } else if letter == quote {
                if before.map(isDigit) != true { add("\u{2019}") }
            } else if before.map(isDigit) != true, script != .hebrew {
                add(marks.close)
            }
        }
        return result
    }

    static func language(of script: LoomSpellingScript?, _ languages: [String]) -> String {
        guard let script else { return languages.first ?? "en" }
        if let own = languages.first(where: { LoomSpellingScript(tag: $0) == script }) { return own }
        switch script {
        case .cyrillic: return "ru"
        case .greek: return "el"
        case .armenian: return "hy"
        case .hebrew: return "he"
        case .arabic: return "ar"
        case .georgian: return "ka"
        case .hangul: return "ko"
        case .devanagari: return "hi"
        case .bengali: return "bn"
        default: return "en"
        }
    }

    private static func isInsideWord(_ at: Int, _ letters: [UInt16]) -> Bool {
        at > 0 && at + 1 < letters.count && LoomSpellingScript(letters[at - 1]) != nil && LoomSpellingScript(letters[at + 1]) != nil
    }

    private static func isOpening(_ letter: UInt16, _ marks: LoomQuoteMarks) -> Bool {
        if isSpace(letter) || [0x28, 0x5B, 0x7B, 0x2D, 0x2013, 0x2014].contains(letter) { return true }
        let shown = String(decoding: [letter], as: UTF16.self)
        return shown == marks.open || shown == marks.innerOpen
    }

    private static func isNewline(_ letter: UInt16) -> Bool { letter == 0x0A || letter == 0x0D || letter == 0x2028 || letter == 0x2029 }
    private static func isDigit(_ letter: UInt16) -> Bool { letter >= 0x30 && letter <= 0x39 }
    private static func isSpace(_ letter: UInt16) -> Bool { Unicode.Scalar(letter)?.properties.isWhitespace ?? false }
}
#endif
