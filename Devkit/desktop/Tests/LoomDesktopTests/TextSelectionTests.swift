@testable import LoomDesktop
import LoomCore
import LoomCompiler
import XCTest

final class TextSelectionTests: XCTestCase {
    private func piece(_ text: String, _ offset: Int, _ unit: TextSelection.Unit) -> String {
        String(decoding: Array(text.utf8)[TextSelection.span(text, offset, unit)], as: UTF8.self)
    }

    func testUnitsKeepWholeCharacters() {
        XCTAssertEqual(piece("Héllo wörld_1!", 2, .word), "Héllo")
        XCTAssertEqual(piece("Héllo wörld_1!", 8, .word), "wörld_1")
        XCTAssertEqual(piece("Héllo wörld_1!", 15, .word), "!")
        XCTAssertEqual(piece("a 👩‍👧 b", 5, .word), "👩‍👧")
        XCTAssertEqual(piece("one\ntwo three\nfour", 6, .paragraph), "two three")
        XCTAssertEqual(piece("one\ntwo", 0, .whole), "one\ntwo")
        XCTAssertEqual(TextSelection.span("é", 1, .character), 0..<0)
        for unit in [TextSelection.Unit.character, .word, .paragraph, .whole] { XCTAssertEqual(TextSelection.span("", 4, unit), 0..<0) }
    }

    func testADoubleClickSelectsTheWordUnderThePointerInBothDirections() throws {
        prepareDesktopText()
        let size = CGSize(width: 400, height: 100)
        func open(_ text: String) throws -> Screen {
            let screen = try Screen(document: LoomCompiler.compile("Text(\"\(text)\").selectable().frame(width: 400, height: 100)"), title: "", size: size, state: [:])
            screen.frame(size, scale: 1, time: 0)
            return screen
        }
        for words in [["one", "two", "three"], ["שלום", "עולם", "טוב"], ["שלום", "abc", "עולם"], ["one", "שלום", "two"]] {
            let screen = try open(words.joined(separator: " "))
            let placed = screen.type.placed(screen.runtime.root)
            var byte = 0
            for word in words {
                for letter in word {
                    let rect = try XCTUnwrap(placed.rects(byte..<byte + letter.utf8.count).first)
                    byte += letter.utf8.count
                    for part in [0.1, 0.4, 0.6, 0.9] {
                        let p = CGPoint(x: rect.minX + rect.width * part, y: rect.midY)
                        screen.down(p, button: 0, clicks: 2, modifiers: 0)
                        screen.up(p, button: 0, clicks: 2, modifiers: 0)
                        XCTAssertEqual(screen.selectedText, word, "\(letter) at \(part)")
                    }
                }
                byte += 1
            }
        }
        for (line, away) in [("one two", 40.0), ("שלום עולם", -40.0)] {
            let screen = try open(line + "\\nthree")
            let placed = screen.type.placed(screen.runtime.root), whole = try XCTUnwrap(placed.rects(0..<line.utf8.count).first)
            let start = CGPoint(x: away > 0 ? whole.minX + 4 : whole.maxX - 4, y: whole.midY), end = CGPoint(x: (away > 0 ? whole.maxX : whole.minX) + away, y: whole.midY)
            screen.down(start, button: 0, clicks: 2, modifiers: 0)
            screen.move(end, held: true)
            XCTAssertEqual(screen.selectedText, line)
            screen.up(end, button: 0, clicks: 2, modifiers: 0)
        }
    }

    private func shot(_ colors: String, active: Bool = true, dark: Bool = false) throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let theme = folder.appendingPathComponent("theme.json"), page = folder.appendingPathComponent("page.loom"), image = folder.appendingPathComponent("page.png")
        try Data("{\"Mine\": {\"isDark\": \(dark), \"fonts\": {}, \"colors\": {\(colors)}}}".utf8).write(to: theme)
        try Data("Text(\"one two three\").selectable().frame(width: 200, height: 40)".utf8).write(to: page)
        let options = try Options([page.path, "--theme", theme.path + ":Mine", "--size", "200x40", "--scale", "1", "--select", "10,20,10,20,2", "--shot", image.path])
        let screen = try Screen(options)
        if !active { screen.painter.glass.keyWindow = { false } }
        XCTAssertTrue(try Desktop.run(screen, options))
        XCTAssertEqual(screen.selectedText, "one")
        return try Data(contentsOf: image)
    }

    func testTheSelectionTakesTheColourOfTheThemeAndTurnsGreyInAnInactiveWindow() throws {
        let accent = "\"accent\": \"#0000ff\""
        for dark in [false, true] {
            XCTAssertEqual(try shot(accent, dark: dark), try shot(accent + ", \"selection\": \"#0000ff4d\"", dark: dark))
            XCTAssertEqual(try shot(accent + ", \"selection\": \"#ff0000\"", dark: dark), try shot("\"accent\": \"#00ff00\", \"selection\": \"#ff0000\"", dark: dark))
            for colors in [accent, accent + ", \"selection\": \"#ff0000\""] {
                XCTAssertEqual(try shot(colors, active: false, dark: dark), try shot("\"selection\": \"#aaaaaa\"", dark: dark))
            }
        }
    }

    func testSelectionShapeSegmentsCoverAllLineLayouts() {
        let single = LoomSelectionShapeModel.segments([CGRect(x: 10, y: 10, width: 80, height: 20)], radius: 5)
        XCTAssertEqual(single.filter { if case .arc = $0 { return true }; return false }.count, 4)

        let multi = LoomSelectionShapeModel.segments([
            CGRect(x: 10, y: 10, width: 120, height: 20),
            CGRect(x: 10, y: 34, width: 60, height: 20),
        ], radius: 5)
        XCTAssertEqual(multi.filter { if case .close = $0 { return true }; return false }.count, 1)
        XCTAssertEqual(multi.filter { if case .arc = $0 { return true }; return false }.count, 6)

        let apart = LoomSelectionShapeModel.segments([
            CGRect(x: 10, y: 10, width: 80, height: 20),
            CGRect(x: 10, y: 60, width: 80, height: 20),
        ], radius: 5)
        XCTAssertEqual(apart.filter { if case .close = $0 { return true }; return false }.count, 2)

        let rtl = LoomSelectionShapeModel.segments([
            CGRect(x: 40, y: 10, width: 100, height: 20),
            CGRect(x: 80, y: 34, width: 60, height: 20),
        ], radius: 5)
        XCTAssertEqual(rtl.filter { if case .close = $0 { return true }; return false }.count, 1)
    }

    func testMultiLineSelectedTextFillsOneRoundedShapeAcrossLineGap() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let theme = folder.appendingPathComponent("theme.json"), page = folder.appendingPathComponent("page.loom"), image = folder.appendingPathComponent("page.png")
        try Data(##"{"Mine": {"isDark": false, "fonts": {}, "colors": {"text": "#000000", "selection": "#ff0000"}}}"##.utf8).write(to: theme)
        try Data(##"Text("First line of text\nSecond").fontSize(20).lineHeight(1.6).selectable().frame(width: 240, height: 80).background("#ffffff")"##.utf8).write(to: page)
        let options = try Options([page.path, "--theme", theme.path + ":Mine", "--size", "240x80", "--scale", "1", "--select", "4,16,100,60,1", "--shot", image.path])
        let screen = try Screen(options)
        XCTAssertTrue(try Desktop.run(screen, options))
        let rects = screen.type.placed(screen.runtime.root).rects(try XCTUnwrap(screen.painter.selection).range)
        guard rects.count == 2 else { return XCTFail("expected 2 selection rects, got \(rects.count): \(rects), text=\(screen.selectedText ?? "nil")") }
        XCTAssertGreaterThan(rects[1].minY - rects[0].maxY, 2)
        let decoded = try XCTUnwrap(TestPNG.decode(try Data(contentsOf: image)))
        let gapY = Int(((rects[0].maxY + rects[1].minY) / 2).rounded())
        let gapX = Int((rects[0].minX + 10).rounded())
        let gap = decoded.rgb(gapX, gapY)
        XCTAssertGreaterThan(gap.r, 200)
        XCTAssertLessThan(gap.g, 40)
        XCTAssertLessThan(gap.b, 40)
        let drawn = try XCTUnwrap(screen.type.placed(screen.runtime.root).selectionRects(try XCTUnwrap(screen.painter.selection).range).first)
        let corner = decoded.rgb(Int(drawn.minX.rounded(.down)), Int(drawn.minY.rounded(.down)))
        XCTAssertGreaterThan(corner.g, 200)
        XCTAssertGreaterThan(corner.b, 200)
    }

    func testASelectedBlankLineJoinsTheLinesAroundIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let theme = folder.appendingPathComponent("theme.json"), page = folder.appendingPathComponent("page.loom"), image = folder.appendingPathComponent("page.png")
        try Data(##"{"Mine": {"isDark": false, "fonts": {}, "colors": {"selection": "#ff0000"}}}"##.utf8).write(to: theme)
        try Data(##"Text("some words here\n\nand more").font(size: 16).selectable().frame(width: 240, height: 80).background("#ffffff")"##.utf8).write(to: page)
        let options = try Options([page.path, "--theme", theme.path + ":Mine", "--size", "240x80", "--scale", "1", "--select", "1,10,200,70,1", "--shot", image.path])
        let screen = try Screen(options)
        XCTAssertTrue(try Desktop.run(screen, options))
        XCTAssertEqual(screen.selectedText, "some words here\n\nand more")
        let rects = screen.type.placed(screen.runtime.root).rects(0..<25), first = try XCTUnwrap(rects.first), last = try XCTUnwrap(rects.last)
        let band = try XCTUnwrap(TestPNG.decode(try Data(contentsOf: image))).rgb(Int(first.minX.rounded()), Int((first.maxY + last.minY) / 2))
        XCTAssertEqual([band.r, band.g, band.b], [255, 0, 0])
    }

    #if os(Linux)
    func testASelectionIsAsHighAsInLoomUI() throws {
        prepareDesktopText()
        let type = try Typesetter(palette: Palette(file: nil, name: "Day"), images: Images(icons: nil, media: nil))
        for (size, lineHeight, top, height) in [(13, nil, -14.08, 20), (14, nil, -15.84, 22), (16, nil, -17.6, 25), (28, nil, -31.68, 44), (14, 30, -26.4, 34)] as [(Double, Double?, CGFloat, CGFloat)] {
            let spans = [Span(text: "some words here\n\nand more", face: Face(family: "IBM Plex Sans", size: size, weight: 400))]
            let placed = Typesetter.Placed(content: Typesetter.Content(spans: spans, marks: [], lineHeight: lineHeight), block: type.block(Typesetter.Key(spans: spans, width: 400, lineHeight: lineHeight)), align: .start, width: 400, origin: .zero)
            let rects = placed.selectionRects(0..<25)
            XCTAssertEqual(rects.count, 3)
            for (rect, baseline) in zip(rects, placed.block.baselines) {
                XCTAssertEqual(rect.minY - placed.origin.y - CGFloat(baseline), top, accuracy: 0.001, "\(size)")
                XCTAssertEqual(rect.height, height, "\(size)")
            }
            XCTAssertEqual(rects.map(\.minX), [0, 0, 0])
            XCTAssertEqual(rects[1].width, 0)
        }
    }
    #endif
}
