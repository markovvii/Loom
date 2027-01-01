import Foundation
import XCTest
import LoomCore
@testable import LoomUI

final class TextAtlasPlanTests: XCTestCase {
    private struct Run: LoomClusteredRun {
        let characterRange: NSRange
        let stringIndices: [Int]

        init(_ location: Int, _ indices: [Int]) {
            characterRange = NSRange(location: location, length: indices.count)
            stringIndices = indices
        }
    }

    private let runs = [[Run(0, [0, 1]), Run(2, [2, 3])], [Run(4, [4, 5])]]

    private func plan(range: NSRange? = nil, limit: Int = 100, side: Int = 4096, smooth: Bool = false,
                      ink: CGRect = CGRect(x: 1, y: -2, width: 5, height: 10)) -> LoomTextAtlasPlan<Run>? {
        LoomTextAtlasPlan(lines: [NSRange(location: 0, length: 4), NSRange(location: 4, length: 2)],
                          origins: [CGPoint(x: 0, y: 12), CGPoint(x: 3, y: 32)], text: "abcdef", range: range, at: CGPoint(x: 10, y: 20),
                          scale: 2, smooth: smooth, limit: limit, side: side,
                          runs: { self.runs[$0] }, style: { $0.characterRange.location }, bounds: { _, _ in ink })
    }

    func testARangeKeepsOnlyItsOwnClusters() throws {
        let part = try XCTUnwrap(plan(range: NSRange(location: 3, length: 2)))
        XCTAssertEqual(part.glyphs.map(\.unit), [3, 4])
        XCTAssertEqual(part.glyphs.map(\.line), [0, 1])
        XCTAssertEqual(part.glyphs.map(\.style), [2, 4])
        XCTAssertEqual(part.clusters.map(\.glyphs), [1 ..< 2, 0 ..< 1])
    }

    func testGlyphFramesHoldTheInkFromTheLineBaselineAndTheSheetCellsMatchThem() throws {
        let all = try XCTUnwrap(plan())
        XCTAssertEqual(all.glyphs.count, 6)
        XCTAssertEqual(all.cells.count, all.glyphs.count)
        XCTAssertEqual([all.glyphs[0].x, all.glyphs[0].y], [11, 24])
        let first = all.cells[0]
        XCTAssertEqual([first.x, first.y, first.width, first.height], [10, 23, 7, 12])
        XCTAssertEqual([all.glyphs[4].x, all.glyphs[4].y], [14, 44])
        for (cluster, cell) in zip(all.clusters, all.cells) {
            XCTAssertEqual(cell.part_x * Double(all.width), Double(cluster.clip.minX), accuracy: 0.001)
            XCTAssertEqual((cell.part_y + cell.part_height) * Double(all.height), Double(cluster.clip.maxY), accuracy: 0.001)
            XCTAssertEqual(Double(cluster.shift.x) + cell.x * 2, Double(cluster.clip.minX))
            XCTAssertEqual(Double(cluster.shift.y) + cell.y * 2, Double(cluster.clip.minY))
        }
        let smooth = try XCTUnwrap(plan(smooth: true)).cells[0]
        XCTAssertEqual([smooth.x, smooth.y, smooth.width, smooth.height], [9.5, 22.5, 8, 13])
    }

    func testComposedGlyphsKeepUTF16OffsetsAndTheirUnroundedInk() throws {
        let run = Run(0, [0, 1, 2, 3, 4])
        let plan = try XCTUnwrap(LoomTextAtlasPlan<Run>(lines: [run.characterRange], origins: [CGPoint(x: 0, y: 10)],
                                                        text: "a\u{301}𝟠b", range: nil, at: .zero, scale: 1.5, smooth: false, limit: 3, side: 128,
                                                        runs: { _ in [run] }, style: { _ in -77 },
                                                        bounds: { _, _ in CGRect(x: 0.25, y: -4, width: 3, height: 7) }))
        XCTAssertEqual(plan.glyphs.map(\.unit), [0, 2, 4])
        XCTAssertEqual(plan.clusters.map(\.glyphs), [0..<2, 2..<4, 4..<5])
        XCTAssertEqual(plan.glyphs.map(\.style), [-77, -77, -77])
        XCTAssertEqual(plan.glyphs[0].x, 0.25)
        XCTAssertEqual(plan.cells[0].x, -2.0 / 1.5)
        XCTAssertEqual(plan.cells.map(\.width), plan.glyphs.map(\.width))
        XCTAssertEqual(plan.cells.map(\.height), plan.glyphs.map(\.height))
    }

    func testTooManyClustersOrTooLargeASheetFailButNoInkIsEmpty() {
        XCTAssertNotNil(plan(limit: 6))
        XCTAssertNil(plan(limit: 5))
        XCTAssertNil(plan(side: 20))
        XCTAssertEqual(plan(ink: .null)?.clusters.count, 0)
        XCTAssertEqual(plan(ink: CGRect(x: 0, y: 0, width: 0, height: 4))?.clusters.count, 0)
    }
}
