import Foundation

extension LoomTextEditor {
    public func checkTextNow() {
        textChecking.reset()
        checkText(in: NSRange(location: 0, length: length), skippingCaretWord: false)
        refresh()
    }

    public func spellingMark(at index: Int) -> SpellingMark? {
        guard index >= 0, index < length, let flag = lines.flagState(at: index) else { return nil }
        return LoomTextCheckingSession.Mark(state: flag.state).flatMap { SpellingMark(rawValue: $0.rawValue) }
    }

    func textCheckingSettingsChanged() {
        onTextCheckingSettingsChange?()
        checkTextNow()
    }

    func checkPendingText() {
        guard let range = textChecking.takePendingRange(isComposing: composition != nil) else { return }
        checkText(in: range, skippingCaretWord: openGroup == .typing)
    }

    func recheckSkippedWord() -> Bool {
        guard let skipped = textChecking.takeRecheckSkippedRange(selection: selection) else { return false }
        checkText(in: skipped, skippingCaretWord: false)
        return true
    }

    func checkText(in proposed: NSRange, skippingCaretWord: Bool) {
        let paragraphs = characters.paragraphRange(for: clamp(proposed))
        guard paragraphs.length > 0 else { return }
        lines.clearFlags(in: paragraphs)
        guard isContinuousSpellCheckingEnabled || isGrammarCheckingEnabled else { return }
        let caret = skippingCaretWord && selection.length == 0 ? selection.location : nil
        let results = checkingResults(in: paragraphs, spelling: isContinuousSpellCheckingEnabled, grammar: isGrammarCheckingEnabled, typingAt: caret)
        for flag in textChecking.classifyResults(results, activeCaret: caret, textLength: length) {
            lines.flag(flag.range, flag.mark)
        }
    }

    func substituteAfterTyping(_ typed: String) {
        guard composition == nil, selection.length == 0 else { return }
        defer { correctTypedWord(after: typed) }
        let kinds = LoomTextCheckingSession.typingSubstitutionKinds(
            for: typed,
            settings: .init(
                quote: isAutomaticQuoteSubstitutionEnabled,
                dash: isAutomaticDashSubstitutionEnabled,
                correction: isAutomaticSpellingCorrectionEnabled,
                replacement: isAutomaticTextReplacementEnabled
            )
        )
        guard !kinds.isEmpty else { return }
        let caret = selection.location
        guard let checked = LoomTextCheckingSession.typedRange(in: characters, caret: caret) else { return }
        let planned = LoomTextCheckingSession.planSubstitutions(substitutions(kinds, in: checked), caret: caret, typedLength: (typed as NSString).length)
        guard !planned.isEmpty else { return }
        let applied = planned.filter { replace($0.range, keepingStyleIn: $0.replacement) }
            .map { LoomTextCheckingSession.AppliedSubstitution(range: $0.range, replacementLength: ($0.replacement as NSString).length) }
        setSelection(NSRange(location: LoomTextCheckingSession.adjustedCaret(from: caret, applied: applied, finalTextLength: length), length: 0), user: false)
    }

    func misspelledRange(at index: Int) -> NSRange? {
        LoomTextCheckingSession.misspelling(at: index, length: length, marked: lines.flagState)
    }

    private static func setting(_ toggle: TextCheckingToggle) -> ReferenceWritableKeyPath<LoomTextEditor, Bool> {
        switch toggle {
        case .spelling: return \.isContinuousSpellCheckingEnabled
        case .grammar: return \.isGrammarCheckingEnabled
        case .correction: return \.isAutomaticSpellingCorrectionEnabled
        case .quotes: return \.isAutomaticQuoteSubstitutionEnabled
        case .dashes: return \.isAutomaticDashSubstitutionEnabled
        case .replacement: return \.isAutomaticTextReplacementEnabled
        case .smartInsertDelete: return \.smartInsertDeleteEnabled
        case .links: return \.isAutomaticLinkDetectionEnabled
        case .dataDetectors: return \.isAutomaticDataDetectionEnabled
        }
    }

    func toggleState(_ name: String) -> Bool? {
        TextCheckingToggle(rawValue: name).map { self[keyPath: Self.setting($0)] }
    }

    func performTextAction(_ name: String) -> Bool? {
        if let change = TextEditorCaseChange(rawValue: name) { return changeCase(change) }
        switch TextCheckingCommand(name) {
        case let .toggle(toggle)?:
            self[keyPath: Self.setting(toggle)].toggle()
            return true
        case .check?: return selectNextMisspelling()
        default: break
        }
        switch name {
        case "replaceQuotesInSelection:": return replaceInSelection(.quote)
        case "replaceDashesInSelection:": return replaceInSelection(.dash)
        case "replaceTextInSelection:": return replaceInSelection(.replacement)
        default: return nil
        }
    }

    func apply(_ guess: TextEditorSpellingChoice) {
        guard let replacement = guess.replacement, guess.applies(to: characters) else { return }
        _ = replace(guess.range, keepingStyleIn: replacement)
    }

    func selectNextMisspelling() -> Bool {
        guard length > 0 else { return false }
        let ranges = checkingResults(in: NSRange(location: 0, length: length), spelling: true, grammar: false, typingAt: nil).compactMap { result -> NSRange? in
            guard case let .spelling(range) = result else { return nil }
            return range
        }
        guard let next = LoomTextCheckingSession.nextMisspelling(in: ranges, after: selection) else {
            showMisspelling("")
            return false
        }
        select(next)
        showMisspelling(characters.substring(with: next))
        return true
    }

    func menu(at point: CGPoint?, guesses: (NSRange) -> [String], lookUpTitle: (String) -> String) -> TextEditorMenu {
        let text = characters
        var menu = TextEditorMenu()
        menu.noGuesses = textCheckingMenuTitles.noGuesses
        menu.ignoreSpelling = textCheckingMenuTitles.ignoreSpelling
        menu.learnSpelling = textCheckingMenuTitles.learnSpelling
        menu.misspelling = point.flatMap { misspelledRange(at: index(at: $0)) }.map {
            .init(range: $0, word: text.substring(with: $0), guesses: guesses($0))
        }
        menu.lookUp = lookUpRange(at: point).map {
            let word = text.substring(with: $0)
            return .init(range: $0, word: word, title: lookUpTitle(word))
        }
        return menu
    }

    private func lookUpRange(at point: CGPoint?) -> NSRange? {
        if selection.length > 0 { return selection }
        guard let point, length > 0 else { return nil }
        let word = wordRange(at: characterIndex(at: point))
        guard word.length > 0 else { return nil }
        return TextEditorMenuPolicy.isValidLookUpWord(characters.substring(with: word)) ? word : nil
    }

    private func changeCase(_ change: TextEditorCaseChange) -> Bool {
        guard isEditable else { return false }
        unmark()
        let range = selection.length > 0 ? selection : wordRange(at: head)
        guard range.length > 0 else { return false }
        let original = lines.text.attributedSubstring(from: range)
        let result = change.apply(to: original)
        guard result.string != original.string else { return true }
        guard edit(.other, replacing: range, with: result, checks: true) else { return false }
        setSelection(NSRange(location: range.location, length: result.length), user: false)
        return true
    }

    private func replaceInSelection(_ kind: LoomTextCheckingSession.SubstitutionKinds) -> Bool {
        guard isEditable, length > 0 else { return false }
        unmark()
        let initialSelection = selection
        let range = initialSelection.length > 0 ? initialSelection : NSRange(location: 0, length: length)
        let matches = substitutions(kind, in: range)
        let order = TextEditorMenuPolicy.sortedReplacementIndices(ranges: matches.map(\.range), inside: range)
        guard !order.isEmpty else { return true }
        var applied: [TextEditorMenuPolicy.ReplacementEdit] = []
        let changed = editAsOneStep {
            for match in order.map({ matches[$0] }) where replace(match.range, keepingStyleIn: match.replacement) {
                applied.append(.init(range: match.range, replacementLength: (match.replacement as NSString).length))
            }
            return !applied.isEmpty
        }
        if changed {
            let next = TextEditorMenuPolicy.adjustedSelection(initial: initialSelection, scope: range, applied: applied)
            setSelection(next.range, user: false)
            if next.updatesTypingAttributes { updateTypingAttributes() }
        }
        return true
    }
}
