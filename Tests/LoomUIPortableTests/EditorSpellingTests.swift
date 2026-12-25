#if LOOM_PORTABLE
import Foundation
import LoomCompiler
import LoomCore
import LoomNavigation
import LoomSpelling
@testable import LoomUI
import XCTest

final class EditorSpellingTests: XCTestCase {
    private final class Service: LoomSpellingService {
        var onNews: ((LoomSpellingNews) -> Void)?
        var asked: [String] = []
        func check(_ word: String, _ script: LoomSpellingScript) { asked.append(word) }
        func suggestions(for word: String, _ script: LoomSpellingScript, limit: Int, isWanted: @escaping @Sendable () -> Bool, done: @escaping ([String]) -> Void) { done([]) }
        func learn(_ word: String, _ script: LoomSpellingScript, done: @escaping (Bool) -> Void) { done(true) }
    }

    private let window = LoomViewWindow(size: CGSize(width: 300, height: 200))
    private var view: LoomView!
    private var editor: LoomTypesetEditor!

    override func setUpWithError() throws {
        use(LoomSpellingChecker { [words = try words()] script, done in if script == .latin { done([words]) } })
        view = LoomView(document: try LoomCompiler.compile("Rect().fillWidth().fillHeight()"), frame: CGRect(x: 20, y: 10, width: 200, height: 100), trust: .app)
        window.root.addSubview(view)
        editor = makeEditor()
        editor.attach(to: view)
        window.makeFirstResponder(view)
    }

    override func tearDown() {
        editor.detach()
        (LoomTypesetEditor.speller, editor, view) = (nil, nil, nil)
    }

    private func words() throws -> LoomSpellingDictionary {
        try XCTUnwrap(LoomSpellingDictionary(affixes: Array("SET UTF-8\nTRY aehlorstw\nSFX S Y 1\nSFX S 0 s .\n".utf8), words: Array("3\nhello\nworld/S\nthe\n".utf8)))
    }

    private func use(_ speller: LoomSpellingChecker) {
        LoomTypesetEditor.speller = speller
        speller.onChange = LoomTypesetEditor.checkSpellingAgain
    }

    private func makeEditor() -> LoomTypesetEditor {
        let editor = LoomTypesetEditor()
        editor.caretBlinkInterval = 0
        editor.isContinuousSpellCheckingEnabled = true
        return editor
    }

    private let none = NSRange(location: NSNotFound, length: 0)

    private func type(_ text: String) { text.forEach { editor.insert(String($0), replacing: none) } }

    private func marked(_ editor: LoomTypesetEditor) -> [String] {
        let marks = (0..<editor.length).map { editor.spellingMark(at: $0) == .spelling }, letters = Array(editor.string.utf16)
        return marks.indices.split { !marks[$0] }.map { String(decoding: letters[$0], as: UTF16.self) }
    }

    private struct Dot {
        var frame: CGRect
        var ink: [UInt8]
    }

    private var page: LoomView { view.subviews.compactMap { $0 as? LoomView }[0] }

    private var dots: [Dot] {
        let page = page, scale = page.backingScaleFactor
        return page.contextPaintLayers(visible: page.bounds).flatMap { layer -> [Dot] in
            guard let image = layer.picture, let bytes = LoomBitmap.packedRows(image) else { return [] }
            var inked = Set((0..<image.width * image.height).filter { bytes[$0 * 4 + 3] > 64 })
            var dots: [Dot] = []
            while let first = inked.min() {
                var frame = CGRect.null, next = [first], ink: [UInt8] = [0, 0, 0, 0]
                inked.remove(first)
                while let pixel = next.popLast() {
                    frame = frame.union(CGRect(x: pixel % image.width, y: pixel / image.width, width: 1, height: 1))
                    if bytes[pixel * 4 + 3] > ink[3] { ink = Array(bytes[pixel * 4..<pixel * 4 + 4]) }
                    for near in [pixel - 1, pixel + 1, pixel - image.width, pixel + image.width] where inked.remove(near) != nil { next.append(near) }
                }
                let place = CGPoint(x: page.frame.minX + layer.frame.minX, y: page.frame.minY + layer.frame.minY)
                dots.append(Dot(frame: CGRect(x: place.x + frame.minX / scale, y: place.y + frame.minY / scale, width: frame.width / scale, height: frame.height / scale), ink: ink))
            }
            return dots
        }
    }

    func testAWrongWordGetsRedDotsWhenTheCaretLeavesIt() throws {
        type("hello wrold")
        XCTAssertEqual(marked(editor), [])
        XCTAssertTrue(dots.isEmpty)
        type(" ")
        XCTAssertEqual(marked(editor), ["wrold"])
        let word = try XCTUnwrap(editor.rect(for: NSRange(location: 6, length: 5))).rect
        XCTAssertEqual(dots.count, Int((word.width + 1.5) / 4))
        for dot in dots {
            XCTAssertTrue(word.insetBy(dx: -1, dy: -1).contains(dot.frame), "\(dot.frame) \(word)")
            XCTAssertGreaterThan(dot.frame.minY, word.midY)
            XCTAssertEqual(dot.ink, [0x30, 0x3b, 0xff, 0xff])
        }
        editor.isContinuousSpellCheckingEnabled = false
        XCTAssertEqual(marked(editor), [])
        XCTAssertTrue(dots.isEmpty)
        editor.isContinuousSpellCheckingEnabled = true
        XCTAssertEqual(marked(editor), ["wrold"])
    }

    func testTheDotsScrollWithTheText() throws {
        editor.scrollsWithinBounds = true
        editor.paste("hello wrold" + String(repeating: "\nhello", count: 20))
        for offset in [0, 7.5, 40] as [CGFloat] {
            editor.scroll(to: offset)
            let word = try XCTUnwrap(editor.rect(for: NSRange(location: 6, length: 5))).rect
            XCTAssertEqual(word.minY, -offset, accuracy: 0.01)
            XCTAssertFalse(dots.isEmpty)
            XCTAssertTrue(dots.allSatisfy { word.insetBy(dx: -1, dy: -1).contains($0.frame) }, "\(dots) \(word)")
        }
    }

    func testAFinishedWordPaintsOnlyItsOwnDots() throws {
        editor.paste("wrold" + String(repeating: "\n", count: 9) + "wrold")
        editor.select(NSRange(location: 6, length: 0))
        type("teh")
        let shown = dots.count, paint = try XCTUnwrap(page.contextPaint), before = paint.paintedPixels
        type(" ")
        XCTAssertGreaterThan(dots.count, shown)
        XCTAssertLessThan(paint.paintedPixels - before, 1_000)
    }

    func testDotsPaintedAfterEditsEqualAFreshPicture() {
        func pixels() -> [[UInt8]] { page.contextPaintLayers(visible: page.bounds).compactMap { $0.picture.flatMap(LoomBitmap.packedRows) } }
        var random = TextEditorSample.Random(state: 104_729)
        for step in 0..<80 {
            editor.select(NSRange(location: Int.random(in: 0...editor.length, using: &random), length: 0))
            if step % 4 == 3 {
                (0..<9).forEach { _ in _ = editor.performCommand("deleteBackward:") }
            } else {
                type(["wrold ", "teh wrold ", "hello ", "teh\n"].randomElement(using: &random) ?? "")
            }
            let painted = pixels()
            _ = editor.picture(in: view.bounds, scale: 1)
            XCTAssertEqual(pixels(), painted, "step \(step)")
        }
        XCTAssertGreaterThan(marked(editor).count, 9)
    }

    func testMarksMoveWithTheTextAndGoWithTheWord() {
        type("wrold hello teh ")
        XCTAssertEqual(marked(editor), ["wrold", "teh"])
        editor.select(NSRange(location: 0, length: 0))
        type("the ")
        XCTAssertEqual(marked(editor), ["teh"])
        XCTAssertTrue(editor.performCommand("moveLeft:"))
        XCTAssertEqual(marked(editor), ["wrold", "teh"])
        _ = editor.replace(NSRange(location: 4, length: 5), with: NSAttributedString(string: "worlds", attributes: editor.typingAttributes))
        XCTAssertEqual(marked(editor), ["teh"])
        XCTAssertTrue(editor.performCommand("undo:"))
        XCTAssertEqual(marked(editor), ["wrold", "teh"])
    }

    func testAPastedTextIsCheckedInEveryParagraph() {
        editor.paste("wrold hello\nпривет teh 👍 helo\n\nthe https://wrold.com @teh worldz")
        XCTAssertEqual(marked(editor), ["wrold", "teh", "helo", "worldz"])
    }

    func testMarksAppearWhenTheDictionaryArrivesButNotUnderTheWordBeingTyped() throws {
        var answers: [([LoomSpellingDictionary]) -> Void] = []
        use(LoomSpellingChecker { _, done in answers.append(done) })
        type("teh wrold")
        XCTAssertEqual(marked(editor), [])
        answers.first?([try words()])
        XCTAssertEqual(marked(editor), ["teh"])
        XCTAssertFalse(dots.isEmpty)
        editor.select(NSRange(location: 0, length: 0))
        XCTAssertEqual(marked(editor), ["teh", "wrold"])
    }

    func testTheWordBeingTypedIsAskedAboutOnce() {
        let service = Service()
        use(LoomSpellingChecker(service: service) { _, done in done([]) })
        type("hello wrold ")
        XCTAssertEqual(service.asked, ["hello", "wrold"])
        XCTAssertEqual(marked(editor), [])
        type("teh")
        service.onNews?(.checked(right: ["hello"], wrong: ["wrold"]))
        XCTAssertEqual(marked(editor), ["wrold"])
        XCTAssertEqual(service.asked, ["hello", "wrold"])
        type(" ")
        XCTAssertEqual(service.asked, ["hello", "wrold", "teh"])
    }

    func testNewsDuringACompositionWaitForItsEnd() throws {
        var answers: [([LoomSpellingDictionary]) -> Void] = []
        use(LoomSpellingChecker { _, done in answers.append(done) })
        type("wrold\n")
        editor.mark("teh", selecting: NSRange(location: 3, length: 0), replacing: none)
        answers.first?([try words()])
        XCTAssertEqual(marked(editor), [])
        editor.insert("the ", replacing: none)
        XCTAssertEqual(marked(editor), ["wrold"])
    }

    func testEveryOpenEditorFollowsTheChecker() throws {
        let other = makeEditor(), closed = makeEditor()
        closed.isContinuousSpellCheckingEnabled = false
        for editor in [editor!, other, closed] { editor.setAttributedText(NSAttributedString(string: "wrold teh", attributes: editor.typingAttributes)) }
        XCTAssertEqual([editor!, other, closed].map(marked), [["wrold", "teh"], ["wrold", "teh"], []])
        LoomTypesetEditor.speller?.ignore("wrold")
        XCTAssertEqual([editor!, other, closed].map(marked), [["teh"], ["teh"], []])
        LoomTypesetEditor.speller?.learn("teh")
        XCTAssertEqual([editor!, other, closed].map(marked), [[], [], []])
        XCTAssertTrue(dots.isEmpty)
    }

    func testWithoutACheckerNothingIsMarked() {
        type("wrold teh ")
        XCTAssertEqual(marked(editor), ["wrold", "teh"])
        LoomTypesetEditor.speller = nil
        XCTAssertNil(misspelling(at: 2))
        type("wrold ")
        XCTAssertEqual(marked(editor), [])
        XCTAssertFalse(editor.performCommand("checkSpelling:"))
    }

    private func misspelling(at index: Int) -> LoomMisspelling? {
        let caret = editor.caretRect(at: index)
        var found: LoomMisspelling?
        editor.misspelling(at: CGPoint(x: caret.midX, y: caret.midY)) { found = $0 }
        return found
    }

    func testAMarkedWordIsCorrectedInOneUndoStep() throws {
        type("hello wrold ")
        XCTAssertNil(misspelling(at: 2))
        let word = try XCTUnwrap(misspelling(at: 8))
        XCTAssertEqual([word.word] + word.guesses.prefix(1), ["wrold", "world"])
        XCTAssertEqual(word.range, NSRange(location: 6, length: 5))
        editor.correct(word, with: "world")
        XCTAssertEqual(editor.string, "hello world ")
        XCTAssertEqual(marked(editor), [])
        XCTAssertNil(misspelling(at: 8))
        XCTAssertTrue(editor.performCommand("undo:"))
        XCTAssertEqual(editor.string, "hello wrold ")
        XCTAssertEqual(marked(editor), ["wrold"])
        editor.isEditable = false
        editor.correct(word, with: "world")
        XCTAssertEqual(editor.string, "hello wrold ")
        editor.isEditable = true
        editor.select(NSRange(location: 0, length: 0))
        type("the ")
        editor.correct(word, with: "world")
        XCTAssertEqual(editor.string, "the hello wrold ")
    }

    func testACorrectionKeepsTheStyleOfTheWordAndEndsAComposition() throws {
        var style = editor.typingAttributes
        style[.underlineStyle] = 1
        let text = NSMutableAttributedString(string: "hello wrold", attributes: editor.typingAttributes)
        text.setAttributes(style, range: NSRange(location: 6, length: 5))
        editor.setAttributedText(text)
        let word = try XCTUnwrap(misspelling(at: 8))
        editor.mark("the", selecting: NSRange(location: 3, length: 0), replacing: NSRange(location: 11, length: 0))
        editor.correct(word, with: "world")
        XCTAssertEqual(editor.string, "hello worldthe")
        XCTAssertEqual(editor.markedRange.location, NSNotFound)
        XCTAssertEqual((0..<11).map { editor.attributedText.attribute(.underlineStyle, at: $0, effectiveRange: nil) as? Int == 1 }, (0..<11).map { $0 > 5 })
    }

    func testTheCorrectionsArriveWhenTheyAreFound() throws {
        var answers: [() -> Void] = [], found: [LoomMisspelling?] = []
        let words = try words()
        use(LoomSpellingChecker(work: { find, done in answers.append { done(find()) } }) { script, done in if script == .latin { done([words]) } })
        type("wrold teh ")
        let caret = editor.caretRect(at: 2)
        editor.misspelling(at: CGPoint(x: caret.midX, y: caret.midY)) { found.append($0) }
        XCTAssertTrue(found.isEmpty)
        answers.first?()
        XCTAssertEqual(found.map { $0?.guesses.first }, ["world"])
    }

    func testCheckingTheDocumentSelectsOneWrongWordAfterTheOther() throws {
        type("wrold hello teh ")
        for word in ["wrold", "teh", "wrold"] {
            XCTAssertTrue(editor.performCommand("checkSpelling:"))
            XCTAssertEqual(editor.string[try XCTUnwrap(Range(editor.selection, in: editor.string))], word[...])
        }
    }

    private func correcting(_ use: () -> Void = {}) {
        use()
        editor.isAutomaticSpellingCorrectionEnabled = true
    }

    func testAWrongWordIsCorrectedAfterItsSpaceAndUndoTakesItBack() {
        type("teh ")
        XCTAssertEqual(editor.string, "teh ")
        correcting()
        type("wrold")
        XCTAssertEqual(editor.string, "teh wrold")
        type(" ")
        XCTAssertEqual(editor.string, "teh world ")
        XCTAssertEqual(editor.selection, NSRange(location: 10, length: 0))
        XCTAssertEqual(marked(editor), ["teh"])
        XCTAssertTrue(editor.performCommand("undo:"))
        XCTAssertEqual(editor.string, "teh wrold ")
        XCTAssertTrue(editor.performCommand("deleteBackward:"))
        type(" wrold ")
        XCTAssertEqual(editor.string, "teh wrold wrold ")
    }

    func testAWordIsCorrectedAgainInTheNextMessage() {
        correcting()
        for _ in 0..<3 {
            type("teh wrold, ")
            XCTAssertEqual(editor.string, "the world, ")
            _ = editor.replace(NSRange(location: 0, length: editor.length), with: NSAttributedString(string: ""))
        }
    }

    func testCorrectionsKeepTheStyleOfTheWordAndOfTheTyping() {
        correcting()
        editor.typingAttributes[.underlineStyle] = 1
        type("teh")
        editor.typingAttributes[.underlineStyle] = nil
        type(" ")
        XCTAssertEqual(editor.string, "the ")
        XCTAssertEqual((0..<4).map { editor.attributedText.attribute(.underlineStyle, at: $0, effectiveRange: nil) as? Int }, [1, 1, 1, nil])
        XCTAssertNil(editor.typingAttributes[.underlineStyle])
    }

    func testALateCorrectionOnlyChangesTheSameText() throws {
        var answers: [() -> Void] = []
        let words = try words()
        correcting { use(LoomSpellingChecker(work: { find, done in answers.append { done(find()) } }) { _, done in done([words]) }) }
        type("wrold and")
        XCTAssertEqual(answers.count, 1)
        answers.removeFirst()()
        XCTAssertEqual(editor.string, "world and")
        XCTAssertEqual(editor.selection, NSRange(location: 9, length: 0))
        editor.setAttributedText(NSAttributedString(string: "", attributes: editor.typingAttributes))
        let changes: [() -> Void] = [
            { self.editor.select(NSRange(location: 2, length: 0)) },
            { self.editor.select(NSRange(location: 0, length: 6)) },
            { self.editor.setAttributedText(NSAttributedString(string: "hello the")) },
            { (0..<3).forEach { _ in _ = self.editor.performCommand("deleteBackward:") } },
            { self.editor.mark("t", selecting: NSRange(location: 1, length: 0), replacing: self.none) },
            { self.editor.isEditable = false },
            { self.editor.isAutomaticSpellingCorrectionEnabled = false },
        ]
        for (index, change) in changes.enumerated() {
            editor.unmark()
            (editor.isEditable, editor.isAutomaticSpellingCorrectionEnabled) = (true, true)
            editor.setAttributedText(NSAttributedString(string: "", attributes: editor.typingAttributes))
            answers = []
            type("wrold ")
            change()
            let before = editor.string
            XCTAssertEqual(answers.count, 1, "\(index)")
            answers.forEach { $0() }
            XCTAssertEqual(editor.string, before, "\(index)")
        }
    }

    func testAWordWaitsForTheAnswerOfTheSystem() {
        final class Late: LoomSpellingService {
            var onNews: ((LoomSpellingNews) -> Void)?
            func check(_ word: String, _ script: LoomSpellingScript) {}
            func suggestions(for word: String, _ script: LoomSpellingScript, limit: Int, isWanted: @escaping @Sendable () -> Bool, done: @escaping ([String]) -> Void) { done(["the"]) }
            func learn(_ word: String, _ script: LoomSpellingScript, done: @escaping (Bool) -> Void) { done(true) }
        }
        let service = Late()
        correcting { use(LoomSpellingChecker(service: service) { _, done in done([]) }) }
        editor.isContinuousSpellCheckingEnabled = false
        type("teh wo")
        XCTAssertEqual(editor.string, "teh wo")
        service.onNews?(.checked(right: [], wrong: ["teh"]))
        XCTAssertEqual(editor.string, "the wo")
        XCTAssertEqual(editor.selection, NSRange(location: 6, length: 0))
        type(" hte wo")
        service.onNews?(.checked(right: ["wo"], wrong: ["hte"]))
        XCTAssertEqual(editor.string, "the wo the wo")
        type(" thee ")
        (0..<3).forEach { _ in _ = editor.performCommand("deleteBackward:") }
        service.onNews?(.checked(right: [], wrong: ["thee"]))
        XCTAssertEqual(editor.string, "the wo the wo th")
    }

    func testTheHostCanRefuseACorrection() {
        correcting()
        editor.shouldChangeText = { $1.string != "the" }
        type("teh wrold ")
        XCTAssertEqual(editor.string, "teh world ")
    }

    func testLearnedWordsNamesAndCodeStay() {
        correcting()
        LoomTypesetEditor.speller?.learn("teh")
        type("teh Wrold @wrold wrold.com :wrold: ")
        XCTAssertEqual(editor.string, "teh Wrold @wrold wrold.com :wrold: ")
    }

    func testQuotesAndDashesChangeWhileTyping() {
        editor.isAutomaticQuoteSubstitutionEnabled = true
        type("hello \"the\"--world")
        XCTAssertEqual(editor.string, "hello \u{201C}the\u{201D}--world")
        editor.isAutomaticDashSubstitutionEnabled = true
        type("--hello")
        XCTAssertEqual(editor.string, "hello \u{201C}the\u{201D}--world\u{2014}hello")
        XCTAssertEqual(editor.selection, NSRange(location: editor.length, length: 0))
        XCTAssertTrue(editor.performCommand("undo:"))
        XCTAssertTrue(editor.performCommand("undo:"))
        XCTAssertEqual(editor.string, "hello \u{201C}the\u{201D}--world--h")
    }

    func testQuotesInTheSelectionChangeInOneStep() {
        type("\"hello\" and \"the\"")
        editor.select(NSRange(location: 0, length: 7))
        XCTAssertTrue(editor.performCommand("replaceQuotesInSelection:"))
        XCTAssertEqual(editor.string, "\u{201C}hello\u{201D} and \"the\"")
        XCTAssertTrue(editor.performCommand("undo:"))
        XCTAssertEqual(editor.string, "\"hello\" and \"the\"")
    }
}
#endif
