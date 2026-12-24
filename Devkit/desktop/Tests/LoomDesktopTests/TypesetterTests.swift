import CLoomHost
import LoomCore
import XCTest
@testable import LoomDesktop

func prepareDesktopText() {
    let image = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: image) }
    XCTAssertTrue(loom_host_capture(image.path, 16, 16, 1, { _, _, _, _ in }, { _, _, _, _, _, _ in },
                                   { _, _, _, _, _ in }, { _, _, _ in }, { _ in false }))
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ value >> 30) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ value >> 27) &* 0x94D0_49BB_1331_11EB
        return value ^ value >> 31
    }
}

final class TypesetterTests: XCTestCase {
    private let face = Face(family: Palette.system, size: 14, weight: 400)
    private var type: Typesetter!

    override func setUpWithError() throws {
        prepareDesktopText()
        type = try Typesetter(palette: Palette(file: nil, name: "light"), images: Images(icons: nil, media: nil))
    }

    private func block(_ text: String, width: Double = .infinity, limit: Int = 0, _ truncation: Typesetter.Truncation = .end, editing: Bool = false) -> TextBlock {
        type.block(.init(spans: [Span(text: text, face: face)], width: width, limit: limit, truncation: truncation, editing: editing))
    }

    private func lines(_ block: TextBlock, _ text: String) -> [String] {
        let bytes = Array(text.utf8)
        return (0..<block.lines).map { String(decoding: bytes[block.start($0)..<block.end($0)], as: UTF8.self) }
    }

    func testTabsBreakAndDrawAtTheSameStops() {
        let code = "if x {\n\tlet a = 1\n\t\treturn a\n}"
        let made = block(code)
        XCTAssertEqual(made.x(1, code.utf8.distance(from: code.startIndex, to: code.firstIndex(of: "l")!)), 28, accuracy: 0.01)
        XCTAssertEqual(made.x(2, code.utf8.distance(from: code.startIndex, to: code.firstIndex(of: "r")!)), 56, accuracy: 0.01)
        let table = "ab\tcd\tef\tgh\tij"
        XCTAssertEqual(lines(block(table, width: 85), table), ["ab\tcd\tef\t", "gh\tij"])
        for text in [table, code, "\u{5D0}\u{5D1}\t\u{5D2}\t12", "ab\t\u{5D0}\u{5D1}\t\u{5D2}"] {
            for width in stride(from: 30.0, through: 200, by: 7) {
                let made = block(text, width: width)
                XCTAssertTrue(made.widths.allSatisfy { $0 <= width + 0.01 }, "\(text) \(width) \(made.widths)")
            }
        }
    }

    func testLegacyStrikeUsesTheRunsInkAndCapHeight() throws {
        let large = Face(family: Palette.system, size: 26, weight: 700)
        let red = Ink(1, 0, 0), blue = Ink(0, 0, 1)
        let first = Span(text: "Éa", face: face, flags: 4, ink: red, legacyStrike: true)
        let second = Span(text: "Big", face: large, flags: 4, ink: blue, legacyStrike: true)
        var key = Typesetter.Key(spans: [first, second], width: .infinity)
        let made = type.block(key)
        XCTAssertEqual(made.strikes.count, 2)
        let a = try XCTUnwrap(made.strikes.first), b = try XCTUnwrap(made.strikes.last)
        let edge = made.x(0, first.text.utf8.count)
        XCTAssertEqual(a.ink, red)
        XCTAssertEqual(b.ink, blue)
        XCTAssertEqual(a.rect, CGRect(x: 0, y: CGFloat(made.baselines[0]) - type.shaper.metrics(face).font.capHeight / 2,
                                      width: edge.rounded(.up), height: 1))
        XCTAssertEqual(b.rect, CGRect(x: edge.rounded(.down), y: CGFloat(made.baselines[0]) - type.shaper.metrics(large).font.capHeight / 2,
                                      width: made.widths[0].rounded(.up) - edge.rounded(.down), height: 1))
        key.spans[0].legacyStrike = false
        key.spans[1].legacyStrike = false
        let ordinary = type.block(key)
        XCTAssertFalse(ordinary === made)
        XCTAssertTrue(ordinary.strikes.isEmpty)
    }

    func testLegacyStrikeOnAMixedRightToLeftLine() throws {
        let prefix = "אב", run = "גד"
        let spans = [Span(text: prefix, face: face),
                     Span(text: run, face: face, flags: 4, legacyStrike: true),
                     Span(text: "ה ABC", face: face)]
        let made = type.block(.init(spans: spans, width: .infinity))
        let start = made.x(0, prefix.utf8.count)
        let end = made.x(0, (prefix + run).utf8.count)
        XCTAssertGreaterThan(start, end)
        XCTAssertEqual(made.strikes.count, 1)
        let strike = try XCTUnwrap(made.strikes.first)
        XCTAssertEqual(strike.rect.minX, CGFloat(end.rounded(.up)))
        XCTAssertEqual(strike.rect.maxX, CGFloat(start.rounded(.down)))
        XCTAssertEqual(strike.rect.height, 1)
    }

    func testLegacyStrikeStopsAtTheVisibleLineEnd() {
        let span = Span(text: "one two three four five six seven", face: face, flags: 4, legacyStrike: true)
        for truncation in [Typesetter.Truncation.end, .middle, .start, .clip] {
            let made = type.block(.init(spans: [span], width: 80, limit: 1, truncation: truncation))
            XCTAssertTrue(made.truncated)
            XCTAssertFalse(made.strikes.isEmpty)
            for strike in made.strikes {
                XCTAssertGreaterThanOrEqual(strike.rect.minX, 0)
                XCTAssertLessThanOrEqual(strike.rect.maxX, CGFloat(made.widths[strike.line]))
            }
        }
    }

    func testLegacyStrikeFollowsWrappedLines() {
        let span = Span(text: "one two three four five six seven", face: face, flags: 4, legacyStrike: true)
        let made = type.block(.init(spans: [span], width: 70))
        XCTAssertGreaterThan(made.lines, 1)
        XCTAssertEqual(made.strikes.count, made.lines)
        let cap = type.shaper.metrics(face).font.capHeight
        for strike in made.strikes {
            XCTAssertEqual(strike.rect.minY, CGFloat(made.baselines[strike.line]) - cap / 2)
            XCTAssertEqual(strike.rect.height, 1)
        }
    }

    func testPaintedLinesAreAsWideAsTheLayoutSays() {
        let bold = Face(family: Palette.system, size: 14, weight: 700)
        for text in ["Plain text that wraps onto a second and a third line", "שלום עולם, one two (12:45) مرحبا بالعالم", "Résumé 👩‍👩‍👧 and 👋🏽 日本語のテキスト"] {
            for width in stride(from: 60.0, through: 300, by: 20) {
                let cut = text.index(text.startIndex, offsetBy: 12)
                let spans = [Span(text: String(text[..<cut]), face: face), Span(text: String(text[cut...]), face: bold, ink: Ink(1, 0, 0), kern: 0.5)]
                let made = type.block(.init(spans: spans, width: width))
                XCTAssertEqual(made.start(0), 0)
                XCTAssertEqual(made.end(made.lines - 1), text.utf8.count)
                for line in 1..<max(1, made.lines) { XCTAssertEqual(made.start(line), made.end(line - 1), text) }
                XCTAssertEqual(made.widths.max()!, Double(made.size.width), accuracy: 1.5, "\(text) \(width)")
                XCTAssertLessThanOrEqual(made.widths.max()!, width + 0.5, "\(text) \(width)")
            }
        }
    }

    func testBreakingInsideAWordFitsTheGlyphsOnEachLine() {
        let face = Face(family: Palette.system, size: 28, weight: 400)
        for (text, width) in [("المحادثات", 78.0), ("التحديثات", 76.0), ("ToToToTo", 56.0)] {
            let made = type.block(.init(spans: [Span(text: text, face: face)], width: width))
            XCTAssertEqual(lines(made, text).joined(), text)
            XCTAssertLessThanOrEqual(made.widths.max()!, width + 0.5, text)
            XCTAssertEqual(made.widths.max()!, Double(made.size.width), accuracy: 1, text)
        }
    }

    func testLinesEndBeforeTheNewlineAndOnlyFieldsKeepAnEmptyLastOne() {
        let text = "é one\n\ntwo\n"
        XCTAssertEqual(lines(block(text), text), ["é one", "", "two"])
        XCTAssertEqual(lines(block(text, editing: true), text), ["é one", "", "two", ""])
        XCTAssertEqual(block(text, editing: true).size.height, block(text).size.height / 3 * 4)
        XCTAssertEqual(lines(block("\n", editing: true), "\n"), ["", ""])
        XCTAssertEqual(block("a\0b").end(0), 3)
    }

    func testAZeroWidthLabelDoesNotSplitComposedCharacters() {
        let text = "A👨🏽‍💻e\u{301}🇬🇧B"
        let collapsed = block(text, width: 0)
        XCTAssertEqual(lines(collapsed, text), text.map(String.init))
        XCTAssertEqual(collapsed.size.height, block(text, width: 1).size.height)
        let clipped = block(text, width: 0, limit: 2, .clip)
        XCTAssertEqual(clipped.end(1), "A👨🏽‍💻".utf8.count)
    }

    func testALimitedTextIsShortenedWhereItsStyleAsks() {
        let text = "one two three four five six seven"
        let whole = block(text), width = whole.widths[0] / 2
        for truncation in [Typesetter.Truncation.end, .middle, .start] {
            let made = block(text, width: width, limit: 1, truncation)
            XCTAssertTrue(made.truncated)
            XCTAssertEqual(made.lines, 1)
            XCTAssertLessThanOrEqual(made.widths[0], width + 0.5)
            XCTAssertGreaterThan(made.widths[0], width * 0.7)
            let isTailShown = made.x(0, text.utf8.count - 1) < made.widths[0] - 1
            XCTAssertEqual(isTailShown, truncation != .end, "\(truncation)")
        }
        XCTAssertEqual(block(text, width: width, .middle).lines, 1)
        XCTAssertGreaterThan(block(text, width: width, .end).lines, 1)
        let clipped = block(text, width: width, limit: 1, .clip)
        XCTAssertTrue(clipped.truncated)
        XCTAssertLessThan(clipped.end(0), text.utf8.count)
        XCTAssertTrue(block("one\ntwo", width: 300, limit: 1).truncated)
        XCTAssertGreaterThan(block("one\ntwo", width: 300, limit: 1).widths[0], block("one").widths[0])
    }

    func testLinesJoinedInOneRowAreMeasuredAsTheyAreDrawn() {
        let text = "Mara\n\nTy\noffice"
        for truncation in [Typesetter.Truncation.middle, .start] {
            let whole = block(text, truncation)
            XCTAssertEqual(whole.lines, 1)
            XCTAssertEqual(whole.widths[0], Double(whole.size.width), accuracy: 1, "\(truncation)")
            for width in stride(from: whole.widths[0] - 8, to: whole.widths[0], by: 1) {
                let made = block(text, width: width, truncation)
                XCTAssertLessThanOrEqual(made.widths[0], width + 0.5, "\(truncation) \(width)")
            }
        }
    }

    func testBalancedLinesAreCloserInWidth() {
        let text = "Balanced titles do not leave one word alone"
        let width = block(text).widths[0] * 0.8
        let plain = block(text, width: width), balanced = block(text, width: width, .balance)
        XCTAssertEqual(plain.lines, 2)
        XCTAssertEqual(balanced.lines, 2)
        XCTAssertLessThan(abs(balanced.widths[0] - balanced.widths[1]), abs(plain.widths[0] - plain.widths[1]))
    }

    func testTheElementsOwnFontSetsTheLineHeight() {
        let small = Face(family: Palette.system, size: 10, weight: 400)
        let spans = [Span(text: "small", face: small), Span(text: " large", face: face)]
        let own = type.block(.init(spans: spans, width: .infinity, base: face)), first = type.block(.init(spans: spans, width: .infinity))
        XCTAssertEqual(own.height, block("x").height)
        XCTAssertLessThan(first.height, own.height)
        let fixed = type.block(.init(spans: spans, width: .infinity, lineHeight: 30))
        XCTAssertEqual(fixed.size.height, 30)
    }

    func testATextIsSplitOnceForAllItsWidths() throws {
        let spans = [Span(text: "Plain text at 12:45\n", face: face), Span(text: "שלום עולם one ", face: face, ink: Ink(1, 0, 0), kern: 0.5),
                     Span(text: "\u{fffc}", face: face, attachment: 17), Span(text: " 日本語のテキスト 👩‍👩‍👧", face: face, gap: 3)]
        for (limit, truncation) in [(0, Typesetter.Truncation.end), (2, .end), (1, .middle)] {
            for width in stride(from: 20.0, through: 340, by: 40) {
                let key = Typesetter.Key(spans: spans, width: width, limit: limit, truncation: truncation)
                let made = type.block(key), alone = try Typesetter(palette: type.palette, images: type.images).block(key)
                XCTAssertEqual(made.size, alone.size)
                XCTAssertEqual(made.truncated, alone.truncated)
                XCTAssertEqual(made.widths, alone.widths)
                XCTAssertEqual(made.baselines, alone.baselines)
                XCTAssertEqual((0..<made.lines).map { made.start($0)..<made.end($0) }, (0..<alone.lines).map { alone.start($0)..<alone.end($0) })
            }
        }
        XCTAssertEqual(Set(type.splits.values.joined().map { $0.spans.map(\.text).joined() }), [spans.map(\.text).joined(), "\u{2026}"])
    }

    func testASplitTextIsForgottenAfterAFewFrames() throws {
        _ = block("some words", width: 60)
        let first = try XCTUnwrap(type.splits.values.first?.first)
        for _ in 0..<8 { type.sweep() }
        XCTAssertTrue(type.splits.isEmpty)
        _ = block("some words", width: 50)
        XCTAssertTrue(type.splits.values.first?.first === first)
        for _ in 0..<16 { type.sweep() }
        _ = block("some words", width: 40)
        XCTAssertFalse(type.splits.values.first?.first === first)
    }

    func testOnlySoMuchSplitTextIsKept() {
        let part = String(repeating: "word ", count: 1000)
        for index in 0..<10 { _ = block("\(index)" + part, limit: 1) }
        XCTAssertEqual(type.splits.values.joined().count, Typesetter.splitCapacity / 5001)
        XCTAssertEqual(block("9" + part, limit: 1).end(0), 5001)
    }

    func testShapingIsSharedBetweenColorsAndForgetsOldText() {
        let shaper = HostTextShaper(), style = shaper.style(face)
        let first = shaper.clusters(of: "shared text\nsecond", style: style)
        XCTAssertEqual(first.map { $0.range.length }.reduce(0, +), 18)
        for index in 0..<(HostTextShaper.capacity * 2) { _ = shaper.clusters(of: "\(index)", style: style) }
        XCTAssertEqual(shaper.clusters(of: "shared text\nsecond", style: style), first)
        XCTAssertEqual(shaper.lineBreaks(in: "a b\nc"), [2, 4, 5])
    }

    func testALongTextThatKeepsChangingLeavesFewOldCopies() {
        let long = String(repeating: "line\n", count: 40), shown = block(long), title = block("title")
        XCTAssertGreaterThan(shown.lines, 24)
        for step in 1...300 {
            type.sweep()
            type.keep(shown)
            _ = block(long + "\(step)")
            XCTAssertLessThanOrEqual(type.blocks.count, 18)
            if step < 128 { XCTAssertTrue(type.blocks.values.contains { $0 === title }) }
        }
        XCTAssertFalse(type.blocks.values.contains { $0 === title })
        XCTAssertTrue(block(long) === shown)
    }

    private func highlighted(_ text: String, _ range: Range<Int>, width: Double = 120, limit: Int = 2) -> TextBlock {
        let letters = Array(text), accent = Ink(0.2, 0.4, 1)
        let parts = [(letters[..<range.lowerBound], Ink(0, 0, 0)), (letters[range], accent), (letters[range.upperBound...], Ink(0, 0, 0))]
        return type.block(.init(spans: parts.filter { !$0.0.isEmpty }.map { Span(text: String($0.0), face: face, ink: $0.1) }, width: width, limit: limit))
    }

    func testAHighlightThatMovesKeepsTheLineLayout() {
        let text = "The meeting moved, AVATAR ждёт на станции مرحبا بالعالم and then some more words"
        let plain = block(text, width: 120, limit: 2)
        XCTAssertTrue(plain.truncated)
        for start in stride(from: 0, to: text.count - 6, by: 3) {
            let made = highlighted(text, start..<(start + 5))
            XCTAssertFalse(made === plain)
            XCTAssertTrue(made.layout === plain.layout, "\(start)")
            XCTAssertEqual(made.widths, plain.widths, "\(start)")
        }
        XCTAssertFalse(highlighted(text, 4..<9, width: 121).layout === plain.layout)
        XCTAssertFalse(highlighted(text, 4..<9, limit: 3).layout === plain.layout)
        let bold = [Span(text: "The ", face: face), Span(text: String(text.dropFirst(4)), face: Face(family: Palette.system, size: 14, weight: 700))]
        XCTAssertFalse(type.block(.init(spans: bold, width: 120, limit: 2)).layout === plain.layout)
    }

    func testAHighlightInsideAQuoteKeepsItsFramesAndTitle() {
        let before = "Before\n", quoted = "quoted words that wrap onto more lines", after = "\nafter the quote"
        var quote = LoomQuote(id: "q", color: .token("accent"))
        quote.header = "Header"
        let title = Span(text: "Header", face: face, ink: Ink(1, 0, 0))
        let quotes = [Quoted(range: NSRange(location: before.utf16.count, length: quoted.utf16.count), quote: quote, title: title)]
        func made(_ parts: [String]) -> TextBlock {
            let spans = parts.enumerated().map { Span(text: $1, face: face, ink: Ink($0 % 2 == 0 ? 0 : 1, 0, 0)) }
            return type.block(.init(spans: spans, quotes: quotes, width: 140))
        }
        let plain = made([before + quoted + after])
        let lit = made([before + "quoted ", "words", " that wrap onto more lines" + after])
        XCTAssertTrue(lit.layout === plain.layout)
        XCTAssertEqual(lit.quotes.map(\.frame), plain.quotes.map(\.frame))
        XCTAssertEqual(lit.quotes.count, 1)
        XCTAssertTrue(lit.quotes.first?.title === type.block(.init(spans: [title], width: .infinity, limit: 1)))
        XCTAssertEqual(lit.baselines, plain.baselines)
        XCTAssertGreaterThan(plain.lines, 3)
    }

    func testALineLayoutIsForgottenSoonAfterItsTextIsGone() {
        let text = "one two three four five six seven"
        let shown = block(text, width: 90)
        for _ in 0..<400 {
            type.keep(shown)
            type.sweep()
        }
        XCTAssertTrue(highlighted(text, 4..<7, width: 90, limit: 0).layout === shown.layout)
        for _ in 0..<48 { type.sweep() }
        XCTAssertTrue(type.layouts.isEmpty)
        XCTAssertTrue(block(text, width: 90) === shown)
        XCTAssertFalse(highlighted(text, 8..<13, width: 90, limit: 0).layout === shown.layout)
    }

    func testTextsThatDifferOnlyAtTheStartAreKeptApart() {
        let ending = " and then the same words up to the end"
        let wide = block("WWWW" + ending, width: 900), narrow = block("iiii" + ending, width: 900)
        XCTAssertFalse(wide === narrow)
        XCTAssertFalse(wide.layout === narrow.layout)
        XCTAssertGreaterThan(wide.size.width, narrow.size.width)
        XCTAssertTrue(block("WWWW" + ending, width: 900) === wide)
    }

    func testRandomTextsAreLaidOutAsWithoutTheirPaint() {
        var random = SplitMix(state: 7)
        let faces = [face, face, face, Face(family: Palette.system, size: 14, weight: 700), Face(family: Palette.system, size: 19, weight: 400)]
        let words = ["the", "AVATAR", "office", "встреча", "на", "مرحبا", "بالعالم", "שלום", "(12:45)", "日本語", "👩‍👩‍👧", "e\u{301}te\u{301}", "-5%", "a\u{a0}b", "\n", "extraordinarily"]
        var shared = 0
        for index in 0..<700 {
            let scalars = Array((0..<Int.random(in: 1...14, using: &random)).map { _ in words.randomElement(using: &random)! }.joined(separator: " ").unicodeScalars)
            var spans: [Span] = [], start = 0
            while start < scalars.count {
                let end = min(scalars.count, start + Int.random(in: 1...12, using: &random))
                var text = String.UnicodeScalarView()
                text.append(contentsOf: scalars[start..<end])
                var span = Span(text: String(text), face: faces.randomElement(using: &random)!, flags: [0, 0, 1, 2, 4].randomElement(using: &random)!, ink: Ink(Double(start % 3) / 2, 0, 0))
                if Int.random(in: 0..<8, using: &random) == 0 { span.kern = 0.5 }
                if Int.random(in: 0..<10, using: &random) == 0 { span.gap = 3 }
                if Int.random(in: 0..<12, using: &random) == 0 { span.attachment = 18 }
                spans.append(span)
                start = end
            }
            let key = Typesetter.Key(spans: spans, width: Double.random(in: 20...260, using: &random), limit: Int.random(in: 0...3, using: &random),
                                     truncation: [.end, .end, .middle, .start, .balance, .clip].randomElement(using: &random)!, indent: [0, 0, 14].randomElement(using: &random)!,
                                     base: Bool.random(using: &random) ? face : nil, editing: Bool.random(using: &random), natural: Bool.random(using: &random))
            let plain = key.unpainted
            if plain.spans.count < spans.count { shared += 1 }
            let expected = TextLayout(key, type: type), made = TextLayout(plain, type: type)
            XCTAssertEqual(made.size, expected.size, "\(index)")
            XCTAssertEqual(made.truncated, expected.truncated, "\(index)")
            XCTAssertEqual(made.bounds, expected.bounds, "\(index)")
            XCTAssertEqual(made.cuts, expected.cuts, "\(index)")
            XCTAssertEqual(made.baselines, expected.baselines, "\(index)")
            XCTAssertEqual(made.lineMetrics, expected.lineMetrics, "\(index)")
            XCTAssertEqual(made.rightToLeft, expected.rightToLeft, "\(index)")
            XCTAssertEqual(made.ellipsisAt, expected.ellipsisAt, "\(index)")
        }
        XCTAssertGreaterThan(shared, 300)
    }
}
