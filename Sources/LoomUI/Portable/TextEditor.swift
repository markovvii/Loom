import Foundation
import LoomCore
import LoomGeometry

public class LoomTextEditor: NSObject {
    enum EditKind {
        case typing
        case deleting
        case other
    }

    enum Granularity {
        case character
        case word
        case paragraph
    }

    struct Composition {
        var text: NSAttributedString
        var selection: NSRange
        let attributes: [NSAttributedString.Key: Any]
        var singleRange = true
    }

    public struct TextCheckingMenuTitles {
        public var noGuesses = "No Guesses Found"
        public var ignoreSpelling = "Ignore Spelling"
        public var learnSpelling = "Learn Spelling"

        public init() {}
    }

    public enum SpellingMark: Int {
        case spelling = 1
        case grammar = 2
    }

    public private(set) weak var view: LoomView?
    public var keyHandler: ((LoomPlatformEvent) -> Bool)?
    public var typingAttributes: [NSAttributedString.Key: Any]
    public var defaultAttributes: [NSAttributedString.Key: Any]
    public var textInset = CGSize.zero { didSet { layout() } }
    public var isEditable = true { didSet { refresh() } }
    public var allowsRichPaste = false
    public var caretWidth: CGFloat = 1 { didSet { refresh() } }
    public var caretBlinkInterval: TimeInterval = 0.5 { didSet { restartBlink() } }

    public var shouldChangeText: ((NSRange, NSAttributedString) -> Bool)?
    public var onTextChange: (() -> Void)?
    public var onTextCheckingSettingsChange: (() -> Void)?
    public var isContinuousSpellCheckingEnabled = false { didSet { textCheckingSettingsChanged() } }
    public var isGrammarCheckingEnabled = false { didSet { textCheckingSettingsChanged() } }
    public var isAutomaticSpellingCorrectionEnabled: Bool { didSet { textCheckingSettingsChanged() } }
    public var isAutomaticQuoteSubstitutionEnabled: Bool { didSet { textCheckingSettingsChanged() } }
    public var isAutomaticDashSubstitutionEnabled: Bool { didSet { textCheckingSettingsChanged() } }
    public var isAutomaticTextReplacementEnabled: Bool { didSet { textCheckingSettingsChanged() } }
    public var smartInsertDeleteEnabled = true { didSet { onTextCheckingSettingsChange?() } }
    public var isAutomaticLinkDetectionEnabled = false { didSet { onTextCheckingSettingsChange?() } }
    public var isAutomaticDataDetectionEnabled = false { didSet { onTextCheckingSettingsChange?() } }
    public var textCheckingMenuTitles = TextCheckingMenuTitles()
    public var onSelectionChange: (() -> Void)?
    public var selectionFilter: ((_ proposed: NSRange, _ current: NSRange) -> NSRange)?
    public var insertionHandler: ((String, () -> Void) -> Void)?
    public var allowsInputChanges: (() -> Bool)?
    public var onFocusChange: ((Bool) -> Void)?
    public var revealHandler: ((CGRect) -> Bool)?
    public var onContentSizeChange: ((CGSize) -> Void)?
    public var onAttachmentFrames: (([LoomTextAttachmentFrame]) -> Void)?
    public var textContainerTracksViewWidth = true { didSet { layout() } }
    public var scrollsWithinBounds = false { didSet { scrollOffset = 0; refresh() } }
    public internal(set) var scrollOffset: CGFloat = 0
    public var scrollBounceDuration: TimeInterval = 0.3
    public var onScrollOffsetChange: ((CGFloat) -> Void)?
    public var alignsParagraphsByWritingDirection = false { didSet { applyInterfaceAlignment() } }
    public var interfaceRightToLeft = false { didSet { if interfaceRightToLeft != oldValue { applyInterfaceAlignment() } } }
    public var allowsHistoryChanges: (() -> Bool)? {
        get { history.allowsChanges }
        set { history.allowsChanges = newValue }
    }
    public var onHistoryApplied: (() -> Void)? {
        get { history.didApply }
        set { history.didApply = newValue }
    }

    public internal(set) var markedRange = NSRange(location: NSNotFound, length: 0)

    let lines: TextEditorLayout
    let history: TextEditorHistory
    var anchor = 0
    var head = 0
    var goalX: CGFloat?
    var openGroup: EditKind?
    var lastEditLocation: Int?
    var composition: Composition?
    var focused = false
    var caretVisible = true
    var blinkTimer: Timer?
    var dragOrigin: NSRange?
    var dragGranularity = Granularity.character
    var label: String?
    var upstreamIndex: Int?
    var groupsEdits = false
    var paintIsCurrent = false
    var needsFullRedraw = true
    var paintedArea = CGRect.null
    var invalidatedArea: CGRect?
    var dropCaretIndex: Int?
    var pendingDrag: (event: LoomInputEvent, range: NSRange, index: Int)?
    var draggedRange: NSRange?
    var autoscrollTimer: Timer?
    var autoscrollEvent: LoomInputEvent?
    var pendingUpstream = false
    var textChecking = LoomTextCheckingSession()
    var ownedStorageEdits = 0
    var characterRevision = 0
    var externalRefreshPending = false
    var compositionWasReplaced = false
    var reportedContentSize: CGSize?
    var reportedAttachmentFrames: [LoomTextAttachmentFrame] = []
    var wheelGesture: WheelGesture?
    var bounceTimer: Timer?

    init(_ lines: TextEditorLayout, history: TextEditorHistory, attributes: [NSAttributedString.Key: Any], substitutions: LoomTextCheckingSession.SubstitutionSettings) {
        self.lines = lines
        self.history = history
        defaultAttributes = attributes
        typingAttributes = attributes
        isAutomaticSpellingCorrectionEnabled = substitutions.correction
        isAutomaticQuoteSubstitutionEnabled = substitutions.quote
        isAutomaticDashSubstitutionEnabled = substitutions.dash
        isAutomaticTextReplacementEnabled = substitutions.replacement
        super.init()
        history.closesPendingGroup = { [weak self] in self?.closeUndoGroup() }
        history.hasPendingGroup = { [weak self] in self?.openGroup != nil }
    }

    deinit {
        blinkTimer?.invalidate()
        autoscrollTimer?.invalidate()
        bounceTimer?.invalidate()
    }

    public func handleKey(_ event: LoomPlatformEvent) -> Bool { keyHandler?(event) ?? false }

    public func attach(to view: LoomView) {
        self.view = view
        if let input = self as? LoomDocumentTextInput { view.documentTextInput = input }
        view.onHostPrimaryPointer = { [weak self] event, point in self?.routePointer(event, at: point) ?? false }
        view.onKeyboardFocus = { [weak self] in self?.setFocused($0) }
        view.onHostLayout = { [weak self] in self?.layout() }
        view.onHostScrollWheel = { [weak self] in self?.handleScrollWheel($0) ?? false }
        focused = view.window?.focusTarget === view
        didAttach(to: view)
        layout()
    }

    public func detach() {
        guard let view else { return }
        unmark()
        if let input = self as? LoomDocumentTextInput, view.documentTextInput === input { view.documentTextInput = nil }
        view.onHostPrimaryPointer = nil
        view.onKeyboardFocus = nil
        view.onHostLayout = nil
        view.onHostScrollWheel = nil
        self.view = nil
        setFocused(false)
        didDetach(from: view)
    }

    var viewport: CGSize? { view?.bounds.size }
    var isSpeaking: Bool { false }
    var canPaste: Bool { false }
    func didAttach(to _: LoomView) {}
    func didDetach(from _: LoomView) {}
    func routePointer(_ event: LoomInputEvent, at point: CGPoint) -> Bool { press(event, at: point) }
    func location(of event: LoomInputEvent) -> CGPoint { view?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow }
    func isVisible(_ point: CGPoint) -> Bool { view?.visibleRect.contains(point) == true }
    func takeFocus() {
        guard let view, view.window?.focusTarget !== view else { return }
        _ = view.window?.makeFirstResponder(view)
    }
    func inputMethodTakes(_ event: LoomInputEvent) -> Bool { false }
    func discardInputMethodText() {}
    func scrollEnclosingView(toward event: LoomInputEvent) {}
    func revealInEnclosingView(_ rect: CGRect) {}
    func startDrag(_ text: NSAttributedString, frame: CGRect, event: LoomInputEvent) {}
    func writeCopy(_ text: NSAttributedString) -> Bool { false }
    func pasteIsHandled() -> Bool { false }
    func pastedText(rich: Bool) -> NSAttributedString? { nil }
    func checkingResults(in range: NSRange, spelling: Bool, grammar: Bool, typingAt caret: Int?) -> [LoomTextCheckingSession.CheckResult] { [] }
    func substitutions(_ kinds: LoomTextCheckingSession.SubstitutionKinds, in range: NSRange) -> [LoomTextCheckingSession.SubstitutionCandidate] { [] }
    func correctTypedWord(after typed: String) {}
    func showMisspelling(_ word: String) {}
    func performHostAction(_ name: String, sender: Any?) -> Bool { false }
    func announceTextChange() {}
    func announceSelectionChange() {}
    func display(_ base: [TextEditorPaint]?, caret: [TextEditorPaint], invalidating area: CGRect?) {}

    public var attributedText: NSAttributedString { NSAttributedString(attributedString: lines.text) }

    public var string: String { lines.text.string }

    var characters: NSString { lines.text.string as NSString }
    var length: Int { lines.text.length }

    public var selection: NSRange {
        NSRange(location: min(anchor, head), length: abs(head - anchor))
    }

    public var contentSize: CGSize {
        let used = lines.used
        let height = max(used.maxY, lines.lineHeight(typingAttributes))
        return CGSize(width: used.maxX + textInset.width * 2, height: ceil(height + textInset.height * 2))
    }

    public func setAttributedText(_ text: NSAttributedString, undoable: Bool = false) {
        unmark()
        if undoable {
            _ = edit(.other, replacing: NSRange(location: 0, length: length), with: text, checks: false)
            return
        }
        closeUndoGroup()
        history.removeAllActions()
        mutateText { lines.setText(text) }
        setSelection(NSRange(location: length, length: 0), user: false)
        updateTypingAttributes()
        textDidChange()
        refresh()
    }

    @discardableResult
    public func replace(_ range: NSRange, with text: NSAttributedString) -> Bool {
        unmark()
        return edit(.other, replacing: clamp(range), with: text, checks: true)
    }

    public func layout() {
        guard let viewport else { return }
        let width = max(0, viewport.width - textInset.width * 2)
        if textContainerTracksViewWidth, lines.width != width { lines.width = width }
        clampScrollOffset()
        reportAttachmentFrames()
        reportContentSize()
        refresh()
    }

    public func insert(_ text: String, replacing replacementRange: NSRange) {
        guard isEditable, allowsInputChanges?() != false else { return }
        guard let insertionHandler else { return performInsert(text, replacing: replacementRange) }
        insertionHandler(text) { self.performInsert(text, replacing: replacementRange) }
    }

    func performInsert(_ text: String, replacing replacementRange: NSRange) {
        let typed = NSAttributedString(string: text, attributes: composition?.attributes ?? typingAttributes)
        if composition != nil {
            let range = replacementRange.location == NSNotFound ? markedRange : clamp(replacementRange)
            mutateText { lines.replace(range, with: typed) }
            setSelection(NSRange(location: range.location + typed.length, length: 0), user: false)
            _ = finishComposition(committed: range == markedRange ? NSRange(location: range.location, length: typed.length) : nil)
            return
        }
        let range = replacementRange.location == NSNotFound ? selection : clamp(replacementRange)
        guard typed.length > 0 || range.length > 0 else { return }
        if edit(.typing, replacing: range, with: typed, checks: true) { substituteAfterTyping(typed.string) }
    }

    public func substring(in proposedRange: NSRange) -> (text: NSAttributedString, range: NSRange)? {
        guard proposedRange.location != NSNotFound, proposedRange.location <= length else { return nil }
        let range = clamp(proposedRange)
        return (lines.text.attributedSubstring(from: range), range)
    }

    public var accessibility: LoomEditorAccessibility {
        let range = selection, lines = accessibilityLines()
        return LoomEditorAccessibility(label: label, placeholder: nil, value: string, selection: range, selectedText: characters.substring(with: range), lines: lines,
                                       caret: head, caretIsUpstream: caretIsUpstream, rightToLeft: rightToLeftRanges(in: lines))
    }

    public func setAccessibilityLabel(_ label: String?) {
        self.label = label
    }

    public func accessibilitySelect(_ range: NSRange) {
        select(range)
    }

    func allowsAction(_ name: String) -> Bool? {
        switch name {
        case "copy:": return selection.length > 0
        case "cut:", "delete:": return isEditable && selection.length > 0
        case "paste:", "pasteAsPlainText:": return isEditable && canPaste
        case "undo:": return isEditable && history.canUndo
        case "redo:": return isEditable && history.canRedo
        case "selectAll:": return length > 0
        case "toggleBoldface:", "toggleItalics:", "toggleUnderline:": return false
        default:
            return TextCheckingCommand(name)?.isAllowed(isEditable: isEditable, textLength: length)
                ?? TextEditorMenuPolicy.allowsCommand(name, isEditable: isEditable, textLength: length, isSpeaking: isSpeaking)
        }
    }

    func performAction(_ name: String, sender: Any?) -> Bool {
        if let movement = movement(for: name) {
            unmark()
            move(movement.target(self), extending: name.hasSuffix("AndModifySelection:"), vertical: movement.vertical)
            return true
        }
        switch name {
        case "selectAll:":
            select(NSRange(location: 0, length: length))
        case "copy:":
            return copySelection()
        case "cut:", "delete:":
            guard isEditable else { return false }
            let wasMarked = composition != nil
            guard commitMarkedText(forDeletion: true) else { return true }
            guard selection.length > 0 else { return wasMarked }
            return deleteText(in: selection, kind: .other, copying: name == "cut:")
        case "paste:":
            return paste(rich: allowsRichPaste)
        case "pasteAsPlainText:":
            return paste(rich: false)
        case "undo:":
            guard isEditable else { return false }
            unmark()
            closeUndoGroup()
            guard history.canUndo else { return false }
            history.undo()
        case "redo:":
            guard isEditable else { return false }
            unmark()
            closeUndoGroup()
            guard history.canRedo else { return false }
            history.redo()
        case "insertNewline:", "insertLineBreak:", "insertParagraphSeparator:", "insertNewlineIgnoringFieldEditor:":
            insert("\n", replacing: NSRange(location: NSNotFound, length: 0))
        case "insertTab:", "insertTabIgnoringFieldEditor:":
            insert("\t", replacing: NSRange(location: NSNotFound, length: 0))
        case "deleteBackward:", "deleteBackwardByDecomposingPreviousCharacter:":
            delete(forward: false) { $0 == 0 ? nil : self.characters.rangeOfComposedCharacterSequence(at: $0 - 1).location }
        case "deleteForward:":
            delete(forward: true) { $0 >= self.length ? nil : NSMaxRange(self.characters.rangeOfComposedCharacterSequence(at: $0)) }
        case "deleteWordBackward:":
            delete(forward: false) { $0 == 0 ? nil : self.lines.nextWord(from: $0, forward: false) }
        case "deleteWordForward:":
            delete(forward: true) { $0 >= self.length ? nil : self.lines.nextWord(from: $0, forward: true) }
        case "deleteToBeginningOfLine:":
            delete(forward: false) { self.lineRange(at: $0, upstream: self.isUpstream(at: $0)).location }
        case "deleteToEndOfLine:":
            delete(forward: true) { self.lineEnd(at: $0) }
        case "deleteToBeginningOfParagraph:":
            delete(forward: false) { self.paragraphRange(at: $0).location }
        case "deleteToEndOfParagraph:":
            delete(forward: true) { self.paragraphEnd(at: $0) }
        default:
            return performTextAction(name) ?? performHostAction(name, sender: sender)
        }
        return true
    }

    func updateTypingAttributes() {
        guard length > 0 else {
            typingAttributes = defaultAttributes
            return
        }
        var attributes = lines.text.attributes(at: min(max(0, selection.location - 1), length - 1), effectiveRange: nil)
        attributes.removeValue(forKey: .attachment)
        typingAttributes = attributes
    }

    func delete(forward: Bool, to boundary: (Int) -> Int?) {
        guard isEditable, commitMarkedText(forDeletion: true) else { return }
        var range = selection
        if range.length == 0 {
            let caret = range.location
            guard let edge = boundary(caret), forward ? edge > caret : edge < caret else { return }
            range = NSRange(location: min(edge, caret), length: abs(edge - caret))
        }
        _ = deleteText(in: range, kind: .deleting)
    }

    func deleteText(in range: NSRange, kind: EditKind, copying: Bool = false) -> Bool {
        let before = editState
        let empty = NSAttributedString(string: "")
        guard shouldChangeText?(range, empty) != false, isEditable, editState == before else { return true }
        if copying, !copySelection() { return false }
        _ = edit(kind, replacing: range, with: empty, checks: false)
        return true
    }

    func edit(_ kind: EditKind, replacing range: NSRange, with text: NSAttributedString, checks: Bool) -> Bool {
        guard isEditable else { return false }
        if checks, let shouldChangeText, !shouldChangeText(range, text) { return false }
        let continues: Bool
        switch kind {
        case .typing: continues = openGroup == .typing && range.length == 0 && lastEditLocation == range.location
        case .deleting: continues = openGroup == .deleting && text.length == 0 && (lastEditLocation == range.location || lastEditLocation == NSMaxRange(range))
        case .other: continues = false
        }
        if !continues, !groupsEdits {
            closeUndoGroup()
            history.beginUndoGrouping()
            openGroup = kind
        }
        let replaced = lines.text.attributedSubstring(from: range)
        let before = selection
        mutateText { lines.replace(range, with: text) }
        registerUndo(range: NSRange(location: range.location, length: text.length), text: replaced, selection: before)
        lastEditLocation = range.location + text.length
        upstreamIndex = nil
        pendingUpstream = false
        if kind == .other, !groupsEdits { closeUndoGroup() }
        anchor = range.location + text.length
        head = anchor
        goalX = nil
        if kind == .other { updateTypingAttributes() }
        textDidChange()
        selectionDidChange()
        return true
    }

    func replace(_ range: NSRange, keepingStyleIn string: String) -> Bool {
        let attributes = lines.text.attributes(at: min(range.location, length - 1), effectiveRange: nil)
        return edit(.other, replacing: range, with: NSAttributedString(string: string, attributes: attributes), checks: true)
    }

    func registerUndo(range: NSRange, text: NSAttributedString, selection: NSRange) {
        history.register(for: self) { editor in
            editor.applyHistory(range: range, text: text, selection: selection)
        }
    }

    func applyHistory(range: NSRange, text: NSAttributedString, selection: NSRange) {
        let replaced = lines.text.attributedSubstring(from: range)
        let before = self.selection
        mutateText { lines.replace(range, with: text) }
        registerUndo(range: NSRange(location: range.location, length: text.length), text: replaced, selection: before)
        openGroup = nil
        lastEditLocation = nil
        anchor = selection.location
        head = NSMaxRange(selection)
        goalX = nil
        updateTypingAttributes()
        textDidChange()
        selectionDidChange()
    }

    public func breakUndoCoalescing() {
        closeUndoGroup()
    }

    func closeUndoGroup() {
        let wasOpen = openGroup != nil
        openGroup = nil
        lastEditLocation = nil
        if wasOpen, history.groupingLevel > 0 { history.endUndoGrouping() }
    }

    func editAsOneStep(_ body: () -> Bool) -> Bool {
        closeUndoGroup()
        history.beginUndoGrouping()
        groupsEdits = true
        let result = body()
        groupsEdits = false
        history.endUndoGrouping()
        return result
    }

    func copySelection() -> Bool {
        let range = selection
        return range.length > 0 && writeCopy(exportedText(in: range))
    }

    func paste(rich: Bool) -> Bool {
        guard isEditable else { return false }
        unmark()
        if pasteIsHandled() { return true }
        guard let text = pastedText(rich: rich) else { return false }
        return edit(.other, replacing: selection, with: text, checks: true)
    }

    func insertPasted(_ text: NSAttributedString) -> Bool {
        guard isEditable else { return false }
        unmark()
        return edit(.other, replacing: selection, with: text, checks: true)
    }

    func clamp(_ range: NSRange) -> NSRange {
        LoomTextCheckingSession.clamp(range, length: length)
    }

    func mutateText(_ body: () -> Void) {
        ownedStorageEdits += 1
        body()
        ownedStorageEdits -= 1
    }

    var editState: (revision: Int, selection: NSRange) {
        (characterRevision, selection)
    }

    func reportContentSize() {
        guard let onContentSizeChange else { return }
        let size = contentSize
        guard size != reportedContentSize else { return }
        reportedContentSize = size
        onContentSizeChange(size)
    }

    func textDidChange() {
        needsFullRedraw = true
        paintIsCurrent = false
        checkPendingText()
        clampScrollOffset()
        reportAttachmentFrames()
        reportContentSize()
        onTextChange?()
        announceTextChange()
    }

    func selectionDidChange() {
        if recheckSkippedWord() { needsFullRedraw = true }
        if blinkTimer != nil { restartBlink() }
        refreshSelection()
        onSelectionChange?()
        guard viewport != nil else { return }
        announceSelectionChange()
        if focused { revealCaret() }
    }
}
