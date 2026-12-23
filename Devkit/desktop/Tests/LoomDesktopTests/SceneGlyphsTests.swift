@testable import LoomDesktop
import XCTest

final class SceneGlyphsTests: XCTestCase {
    func testSpaceIsBlankAndInvalidCellsNeverReachTheFont() {
        XCTAssertEqual(SceneGlyphs.mask(" ", 6, 10, false), Array(repeating: 0, count: 60))
        for text in ["", "ab", "\0", "\n", "\u{0378}", "\u{200D}", "e\u{301}", "😀"] {
            XCTAssertNil(SceneGlyphs.mask(text, 12, 20, false), text)
        }
        for (width, height) in [(1, 10), (6, -1), (257, 12), (12, 257), (Int.max, Int.max)] {
            XCTAssertNil(SceneGlyphs.mask(" ", width, height, false))
        }
    }

    func testMonospaceGlyphsKeepTheirBaselineAndFitTheCell() throws {
        prepareDesktopText()
        let dot = try XCTUnwrap(SceneGlyphs.mask(".", 18, 30, false))
        let dash = try XCTUnwrap(SceneGlyphs.mask("-", 18, 30, false))
        XCTAssertEqual(dot.count, 18 * 30)
        XCTAssertEqual(dash.count, dot.count)
        let dotRow = try XCTUnwrap(dot.firstIndex { $0 > 0 }) / 18
        let dashRow = try XCTUnwrap(dash.firstIndex { $0 > 0 }) / 18
        XCTAssertGreaterThan(dotRow, dashRow)
        for (text, width, height, bold) in [("#", 6, 10, false), ("≈", 12, 20, true), ("M", 8, 32, true)] {
            let mask = try XCTUnwrap(SceneGlyphs.mask(text, width, height, bold), text)
            XCTAssertEqual(mask.count, width * height)
            XCTAssertTrue(mask.contains { $0 != 0 }, text)
        }
    }
}
