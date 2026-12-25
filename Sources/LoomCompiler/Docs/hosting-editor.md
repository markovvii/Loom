# TextKit 1 editor

`LoomTextKitEditor` is the stock `LoomDocumentTextInput`. It runs on macOS 10.13 and later on `NSTextStorage`, `NSLayoutManager` and `NSTextContainer`. A host that has its own TextKit 2 editor picks it with `if #available(macOS 12, *)` and falls back to this one.
```swift
let view = LoomView(document: Document(nodes: [Node(kind: .spacer)]), trust: .app, usesContextInk: true)
let editor = LoomTextKitEditor(attributes: [.font: font, .foregroundColor: color])
editor.textInset = CGSize(width: 8, height: 6)
editor.attach(to: view)
```
- **Attach** sets `documentTextInput`, `onHostPrimaryPointer`, `onKeyboardFocus` and `onHostLayout`; the text container follows the view width. `detach()` clears them.
- **Pointer.** Click, double-click word, triple-click paragraph, shift-click and drag-select with autoscroll. A press inside the selection drags the text: within the editor it moves as one undo step, elsewhere it copies, and on the Trash it deletes.
- **Text.** `attributedText`, `string`, `plainString(in:)`, `setAttributedText(_:undoable:)`, `replace(_:with:)`, `select(_:)`, `selection`, `contentSize` (size the view from `onTextChange`), `caretRect(at:)`, `caretIsUpstream`.
Keyboard and input-method text takes `typingAttributes`, which follow the caret like `NSTextView`.
- **Commands.** Inserting newlines and tabs, deleting by character, word, line and paragraph, every `move*` command with its `AndModifySelection` form, select all, cut, copy, paste, paste as plain text, delete, undo and redo.
Up and down keep the column. Left and right move visually on lines with right-to-left text; word and line-end moves follow the paragraph direction. A caret put at the end of a soft-wrapped line stays there (upstream affinity).
`commandHandler` runs first (send on Return), `commandValidator` answers menu validation and `keyHandler` sees key events before the input context.
- **Context menu.** `standardMenu(for:)` builds the plain-text `NSTextView` menu with AppKit's own titles and actions: spelling guesses with Ignore and Learn Spelling, Look Up, Cut, Copy, Paste, Paste and Match Style, Share (macOS 13 and later, with a selection), and the Spelling and Grammar, Substitutions, Transformations and Speech submenus; AppKit adds Services.
`menuConfigurator(menu)` rearranges it the way an `NSTextView` delegate does (nil shows no menu), `menuProvider(event)` replaces it, `showsStandardMenu = false` turns it off and `acceptsTextServices = false` leaves the editor out of Services.
Every item works: the case transformations act on the selection or the word at the caret, Replace Quotes, Dashes and Text apply `textChecker` results to the selection (or all the text) as one undo step, and Smart Copy/Paste, Smart Links and Data Detectors are stored toggles (`smartInsertDeleteEnabled`, `isAutomaticLinkDetectionEnabled`,
`isAutomaticDataDetectionEnabled`) reported through `onTextCheckingSettingsChange`.
- **Undo.** Typing and deleting coalesce until the selection moves; a composition is one step that restores the text before it. Calling the editor's `undoManager` directly is safe: it closes a pending typing group first. `shouldChangeText` can refuse any edit, including a committed composition.
- **Pasteboard and Services.** Copy and Services write the attributed selection (RTF and plain text). Paste, drops and Services replies are plain text in the typing attributes unless `allowsRichPaste` is on; `pasteboardHandler` takes over paste for custom formats. `pasteboard` defaults to the general pasteboard.
- **Spelling and substitutions.** `isContinuousSpellCheckingEnabled` and `isGrammarCheckingEnabled` (off by default) check edited paragraphs, skipping the word being typed until the caret leaves it, and draw dotted marks (`spellingMarkColor`, `grammarMarkColor`); `spellingMark(at:)` reads them.
Autocorrection, text replacement, smart quotes and smart dashes start from the system settings and apply after typing as their own undo steps. `textCheckingMenuTitles` localizes the three guess titles.
`textChecker` and `spellingGuesses` default to `NSSpellChecker`; `onTextCheckingSettingsChange` lets the host save the toggles.
- **Inline attachments.** `LoomTextInlineAttachment(identifier:size:baselineOffset:text:payload:)` reserves a fixed-size run that the editor does not draw; insert it with `insertAttachment(_:)` or `attachmentString(_:)`.
`attachmentFrames` and `onAttachmentFrames` give view-space frames after edits and layout (called only when they change), so the host can place its own layers or Loom media there. Copy writes the attachment's `text`.
- **Paint.** Selection (`selectionColor`, unemphasized when unfocused), the glyphs through `LoomContextText(layoutManager, container:, at:)`, spelling marks, a `placeholder` while empty, a drop caret and a blinking caret (`caretColor`, `caretWidth`, `caretBlinkInterval`, 0 to stop blinking).
`usesCalibratedTextDrawing` draws the text with subpixel positioning and antialiasing, and font smoothing only at 1x (`LoomContextText.calibrated()`), pixel for pixel like a text view that sets the same context flags. `backgroundColor` is mirrored into the view's layer.
Marked text is underlined with layout-manager temporary attributes, the selected clause thick. A blink redraws only the caret rect; caret, selection and focus changes redraw the old and new selection areas; text and layout changes redraw the view.
- **Writing direction.** `alignsParagraphsByWritingDirection` right-aligns every paragraph whose base direction resolves right to left (`LoomWritingDirection.resolvesRightToLeft`, Core Text's paragraph resolution, after an explicit `baseWritingDirection`) and sets the others to natural; `interfaceRightToLeft` right-aligns them all and the typing attributes.
Caret moves follow the same resolution. A click on a mixed-direction line lands on the near edge of the glyph under the pointer in its run's direction, and past either end of the line on the line's start or end.
- **Host hooks.** `init(attributes:textContainer:)` takes the host's own `NSTextContainer` (line fragment shaping, its own `lineFragmentPadding`; `textContainerTracksViewWidth = false` keeps its size); `onProcessEditing` reports storage edits; `selectionFilter(proposed, current)` adjusts user and keyboard selections (not compositions);
`insertionHandler(value, native)` wraps keyboard and input-method text so the host can change `typingAttributes` first; `allowsInputChanges` refuses typing, marking and unmarking while the host replaces the content; `allowsHistoryChanges` locks undo and redo and `onHistoryApplied` fires once per undo or redo;
`pressHandler(event, point, native)` sees a primary click before the editor; `pasteboardHandler` takes a paste or Services reply first (images, files, custom formats); `onFocusChange` reports keyboard focus.
`acceptsFirstMouse` answers like `NSTextView` (a click in the selection of an inactive window goes through) and `firstMouseHandler(event, point)` accepts more; other Loom views keep accepting every first click. `breakUndoCoalescing()` closes the typing group before the host registers its own undo.
Edits the host makes straight to `textStorage` move the selection like `NSTextView` (after the edit it shifts, overlapping it collapses to the edit's end) and redraw on the next turn without `onTextChange`. When they change characters, the editor also drops its own undo and redo steps, because their ranges no longer match the text; attribute edits keep them.
Without a scroll view, `scrollsWithinBounds` makes the editor its own viewport: the host sizes the view up to its maximum height and the text scrolls inside it (`scrollOffset`, `maximumScrollOffset`, `scroll(to:)`, `onScrollOffsetChange`; every view-space rect, hit test and attachment frame follows the offset).
The caret is kept visible, a shrinking text or a growing view clamps the offset, drag selection autoscrolls, and a trackpad gesture belongs to the editor only when it can scroll when the gesture begins, momentum included, with a rubber band past the ends that springs back over `scrollBounceDuration`; otherwise the wheel passes to the next responder (the outer list).
In a scroll view the view is the document: `onContentSizeChange` reports the text size (size the view there), and the caret is revealed through `revealHandler(rect)` (true when the host scrolled) or else `scrollToVisible`.
- **Not covered.** Find, the font and color panels and the Font submenu, writing-direction commands, grammar details in the menu, Translate and Search With (private AppKit items; a host adds its own), link and data detection while typing, and drags of files or images into the text.

## The editor on Linux and Windows

`LoomTypesetEditor` is the `LoomDocumentTextInput` of the portable LoomUI. Editing, selection, undo and spelling marks are the same code as in `LoomTextKitEditor`; Loom lays out and draws the text. It has no menu of its own.
```swift
let editor = LoomTypesetEditor(attributes: [.font: font, .foregroundColor: color])
editor.isContinuousSpellCheckingEnabled = true
editor.attach(to: view)
view.onHostSecondaryPointer = { event, point in
    editor.misspelling(at: point) { word in
        showMenu(corrections: word?.guesses ?? [], event) { guess in
            if let word { editor.correct(word, with: guess) }
        }
    }
    return true
}
```
- **Checker.** The static `LoomTypesetEditor.speller`, a `LoomSpellingChecker`, checks the words of every editor; without one nothing is marked. `LoomHostProgram` sets it to the checker of its fields, with the Hunspell dictionaries of Linux or the spell checker of Windows.
A host that sets its own calls `LoomTypesetEditor.checkSpellingAgain()` from the checker's `onChange`, which reports new dictionaries and ignored or learned words. There is no grammar check.
- **While typing.** The switches are the ones of the Mac's editor and are off at first; the host sets and saves them. All changes are undo steps of their own.
`isAutomaticSpellingCorrectionEnabled` corrects a wrong word after the space that follows it, if one word is clearly meant: the same letters with an apostrophe or a capital, two letters in the wrong order, a letter doubled or not, or a single other letter in a word of five letters or more.
A word with several such corrections stays as it is, and so do names, capitals, tags, addresses and code. A correction that is found late is dropped if the text changed, and a word that was taken back is not corrected again in that editor.
`isAutomaticQuoteSubstitutionEnabled` turns straight quotes into those of the language, which is the first preferred one written in the letters before the quote. `isAutomaticDashSubstitutionEnabled` turns two hyphens into a dash, but not in `--option`, `-->` or a line of hyphens. Replace Quotes and Replace Dashes use the same rules. Text replacement has no list here.
- **Corrections.** `misspelling(at:done:)` gives the marked word under the pointer with up to eight corrections as soon as they are found, or nil if there is no mark. `correct(_:with:)` replaces the word as one undo step and does nothing if the text there has changed since. `ignore(_:)` and `learn(_:)` of the checker take the word's text.
