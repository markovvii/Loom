#if LOOM_PORTABLE
import Foundation
import LoomSpelling

struct TypedCorrections {
    struct Place: Equatable {
        let range: NSRange
        let word: LoomSpellingWord
        let written: String
        let next: String
        let startsSentence: Bool

        func stands(in text: NSString, before caret: Int) -> Bool {
            let whole = NSRange(location: range.location, length: range.length + 1)
            return NSMaxRange(whole) <= min(caret, text.length) && text.substring(with: whole) == written + next
        }
    }

    var waiting: Place?
    private var last: (location: Int, written: String)?
    private var kept: Set<String> = []

    mutating func start(_ place: Place) -> Bool {
        if let last, last.location == place.range.location, last.written == place.written { kept.insert(place.written) }
        guard !kept.contains(place.written) else { return false }
        waiting = place
        return true
    }

    mutating func applied(_ place: Place) { last = (place.range.location, place.written) }

    mutating func forgetPlaces() { (waiting, last) = (nil, nil) }
}

extension LoomTypesetEditor {
    private static let farthest = 600

    func startCorrection(after typed: String) {
        let caret = selection.location, text = characters
        guard isAutomaticSpellingCorrectionEnabled, Self.speller != nil, typed.last?.isWhitespace == true,
              let checked = LoomTextCheckingSession.typedRange(in: text, caret: caret) else { return }
        let start = max(checked.location, caret - Self.farthest)
        guard let found = LoomSpellingWord.finished(in: Array(text.substring(with: NSRange(location: start, length: caret - start)).utf16)) else { return }
        let range = NSRange(location: start + found.word.range.lowerBound, length: found.word.range.count)
        let place = TypedCorrections.Place(range: range, word: found.word, written: text.substring(with: range),
                                           next: text.substring(with: NSRange(location: NSMaxRange(range), length: 1)), startsSentence: found.startsSentence)
        if corrections.start(place) { resumeCorrection() }
    }

    func resumeCorrection() {
        guard let place = corrections.waiting else { return }
        guard mayCorrect(place), let speller = Self.speller else { return corrections.waiting = nil }
        guard !speller.misspellings(among: [place.word]).isEmpty else { return }
        corrections.waiting = nil
        speller.correction(for: place.word, startsSentence: place.startsSentence) { [weak self] in
            if let self, let correction = $0, self.mayCorrect(place) { self.correct(place, with: correction) }
        }
    }

    private func mayCorrect(_ place: TypedCorrections.Place) -> Bool {
        isAutomaticSpellingCorrectionEnabled && isEditable && composition == nil && selection.length == 0 && place.stands(in: characters, before: selection.location)
    }

    private func correct(_ place: TypedCorrections.Place, with correction: String) {
        let caret = selection.location, style = typingAttributes
        let correction = isAutomaticQuoteSubstitutionEnabled ? correction.replacingOccurrences(of: "'", with: "\u{2019}") : correction
        guard replace(place.range, keepingStyleIn: correction) else { return }
        corrections.applied(place)
        let applied = LoomTextCheckingSession.AppliedSubstitution(range: place.range, replacementLength: correction.utf16.count)
        setSelection(NSRange(location: LoomTextCheckingSession.adjustedCaret(from: caret, applied: [applied], finalTextLength: length), length: 0), user: false)
        typingAttributes = style
    }
}
#endif
