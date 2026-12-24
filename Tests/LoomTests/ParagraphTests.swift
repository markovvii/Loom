#if canImport(CoreText)
import CoreText
#endif
import Foundation
import XCTest
@testable import LoomCore

final class ParagraphTests: XCTestCase {
    private final class FixedShaper: LoomTextShaper {
        func clusters(of text: String, style: LoomClusterStyle) -> [LoomGlyphCluster] {
            var location = 0
            return text.map { character in
                let length = character.utf16.count
                defer { location += length }
                let isRightToLeft = character.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) }
                return LoomGlyphCluster(range: NSRange(location: location, length: length), advance: 10 + style.kern, rightToLeft: isRightToLeft)
            }
        }
    }

    private final class RecordingShaper: LoomTextShaper {
        private let fixed = FixedShaper()
        private(set) var texts: [String] = []

        func clusters(of text: String, style: LoomClusterStyle) -> [LoomGlyphCluster] {
            texts.append(text)
            return fixed.clusters(of: text, style: style)
        }

        func taken() -> [String] {
            defer { texts = [] }
            return texts
        }
    }

    private let shaper = FixedShaper()

    #if canImport(AppKit) && canImport(CoreText)
    private let font = LoomFont.systemFont(ofSize: 13)
    private let small = LoomFont.systemFont(ofSize: 9)
    #else
    private let font = LoomFont(name: "Fixed", size: 13, ascender: 12, descender: -3, capHeight: 9)
    private let small = LoomFont(name: "Small", size: 9, ascender: 8, descender: -2, capHeight: 6)
    #endif

    private func content(_ text: String, kern: CGFloat = 0) -> LoomClusterText {
        LoomClusterText([.init(text, style: LoomClusterStyle(font: font, kern: kern))], shaper: shaper)
    }

    private func block(_ location: Int, _ length: Int, id: Int = 0) -> LoomParagraphBlock {
        LoomParagraphBlock(range: NSRange(location: location, length: length), padding: 4, trailingInset: 20, id: id)
    }

    private func breaks(_ text: String, width: CGFloat) -> [String] {
        let content = content(text)
        let breaker = content.breaker()
        var result: [String] = []
        var start = 0
        while start < content.length {
            let count = breaker.suggestedCount(at: start, width: width)
            guard count > 0 else { break }
            result.append((text as NSString).substring(with: NSRange(location: start, length: count)))
            start += count
        }
        return result
    }

    func testBlockLookupMatchesForManyOrUnorderedBlocks() {
        let ordered = (0 ..< 50).map { block($0 * 10, 7, id: $0) }
        let shuffled = ordered.reversed() as [LoomParagraphBlock]
        let fast = LoomParagraphBlocks(ordered)
        let slow = LoomParagraphBlocks(shuffled)
        for location in 0 ..< 510 {
            XCTAssertEqual(fast.block(at: location)?.id, slow.block(at: location)?.id)
            let range = NSRange(location: location, length: 4)
            XCTAssertEqual(fast.lastIndex(intersecting: range), ordered.lastIndex { NSIntersectionRange($0.range, range).length > 0 })
        }
        let overlapping = LoomParagraphBlocks([block(0, 20, id: 1), block(5, 5, id: 2)])
        XCTAssertEqual(overlapping.block(at: 6)?.id, 1)
        XCTAssertEqual(overlapping.lastIndex(intersecting: NSRange(location: 6, length: 2)), 1)
    }

    func testLinesBreakAfterSpacesHyphensAndHardBreaks() {
        XCTAssertEqual(breaks("one two three", width: 75), ["one two ", "three"])
        XCTAssertEqual(breaks("one two", width: 70), ["one two"])
        XCTAssertEqual(breaks("well-known", width: 60), ["well-", "known"])
        XCTAssertEqual(breaks("a\n\nb", width: 100), ["a\n", "\n", "b"])
        XCTAssertEqual(breaks("a\u{A0}b c", width: 35), ["a\u{A0}b ", "c"])
    }

    func testFigureSpaceKeepsANumberOnOneLine() {
        XCTAssertEqual(breaks("a 1\u{2007}000", width: 55), ["a ", "1\u{2007}000"])
    }

    func testLongWordsAndIdeographsBreakBetweenClusters() {
        XCTAssertEqual(breaks("abcdef", width: 25), ["ab", "cd", "ef"])
        XCTAssertEqual(breaks("👨‍👩‍👧‍👦👨‍👩‍👧‍👦", width: 5), ["👨‍👩‍👧‍👦", "👨‍👩‍👧‍👦"])
        XCTAssertEqual(breaks("ab漢字", width: 35), ["ab漢", "字"])
        XCTAssertEqual(breaks("abc", width: 0), [])
    }

    func testIdeographsKeepTheirPunctuation() {
        XCTAssertEqual(breaks("漢字。漢字", width: 25), ["漢", "字。", "漢字"])
        XCTAssertEqual(breaks("漢字「漢」", width: 35), ["漢字", "「漢」"])
        XCTAssertEqual(breaks("漢字!漢", width: 25), ["漢", "字!", "漢"])
        XCTAssertEqual(breaks("漢字\u{A0}漢", width: 35), ["漢", "字\u{A0}漢"])
    }

    func testHyphensStayWithTheNumberTheyPrecede() {
        XCTAssertEqual(breaks("low -5", width: 55), ["low ", "-5"])
        XCTAssertEqual(breaks("on 2026-12-22", width: 105), ["on ", "2026-12-22"])
        XCTAssertEqual(breaks("over-long", width: 60), ["over-", "long"])
    }

    func testTrailingSpacesDoNotCountAsInk() {
        let line = content("ab  ").breaker().rest(at: 0)
        XCTAssertEqual(line.metrics.width, 40)
        XCTAssertEqual(line.metrics.inkWidth, 20)
        XCTAssertEqual(line.pen(flush: 1, width: 100), 80)
        XCTAssertEqual(line.pen(flush: 1, width: 10), 0)
    }

    func testCaretsAndHitsFollowRightToLeftRuns() {
        let line = content("ab שלו").breaker().rest(at: 0)
        XCTAssertFalse(line.startsRightToLeft)
        XCTAssertTrue(line.containsRightToLeft)
        XCTAssertEqual(line.glyphs.map(\.range.location), [0, 1, 2, 5, 4, 3])
        XCTAssertEqual(line.caret(at: 1).primary, 10)
        XCTAssertEqual(line.caret(at: 3), LoomLineCaret(primary: 60, secondary: 30))
        XCTAssertEqual(line.caret(at: 6).primary, 30)
        XCTAssertEqual(line.character(at: CGPoint(x: 2, y: 0)), 0)
        XCTAssertEqual(line.character(at: CGPoint(x: 8, y: 0)), 1)
        XCTAssertEqual(line.character(at: CGPoint(x: 58, y: 0)), 3)
        XCTAssertEqual(line.character(at: CGPoint(x: 32, y: 0)), 6)
        XCTAssertEqual(line.glyphExtent(of: NSRange(location: 3, length: 2)), LoomLineExtent(minX: 40, maxX: 60))
        XCTAssertNil(line.glyphExtent(of: NSRange(location: 9, length: 2)))
    }

    func testRightToLeftParagraphsKeepNumbersInOrder() {
        let line = content("שלו 12 אב").breaker().rest(at: 0)
        XCTAssertTrue(line.startsRightToLeft)
        XCTAssertEqual(line.glyphs.map(\.range.location), [8, 7, 6, 4, 5, 3, 2, 1, 0])
        let wrapped = content("שלו ab").breaker().line(at: 4, count: 2)
        XCTAssertEqual(wrapped.glyphs.map(\.range.location), [4, 5])
    }

    func testNumbersKeepRightToLeftWordsInReadingOrder() {
        func order(_ text: String) -> [Int] { content(text).breaker().rest(at: 0).glyphs.map(\.range.location) }
        XCTAssertEqual(order("ab שלו 12 אב"), [0, 1, 2, 11, 10, 9, 7, 8, 6, 5, 4, 3])
        XCTAssertEqual(order("12 שלו"), [5, 4, 3, 2, 0, 1])
        XCTAssertEqual(order("שלו 12 ab"), [7, 8, 6, 4, 5, 3, 2, 1, 0])
        XCTAssertEqual(order("שלו 1.5 25%"), [8, 9, 10, 7, 4, 5, 6, 3, 2, 1, 0])
        XCTAssertEqual(order("שלו ab 12"), [4, 5, 6, 7, 8, 3, 2, 1, 0])
        XCTAssertEqual(order("ab 12 cd"), Array(0..<8))
        XCTAssertEqual(order("ab, 12."), Array(0..<7))
    }

    func testRightToLeftLinesHangTheirTrailingSpaceOnTheLeft() {
        let breaker = content("שלו אב").breaker()
        let line = breaker.line(at: 0, count: 4)
        XCTAssertEqual(line.metrics.width, 40)
        XCTAssertEqual(line.metrics.inkWidth, 30)
        XCTAssertEqual(line.glyphs.map(\.x), [-10, 0, 10, 20])
        let pen = line.pen(flush: 1, width: 30)
        XCTAssertEqual(pen + line.caret(at: 0).primary, 30)
        XCTAssertEqual(line.glyphExtent(of: NSRange(location: 0, length: 3)), LoomLineExtent(minX: 0, maxX: 30))
    }

    func testTruncationKeepsTheAskedEnd() {
        let content = content("abcdefgh")
        let line = content.breaker().rest(at: 0)
        #if canImport(CoreGraphics)
        let ink = LoomColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        #else
        let ink = LoomColor.black
        #endif
        func shown(_ truncation: LoomTextTruncation, width: CGFloat, reserve: CGFloat = 0) -> [Int] {
            let result = line.truncated(maxWidth: width, reserve: reserve, truncation: truncation) { content.mark("…", font: font, color: ink) }
            XCTAssertEqual(result.line.characterRange, NSRange(location: 0, length: 8))
            return result.line.glyphs.map { $0.isToken ? -1 : $0.range.location }
        }
        XCTAssertEqual(shown(.end, width: 81), [0, 1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(shown(.end, width: 80), [0, 1, 2, 3, 4, 5, 6, -1])
        XCTAssertEqual(shown(.end, width: 50, reserve: 20), [0, 1, -1])
        XCTAssertEqual(shown(.start, width: 50), [-1, 4, 5, 6, 7])
        XCTAssertEqual(shown(.middle, width: 50), [0, 1, -1, 6, 7])
        XCTAssertEqual(shown(.end, width: 1), [-1])
        let cut = line.truncated(maxWidth: 50, reserve: 0, truncation: .end) { content.mark("…", font: font, color: ink) }.line
        XCTAssertEqual(cut.caret(at: 4).primary, 40)
        XCTAssertEqual(cut.caret(at: 6).primary, 0)
        XCTAssertEqual(cut.caret(at: 8).primary, 0)
    }

    func testMeasuringGivesTheSameLinesAsDrawing() {
        let texts = ["", "plain words, 12 apples", "caf\u{E9} \u{2014} 3\u{A0}000 \u{20AC}", "\u{65E5}\u{672C}\u{8A9E} text", "trailing   ", "one\ntwo\n\nthree",
                     "\u{05D0}\u{05D1} \u{05D2}", "abc \u{05D0}\u{05D1} 12 \u{05D2} xyz", "\u{05D0}\u{05D1} 12 abc", "\u{1F468}\u{200D}\u{1F469} e\u{301}"]
        #if canImport(CoreGraphics)
        let ink = LoomColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        #else
        let ink = LoomColor.black
        #endif
        for text in texts {
            let runs = [LoomClusterText.Run(text, style: LoomClusterStyle(font: font, kern: 1)), .init(" end", style: LoomClusterStyle(font: small))]
            for content in [content(text), LoomClusterText(runs, shaper: shaper)] {
                let breaker = content.breaker(), measurer = LoomClusterBreaker.Measurer(breaker), mark = content.mark("\u{2026}", font: font, color: ink)
                func check(_ line: LoomClusterBreaker.Measurer.Line, _ drawn: LoomClusterLine, _ note: String) {
                    XCTAssertEqual(line.characterRange, drawn.characterRange, note)
                    XCTAssertEqual(line.metrics, drawn.metrics, note)
                    XCTAssertEqual(line.cut, drawn.cut, note)
                    XCTAssertEqual(line.flowsRightToLeft, drawn.containsRightToLeft, note)
                }
                XCTAssertEqual(measurer.length, breaker.length)
                for width in [5, 35, 72, 1000] as [CGFloat] {
                    var start = 0
                    while start < content.length {
                        let count = breaker.count(at: start, width: width), note = "\(text) \(start) \(width)"
                        XCTAssertEqual(measurer.count(at: start, width: width), count, note)
                        XCTAssertEqual(measurer.suggestedCount(at: start, width: width), breaker.suggestedCount(at: start, width: width), note)
                        guard count > 0 else { break }
                        check(measurer.line(at: start, count: count), breaker.line(at: start, count: count), note)
                        check(measurer.rest(at: start), breaker.rest(at: start), note)
                        for truncation in [.end, .middle, .start] as [LoomTextTruncation] {
                            let line = measurer.lastLine(at: start, count: count, width: width, truncation: truncation) { mark }
                            let drawn = breaker.lastLine(at: start, count: count, width: width, truncation: truncation) { mark }
                            check(line.line, drawn.line, "\(note) \(truncation)")
                            check(line.source, drawn.source, "\(note) \(truncation)")
                            XCTAssertEqual(line.isCut, drawn.line !== drawn.source, "\(note) \(truncation)")
                        }
                        start += count
                    }
                }
            }
        }
    }

    func testRunsAreShapedWithTheirOwnText() {
        var struck = LoomClusterStyle(font: font), picture = LoomClusterStyle(font: font), bold = LoomClusterStyle(font: small)
        struck.strikethrough = true
        struck.gap = 3
        picture.attachment = 20
        bold.face = 1
        let shaper = RecordingShaper()
        let text = LoomClusterText([.init("caf\u{E9} ", style: LoomClusterStyle(font: font)), .init("\u{1F468}\u{200D}\u{1F469}x", style: struck), .init("", style: bold),
                                    .init("\u{FFFC}", style: picture), .init("bold", style: bold), .init(" \u{43A}\u{43E}\u{442}", style: struck)], shaper: shaper)
        let breaker = text.breaker()
        XCTAssertEqual(shaper.taken(), ["caf\u{E9} \u{1F468}\u{200D}\u{1F469}x", "bold", " \u{43A}\u{43E}\u{442}"])
        let line = breaker.rest(at: 0)
        XCTAssertEqual(shaper.taken(), [])
        XCTAssertEqual(line.glyphs.map(\.range.location), [0, 1, 2, 3, 4, 5, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19])
        XCTAssertEqual(line.glyphs.map(\.advance), [10, 10, 10, 10, 10, 10, 13, 20, 10, 10, 10, 10, 10, 10, 10, 13])
        XCTAssertEqual(line.glyphs.map(\.style.strikethrough), [false, false, false, false, false, true, true, false, false, false, false, false, true, true, true, true])
        XCTAssertEqual(line.glyphs.map(\.style.face), [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 0, 0, 0, 0])
        XCTAssertEqual(line.metrics.ascent, font.ascender)
        XCTAssertEqual(breaker.line(at: 12, count: 4).metrics.ascent, small.ascender)
        XCTAssertEqual(shaper.taken(), [])
        let part = breaker.line(at: 13, count: 5)
        XCTAssertEqual(shaper.taken(), ["old", " \u{43A}"])
        XCTAssertEqual(part.glyphs.map(\.range.location), [13, 14, 15, 16, 17])
        XCTAssertEqual(part.glyphs.map(\.advance), [10, 10, 10, 10, 10])
        XCTAssertEqual(part.glyphs.map(\.style.face), [1, 1, 1, 0, 0])
    }

    func testAnEllipsisKeepsItsOwnStyle() {
        #if canImport(CoreGraphics)
        let ink = LoomColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        #else
        let ink = LoomColor.black
        #endif
        let text = LoomClusterText([.init("one ", style: LoomClusterStyle(font: font)), .init("two three", style: LoomClusterStyle(font: small))], shaper: shaper)
        let mark = text.mark("\u{2026}", font: font, color: ink)
        for truncation in [.end, .middle, .start] as [LoomTextTruncation] {
            let line = text.breaker().lastLine(at: 0, count: 8, width: 80, truncation: truncation) { mark }.line
            XCTAssertEqual(line.glyphs.filter(\.isToken).map(\.style.color), [ink])
            for glyph in line.glyphs where !glyph.isToken {
                XCTAssertNil(glyph.style.color)
                XCTAssertTrue(glyph.style.font === (glyph.range.location < 4 ? font : small))
            }
            let again = line.cut(to: 50, truncation: truncation, mark: mark)
            XCTAssertEqual(again.glyphs.last { $0.isToken }?.style.color, ink)
        }
    }

    func testLettersAreToldFromOtherCharactersByTheirProperties() {
        for unit in UInt16.min ... .max {
            guard let scalar = Unicode.Scalar(unit), scalar.properties.isAlphabetic else { continue }
            for isRightToLeft in [false, true] {
                let kind = LoomClusterText.kind([0x20, unit], 1 ..< 2, isRightToLeft: isRightToLeft)
                XCTAssertEqual(kind.direction, isRightToLeft ? .rightToLeft : .leftToRight, String(unit, radix: 16))
                XCTAssertEqual(kind.isWhitespace, scalar.properties.isWhitespace, String(unit, radix: 16))
            }
        }
        for unit in UInt16.min ... .max {
            guard let scalar = Unicode.Scalar(unit), !scalar.properties.isAlphabetic else { continue }
            XCTAssertFalse(LoomClusterText.kind([unit], 0 ..< 1, isRightToLeft: false).direction.isStrong, String(unit, radix: 16))
        }
    }

    func testTruncatedLinesKeepTheParagraphDirection() {
        let text = content("שלו ab גדה")
        let line = text.breaker().rest(at: 4)
        XCTAssertEqual(line.glyphs.map(\.range.location), [9, 8, 7, 6, 4, 5])
        let cut = line.truncated(maxWidth: 50, reserve: 0, truncation: .end) { content("…").breaker().rest(at: 0) }.line
        XCTAssertEqual(cut.glyphs.map { $0.isToken ? -1 : $0.range.location }, [-1, 7, 6, 4, 5])
    }

    func testTabsReachTheStopsOfTheirLine() {
        func carets(_ text: String, width: CGFloat = 1_000) -> [[CGFloat]] {
            let content = content(text), breaker = content.breaker()
            var lines: [[CGFloat]] = [], start = 0
            while start < content.length {
                let line = breaker.line(at: start, count: breaker.suggestedCount(at: start, width: width))
                start = NSMaxRange(line.characterRange)
                lines.append((line.characterRange.location...start).map { line.caret(at: $0).primary })
            }
            return lines
        }
        XCTAssertEqual(carets("a\tb\tc"), [[0, 10, 28, 38, 56, 66]])
        XCTAssertEqual(carets("\t\tx"), [[0, 28, 56, 66]])
        XCTAssertEqual(carets("abc\tdef\tg", width: 60), [[0, 10, 20, 30, 56], [0, 10, 20, 30, 56], [0, 10]])
        XCTAssertEqual(carets(String(repeating: "\t", count: 14) + "x")[0].suffix(4), [336, 336, 336, 346])
        XCTAssertEqual(carets("\u{5D0}\t\u{5D1}"), [[28, 18, 10, 0]])
        let kerned = content("a\tb", kern: 5).breaker().rest(at: 0)
        XCTAssertEqual(kerned.caret(at: 2).primary, 28)
        let line = content("a\tbcdef").breaker().rest(at: 0)
        XCTAssertEqual(line.truncated(maxWidth: 60, reserve: 0, truncation: .end) { content("…").breaker().rest(at: 0) }.line.glyphs.map(\.x), [0, 10, 28, 38, 48])
    }

    #if canImport(AppKit) && canImport(CoreText)
    private final class CoreTextShaper: LoomTextShaper {
        let font: LoomFont
        init(_ font: LoomFont) { self.font = font }

        func clusters(of text: String, style: LoomClusterStyle) -> [LoomGlyphCluster] {
            (0..<text.utf16.count).map { index in
                let range = NSRange(location: index, length: 1), letter = (text as NSString).substring(with: range)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: letter, attributes: [.init(kCTFontAttributeName as String): font]))
                let isRightToLeft = letter.unicodeScalars.contains { (0x0590...0x05FF).contains($0.value) }
                return LoomGlyphCluster(range: range, advance: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)), rightToLeft: isRightToLeft)
            }
        }
    }

    func testTabsMatchCoreText() {
        for size in [9, 13, 17, 30] as [CGFloat] {
            let font = CTFontCreateWithName("Menlo" as CFString, size, nil), shaper = CoreTextShaper(font)
            for text in ["a\tb\tc", "if x {\n\tlet a = 1\n\t\treturn a\n}", "ab\tcd\tef\tgh\tij", "abcdefgh\tb  \tc", String(repeating: "\t", count: 15) + "x",
                         "ab\t\u{5D0}\u{5D1}\t\u{5D2}", "\u{5D0}\u{5D1}\tcd\t\u{5D2}", "ab \u{5D0} \t \u{5D1}"] {
                let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font]))
                let breaker = LoomClusterText([.init(text, style: LoomClusterStyle(font: font))], shaper: shaper).breaker()
                for width in [60, 100, 200, 1_000] as [CGFloat] {
                    var start = 0
                    while start < breaker.length {
                        let count = breaker.suggestedCount(at: start, width: width), note = "\(text) \(size) \(width) \(start)"
                        guard count == CTTypesetterSuggestLineBreak(typesetter, start, Double(width)) else { XCTFail(note); break }
                        let line = breaker.line(at: start, count: count)
                        let reference = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                        XCTAssertEqual(line.metrics.width, CGFloat(CTLineGetTypographicBounds(reference, nil, nil, nil)), accuracy: 0.05, note)
                        for index in start..<(start + count) where !(text as NSString).substring(with: NSRange(location: index, length: 1)).contains("\n") {
                            let place = line.glyphExtent(of: NSRange(location: index, length: 1))
                            let runs = (CTLineGetGlyphRuns(reference) as? [CTRun]) ?? []
                            let x = runs.lazy.compactMap { run -> CGFloat? in
                                let count = CTRunGetGlyphCount(run)
                                var indices = [CFIndex](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
                                CTRunGetStringIndices(run, CFRange(), &indices)
                                CTRunGetPositions(run, CFRange(), &positions)
                                return indices.firstIndex(of: index).map { positions[$0].x }
                            }.first
                            if let place, let x { XCTAssertEqual(place.minX, x, accuracy: 0.05, "\(note) \(index)") }
                        }
                        start += count
                    }
                }
            }
        }
    }
    #endif

    func testKerningAndStylesReachTheClusters() {
        XCTAssertEqual(content("ab", kern: 2).breaker().rest(at: 0).metrics.width, 24)
        var struck = LoomClusterStyle(font: font)
        struck.strikethrough = true
        let text = LoomClusterText([.init("ab", style: LoomClusterStyle(font: font)), .init("", style: struck), .init("cd", style: struck)], shaper: shaper)
        var ranges: [NSRange] = []
        text.forEachStyle(in: NSRange(location: 1, length: 2)) { range, _ in ranges.append(range) }
        XCTAssertEqual(ranges, [NSRange(location: 1, length: 1), NSRange(location: 2, length: 1)])
        var effective = NSRange()
        XCTAssertEqual(text.style(at: 3, effectiveRange: &effective)?.strikethrough, true)
        XCTAssertEqual(effective, NSRange(location: 2, length: 2))
    }

    #if !(canImport(AppKit) && canImport(CoreText))
    func testPortableParagraphMatchesReferenceFontCapCentres() {
        let text = content("one two three")
        let paragraph = LoomParagraph(text, shaped: text)
        let defaultShape = paragraph.shape(width: 75)
        let reference = LoomFont(name: "Reference", size: 13, ascender: 16, descender: -4, capHeight: 14)
        var options = LoomParagraphOptions()
        options.baselineReferenceFont = reference
        let aligned = paragraph.shape(width: 75, options: options)
        XCTAssertEqual(defaultShape.lines.count, 2)
        XCTAssertEqual(aligned.lines.count, 2)
        XCTAssertEqual(defaultShape.lines.map(\.frame.minY), [13, 29])
        XCTAssertEqual(aligned.lines.map(\.frame.minY), [11, 27])
        XCTAssertEqual(aligned.lines.map(\.range), defaultShape.lines.map(\.range))
        XCTAssertEqual(aligned.size, defaultShape.size)
    }

    func testParagraphsWrapLimitAndDecorateWithoutCoreText() {
        var struck = LoomClusterStyle(font: font)
        struck.strikethrough = true
        let text = LoomClusterText([.init("one two ", style: LoomClusterStyle(font: font)), .init("three", style: struck)], shaper: shaper)
        let paragraph = LoomParagraph(text, shaped: text, hasDecorations: true)
        let shape = paragraph.shape(width: 75)
        XCTAssertEqual(shape.lines.map(\.range), [NSRange(location: 0, length: 8), NSRange(location: 8, length: 5)])
        XCTAssertEqual(shape.lines.map(\.frame.width), [70, 50])
        XCTAssertEqual(shape.size, CGSize(width: 70, height: 32))
        XCTAssertEqual(shape.decorations.map(\.frame), [CGRect(x: 0, y: 0, width: 50, height: 9)])
        var options = LoomParagraphOptions()
        options.lineLimit = 1
        let limited = paragraph.shape(width: 75, options: options)
        XCTAssertTrue(limited.truncated)
        XCTAssertEqual(limited.lines[0].line.glyphs.last?.isToken, true)
    }

    func testRulesCoverRightToLeftTextOnTheLastAllowedLine() {
        var struck = LoomClusterStyle(font: font, color: .black)
        struck.strikethrough = true
        var options = LoomParagraphOptions()
        options.lineLimit = 1
        func rules(_ runs: [LoomClusterText.Run], width: CGFloat) -> [CGRect] {
            let text = LoomClusterText(runs, shaper: shaper)
            return LoomParagraph(text, shaped: text, hasDecorations: true).shape(width: width, options: options).decorations.map(\.frame)
        }
        let plain = LoomClusterStyle(font: font, color: .black)
        XCTAssertEqual(rules([.init("שלום", style: struck)], width: 200), [CGRect(x: 0, y: 0, width: 40, height: 9)])
        XCTAssertEqual(rules([.init("שלום ", style: plain), .init("עולם", style: struck)], width: 200), [CGRect(x: 0, y: 0, width: 40, height: 9)])
        XCTAssertEqual(rules([.init("שלום עולם", style: struck)], width: 60), [CGRect(x: 0, y: 0, width: 50, height: 9)])
        XCTAssertEqual(rules([.init("one ", style: plain), .init("two three", style: struck)], width: 80), [CGRect(x: 40, y: 0, width: 40, height: 9)])
    }
    #endif

    func testTruncatedKeepsTheTokenInsideTheWidth() throws {
        let line = content("abcdefgh").breaker().rest(at: 0), token = content("…").breaker().rest(at: 0)
        XCTAssertTrue(line.truncated(to: 80, token: token) === line)
        let cut = try XCTUnwrap(line.truncated(to: 45, token: token))
        XCTAssertEqual(cut.metrics.width, 40)
        XCTAssertEqual(cut.glyphs.map(\.isToken), [false, false, false, true])
        XCTAssertEqual(cut.cut, 3 ..< 8)
        XCTAssertNil(line.truncated(to: 5, token: token))
    }
}
