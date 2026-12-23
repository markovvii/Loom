import LoomCore
import XCTest
@testable import LoomDesktop

final class StrokeOutlineTests: XCTestCase {
    private var random = SystemRandomNumberGenerator()

    private func number(_ range: ClosedRange<Double>) -> Double { .random(in: range, using: &random) }

    private func drawing(_ paths: Int) -> VectorContent {
        var content = VectorContent(), verbs: [VectorVerb] = []
        for _ in 0..<paths {
            var node = VectorNode()
            node.verbStart = Int32(content.verbs.count)
            node.pointStart = Int32(content.points.count)
            let whole = Bool.random(using: &random)
            if verbs.isEmpty || Bool.random(using: &random) {
                verbs = [.move] + (0..<Int.random(in: 0...7, using: &random)).map { _ in VectorVerb(rawValue: .random(in: 0...4, using: &random))! }
            }
            for verb in verbs {
                content.verbs.append(verb.rawValue)
                for _ in 0..<verb.pointCount * 2 {
                    content.points.append(whole ? Float(Int.random(in: -2...2, using: &random)) : Float(number(-100...100)))
                }
            }
            node.verbCount = Int32(verbs.count)
            content.nodes.append(node)
        }
        return content
    }

    private func commands(_ content: VectorContent, _ node: VectorNode, _ trim: StrokeTrim, _ dash: StrokeDash?, _ outlines: StrokeOutlines) -> [String] {
        var list: [String] = []
        let complete = content.steps(node, stroke: trim, dash: dash, outlines: outlines) { verb, points in
            list.append("\(verb) \(points.map { "\($0.x) \($0.y)" })")
        }
        return list + ["\(complete)"]
    }

    func testAKnownOutlineIsCutLikeANewOne() {
        let known = StrokeOutlines()
        for _ in 0..<60 {
            let content = drawing(4)
            for _ in 0..<200 {
                let node = content.nodes.randomElement(using: &random)!
                let trim = StrokeTrim(start: number(-0.2...0.9), end: number(0.1...1.2))
                let dash = Bool.random(using: &random) ? StrokeDash([number(5...60), number(5...60)], phase: number(-50...50), scale: 1) : nil
                XCTAssertEqual(commands(content, node, trim, dash, known), commands(content, node, trim, dash, StrokeOutlines()), "\(content.verbs) \(content.points)")
            }
        }
    }

    func testARingIsCutAtEveryShareOfItsLength() throws {
        let outlines = StrokeOutlines()
        let content = try XCTUnwrap(Images.compilePath("M30 1C46.01626 1 59 13.98374 59 30C59 46.01626 46.01626 59 30 59C13.98374 59 1 46.01626 1 30C1 13.98374 13.98374 1 30 1")?.content)
        let node = try XCTUnwrap(content.nodes.first { $0.verbCount > 0 })
        for step in 1...63 {
            let end = Double(step) / 64, trim = StrokeTrim(start: end / 3, end: end)
            var ends: [(x: Double, y: Double)] = []
            XCTAssertTrue(content.steps(node, stroke: trim, outlines: outlines) { ends.append($1[$1.count - 1]) })
            for (share, point) in [(trim.start, ends.first), (trim.end, ends.last)] {
                XCTAssertEqual(try XCTUnwrap(point).x, 30 + 29 * sin(share * 2 * .pi), accuracy: 0.02, "\(share)")
                XCTAssertEqual(try XCTUnwrap(point).y, 30 - 29 * cos(share * 2 * .pi), accuracy: 0.02, "\(share)")
            }
        }
    }

    func testSimilarPathsKeepTheirOwnOutlines() throws {
        let known = StrokeOutlines(), half = StrokeTrim(start: 0, end: 0.5)
        let paths = ["M0 0L60 0L60 60L0 60", "M0 0C60 0 60 60 0 60", "M0 0C60 0 60 60 0 61", "M0 1C60 0 60 60 0 60"]
        for data in paths + paths {
            let drawn = try XCTUnwrap(Images.compilePath(data)?.content)
            var content = VectorContent(), node = VectorNode()
            content.verbs = [VectorVerb.move.rawValue, VectorVerb.line.rawValue] + drawn.verbs
            content.points = [1, 2, 3, 4] + drawn.points
            (node.verbStart, node.verbCount, node.pointStart) = (2, Int32(drawn.verbs.count), 4)
            XCTAssertEqual(commands(content, node, half, nil, known), commands(content, node, half, nil, StrokeOutlines()), data)
        }
        XCTAssertEqual(known.count, paths.count)
    }

    func testChangingPathsDoNotPileUp() {
        let outlines = StrokeOutlines(), half = StrokeTrim(start: 0, end: 0.5)
        func trace(lines: Int, _ step: Int) {
            var content = VectorContent(), node = VectorNode()
            content.verbs = [VectorVerb.move.rawValue] + Array(repeating: VectorVerb.line.rawValue, count: lines)
            content.points = (0..<lines * 2 + 2).map { Float($0 * step) }
            node.verbCount = Int32(content.verbs.count)
            _ = commands(content, node, half, nil, outlines)
        }
        for step in 1...2_000 {
            trace(lines: 9, step)
            XCTAssertEqual(outlines.count, (step - 1) % (StrokeOutlines.capacity / 10) + 1)
        }
        let count = outlines.count
        trace(lines: 9, 2_000)
        trace(lines: StrokeOutlines.capacity, 1)
        XCTAssertEqual(outlines.count, count)
    }
}
