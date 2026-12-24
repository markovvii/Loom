import XCTest
@testable import LoomCore

final class GlassTabInkTests: XCTestCase {
    private func check(_ matrix: [Double], _ rows: [[Double]], file: StaticString = #filePath, line: UInt = #line) {
        for (row, expected) in rows.enumerated() {
            for (column, value) in zip([0, 1, 2, 4], expected) { XCTAssertEqual(matrix[row * 5 + column], value, accuracy: 1e-4, "\(row) \(column)", file: file, line: line) }
        }
    }

    func testSelectedInkFollowsTheAccentAsOniOS() {
        let blue = [36, 129, 204].map { Double($0) / 255 }
        check(GlassTabInk.selected(blue, dark: false), [[0.2067, 0.0682, 0.0276, -0.1613], [0.1564, 0.1782, 0.0364, 0.1349], [0.1869, 0.1075, 0.1318, 0.3738]])
        check(GlassTabInk.selected(blue, dark: true), [[0.1517, 0.2274, 0.3597, 0.1412], [0.0635, 0.3157, 0.3597, 0.5059], [0.0635, 0.2274, 0.4479, 0.8]])
        check(GlassTabInk.selected([1, 0, 0], dark: false), [[0, 0.15, 0.15, 0.7], [0, 0.075, 0.075, -0.15], [0, 0.075, 0.075, -0.15]])
        check(GlassTabInk.selected([1, 0, 0], dark: true), [[0.5, 0, 0, 1], [0.5, 0, 0, 0], [0.5, 0, 0, 0]])
    }

    func testGreyAccentsUseTheNeutralInk() {
        XCTAssertEqual(GlassTabInk.selected([0, 0, 0], dark: false), GlassTabInk.neutral(dark: false))
        XCTAssertEqual(GlassTabInk.selected([1, 1, 1], dark: true), GlassTabInk.neutral(dark: true))
        check(GlassTabInk.neutral(dark: false), [[0.3125, 0, 0, -0.25], [0, 0.3125, 0, -0.25], [0, 0, 0.3125, -0.25]])
        check(GlassTabInk.neutral(dark: true), [[0.3125, 0, 0, 0.9375]])
    }

    func testInkStartsAsTheIconsOwnColor() {
        let ink = GlassTabInk.neutral(dark: false)
        check(GlassTabInk.blend(ink, from: [0.2, 0.4, 0.6], by: 0), [[0, 0, 0, 0.2], [0, 0, 0, 0.4], [0, 0, 0, 0.6]])
        XCTAssertEqual(GlassTabInk.blend(ink, from: [0.2, 0.4, 0.6], by: 1), ink)
        check(GlassTabInk.blend(ink, from: [0.2, 0.4, 0.6], by: 0.5), [[0.15625, 0, 0, -0.025]])
    }

    func testOverlappingTabsMatchTheiOSBar() {
        let layout = LoomTabGroupLayout(size: CGSize(width: 360, height: 62), count: 5, scale: 4, overlap: 8.25)
        XCTAssertEqual(layout.itemFrames.map(\.midX), [42.5, 111.25, 180, 248.75, 317.5])
        XCTAssertEqual(layout.itemFrames.map(\.width), [77, 77, 77, 77, 77])
    }
}
