import AppKit
import Metal
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class ShaderScatterTests: XCTestCase {
    private func bytes(_ image: CGImage) -> [UInt8] {
        let w = image.width, h = image.height
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &out, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return out
    }

    private func image(width: Int, height: Int, _ color: (Int, Int) -> CGColor) throws -> CGImage {
        let ctx = try XCTUnwrap(LoomShaderState.context(width, height))
        for y in 0..<height {
            for x in 0..<width {
                ctx.setFillColor(color(x, y))
                ctx.fill(CGRect(x: x, y: height - 1 - y, width: 1, height: 1))
            }
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    private let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    private let clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)

    private func scatter(_ source: CGImage, _ args: [Value], time: Double) throws -> [UInt8] {
        let size = CGSize(width: source.width, height: source.height)
        return bytes(try XCTUnwrap(LoomShaders.renderImage("scatter", content: source, size: size, scale: 1, args: args, time: time)))
    }

    private func alpha(_ pixels: [UInt8], width: Int, _ x: Int, _ y: Int) -> UInt8 { pixels[(y * width + x) * 4 + 3] }

    func testTheGridKeepsTheBlockUntilTheLimitAndThenGrowsIt() {
        XCTAssertEqual(LoomScatterGrid(width: 1400, height: 900, block: 2, limit: 480_000), LoomScatterGrid(width: 1400, height: 900, block: 2, limit: 1_000_000))
        let grid = LoomScatterGrid(width: 1400, height: 900, block: 2, limit: 480_000)
        XCTAssertEqual(grid?.columns, 700)
        XCTAssertEqual(grid?.rows, 450)
        let big = LoomScatterGrid(width: 2560, height: 1440, block: 2, limit: 480_000)
        XCTAssertEqual(big?.block, 3)
        XCTAssertLessThanOrEqual(big?.count ?? .max, 480_000)
        XCTAssertNil(LoomScatterGrid(width: 0, height: 10, block: 2, limit: 10))
        XCTAssertEqual(LoomScatterGrid(width: 10, height: 10, block: .nan, limit: 100)?.block, 2)
        XCTAssertTrue(LoomShaderCode.curated.contains("scatter"))
        XCTAssertNoThrow(try LoomCompiler.compile(#"Rect().fill("red").layerEffect("scatter", [2], [0.4, 0.1, 0.1], [-1, 0], [60, 0.4], [0, -40, 0.8, 4], [0.3, 0.6], animated: true)"#, trust: .user))
    }

    func testBlocksStayInPlaceUntilTheFrontReachesThem() throws {
        guard LoomShaders.isAvailable else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let source = try image(width: 32, height: 32) { x, _ in x < 16 ? self.red : self.blue }
        let args: [Value] = [.list([.int(4)]), .list([.int(1)]), .list([.int(1), .int(0)]), .null, .null, .list([.double(0.1), .double(0.1)])]
        XCTAssertEqual(try scatter(source, args, time: 0), bytes(source))
        let early = try scatter(source, args, time: 0.3)
        XCTAssertEqual(alpha(early, width: 32, 1, 16), 0, "the left edge has left")
        XCTAssertEqual(Array(early[(16 * 32 + 30) * 4 ..< (16 * 32 + 30) * 4 + 4]), [0, 0, 255, 255], "the right edge waits")
        XCTAssertTrue(try scatter(source, args, time: 2).allSatisfy { $0 == 0 }, "every block is gone after its life")
    }

    func testBlocksFlyWithTheWindAndFade() throws {
        guard LoomShaders.isAvailable else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let source = try image(width: 32, height: 32) { x, y in (12..<16).contains(x) && (16..<20).contains(y) ? self.red : self.clear }
        let args: [Value] = [.list([.int(4)]), .null, .list([.int(1)]), .null, .list([.int(0), .int(-40)]), .list([.int(1), .int(1), .double(0.2)])]
        let shown = try scatter(source, args, time: 0.5)
        let ink = (0..<(32 * 32)).filter { shown[$0 * 4 + 3] > 0 }
        XCTAssertFalse(ink.isEmpty)
        XCTAssertTrue(ink.allSatisfy { (11..<15).contains($0 / 32) && shown[$0 * 4 + 3] < 255 }, "\(ink)")
    }

    func testARadialFrontLeavesTheCentreFirst() throws {
        guard LoomShaders.isAvailable else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let source = try image(width: 32, height: 32) { _, _ in self.red }
        let args: [Value] = [.list([.int(4)]), .list([.int(1)]), .list([.int(16), .int(16), .int(1)]), .null, .null, .list([.double(0.1), .double(0.1)])]
        let shown = try scatter(source, args, time: 0.3)
        XCTAssertEqual(alpha(shown, width: 32, 16, 16), 0)
        XCTAssertEqual(alpha(shown, width: 32, 0, 0), 255)
    }

    func testTransparentContentDrawsNoBlocks() throws {
        guard LoomShaders.isAvailable else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let source = try image(width: 16, height: 16) { _, _ in self.clear }
        XCTAssertTrue(try scatter(source, [.list([.int(1)]), .null, .null, .list([.int(80)])], time: 0.2).allSatisfy { $0 == 0 })
    }

    #if DEBUG || LOOM_TEST_CLOCK
    @MainActor func testAnElementCountsTheShaderFramesItShows() throws {
        guard LoomShaders.isAvailable else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let document = try LoomCompiler.compile(##"Rect().fill("#FF0000").frame(width: 8, height: 4).layerEffect("scatter", [2], [0.5], animated: true).id("target")"##, trust: .app)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 8, height: 4), trust: .app, rendersInitially: false)
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: view, framesPerSecond: 60))
        clock.advance()
        let target = try XCTUnwrap(view.element(id: "target"))
        let before = target.shownShaderFrames
        for _ in 0..<4 {
            clock.advance()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertGreaterThan(target.shownShaderFrames, before)
    }
    #endif
}
