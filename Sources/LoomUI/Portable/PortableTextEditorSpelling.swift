#if LOOM_PORTABLE
import Foundation
import LoomSpelling

extension LoomTypesetEditor {
    public static func checkSpellingAgain() { editors.live.forEach { $0.checkSpellingAgain() } }

    public func misspelling(at point: CGPoint, done: @escaping (LoomMisspelling?) -> Void) {
        guard let speller = Self.speller, let range = misspelledRange(at: index(at: point)) else { return done(nil) }
        let word = characters.substring(with: range)
        speller.suggestions(for: word, limit: TextEditorMenuPolicy.maxSpellingGuesses) { done(LoomMisspelling(range: range, word: word, guesses: $0)) }
    }

    public func correct(_ misspelling: LoomMisspelling, with guess: String) {
        unmark()
        apply(TextEditorSpellingChoice(range: misspelling.range, word: misspelling.word, replacement: guess))
    }

    func misspellings(in range: NSRange, typingAt caret: Int?) -> [NSRange] {
        guard let speller = Self.speller else { return [] }
        let words = LoomSpellingWord.words(in: characters.substring(with: range))
        let typed = caret.flatMap { LoomSpellingWord.typed(at: $0 - range.location, in: words) }
        let wrong = speller.misspellings(among: words.filter { $0 != typed }) + (typed.map { [$0.range] } ?? [])
        return wrong.map { NSRange(location: range.location + $0.lowerBound, length: $0.count) }
    }

    private func checkSpellingAgain() {
        let all = NSRange(location: 0, length: length)
        guard composition == nil else { return textChecking.recordEdit(range: all, delta: 0, textLength: length) }
        checkText(in: all, skippingCaretWord: textChecking.skippedRange != nil)
        refreshSelection()
        resumeCorrection()
    }
}
#endif
