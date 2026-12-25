extension LoomSpellingWord {
    public static func finished(in letters: [UInt16]) -> (word: LoomSpellingWord, startsSentence: Bool)? {
        guard let last = letters.last, isSpace(last) else { return nil }
        let end = letters.count - 1
        var start = end
        while start > 0, !isSpace(letters[start - 1]) {
            guard end - start < longestRun else { return nil }
            start -= 1
        }
        guard let word = words(in: letters, start ..< end).last, word.parts.isEmpty,
              letters[start ..< word.range.lowerBound].allSatisfy(opens), letters[word.range.upperBound ..< end].allSatisfy(closes) else { return nil }
        let before = letters[..<start].last { !isSpace($0) && !isQuote($0) && $0 != 0x29 && $0 != 0x5D }
        return (word, before.map(endsSentence) ?? true)
    }

    private static func isQuote(_ letter: UInt16) -> Bool {
        letter == 0x22 || letter == 0x27 || letter == 0xAB || letter == 0xBB || letter >= 0x2018 && letter <= 0x201F || letter == 0x2039 || letter == 0x203A
    }

    private static func endsSentence(_ letter: UInt16) -> Bool { letter == 0x2E || letter == 0x21 || letter == 0x3F || letter == 0x2026 }

    private static func opens(_ letter: UInt16) -> Bool { isQuote(letter) || letter == 0x28 || letter == 0x5B || letter == 0x2013 || letter == 0x2014 }

    private static func closes(_ letter: UInt16) -> Bool {
        isQuote(letter) || endsSentence(letter) || letter == 0x2C || letter == 0x3A || letter == 0x3B || letter == 0x29 || letter == 0x5D
    }
}

extension LoomSpellingChecker {
    public func correction(for word: LoomSpellingWord, startsSentence: Bool, isWanted: @escaping @Sendable () -> Bool = { true }, done: @escaping (String?) -> Void) {
        guard SpellingCorrection.mayChange(word.text, startsSentence: startsSentence) else { return done(nil) }
        suggestions(for: word.text, isWanted: isWanted) { done(SpellingCorrection.choice(for: word.text, among: $0)) }
    }
}

enum SpellingCorrection {
    enum Closeness: Int, CaseIterable {
        case sameLetters, swappedLetters, doubledLetter, oneLetter

        var shortest: Int {
            switch self {
            case .sameLetters, .swappedLetters: return 3
            case .doubledLetter: return 4
            case .oneLetter: return 5
            }
        }
    }

    private static let letters = SpellingLetters.usual

    static func mayChange(_ word: String, startsSentence: Bool) -> Bool {
        switch letters.shape(Array(word.utf16)) {
        case .lower: return true
        case .title: return startsSentence
        case .upper, .mixed, .mixedTitle: return false
        }
    }

    static func choice(for word: String, among found: [String]) -> String? {
        let written = Array(word.utf16), source = letters.lower(written)
        var closest: (closeness: Closeness, words: [[UInt16]])?, splits = false
        for candidate in found.map({ Array($0.utf16) }) {
            guard !candidate.contains(0x20), !candidate.contains(0x2D) else {
                splits = splits || letters.lower(candidate.filter { $0 != 0x20 && $0 != 0x2D }) == source
                continue
            }
            guard let closeness = closeness(source, letters.lower(candidate)) else { continue }
            guard let best = closest, closeness.rawValue >= best.closeness.rawValue else {
                closest = (closeness, [candidate])
                continue
            }
            if closeness == best.closeness, !best.words.contains(candidate) { closest = (closeness, best.words + [candidate]) }
        }
        guard let closest, closest.words.count == 1, source.count >= closest.closeness.shortest, !splits || closest.closeness == .sameLetters else { return nil }
        let chosen = letters.shape(written) == .title ? letters.title(closest.words[0]) : closest.words[0]
        return chosen == written ? nil : String(decoding: chosen, as: UTF16.self)
    }

    static func closeness(_ source: [UInt16], _ target: [UInt16]) -> Closeness? {
        if source.filter(isShown) == target.filter(isShown) { return .sameLetters }
        guard abs(source.count - target.count) < 2 else { return nil }
        let head = zip(source, target).prefix { $0 == $1 }.count
        let tail = zip(source[head...].reversed(), target[head...].reversed()).prefix { $0 == $1 }.count
        let left = source[head ..< source.count - tail], right = target[head ..< target.count - tail]
        if left.count == 2, right.count == 2 { return left.elementsEqual(right.reversed()) ? .swappedLetters : nil }
        guard left.count < 2, right.count < 2 else { return nil }
        if left.count != right.count, head > 0, let letter = left.first ?? right.first, source[head - 1] == letter { return .doubledLetter }
        return head > 0 ? .oneLetter : nil
    }

    private static func isShown(_ letter: UInt16) -> Bool { letter != 0x27 && letter != 0x2019 }
}
