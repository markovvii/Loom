import LoomCore
import XCTest

final class ShaderInstanceSpecTests: XCTestCase {
    func testParsesDefaultsAndClampsNumericAndArgumentBounds() throws {
        let defaults = try XCTUnwrap(LoomShaderInstanceSpec(.record([:])))
        XCTAssertEqual(defaults.values, LoomShaderInstanceSpec.defaults)
        XCTAssertEqual(defaults.cell, 0)
        XCTAssertNil(defaults.glyph)
        XCTAssertNil(defaults.key)

        let clamped = try XCTUnwrap(LoomShaderInstanceSpec(.record([
            "x": .double(5_000_000),
            "y": .double(-5_000_000),
            "opacity": .double(2.5),
            "args": .list([.double(20_000_000), .double(-20_000_000), .double(3)]),
            "cell": .double(70_000),
            "glyph": .string("A"),
            "key": .string("star"),
        ])))
        XCTAssertEqual(clamped.values[0], LoomShaderInstanceSpec.limit)
        XCTAssertEqual(clamped.values[1], -LoomShaderInstanceSpec.limit)
        XCTAssertEqual(clamped.values[6], 1.0)
        XCTAssertEqual(clamped.values[7], LoomShaderInstanceSpec.argumentLimit)
        XCTAssertEqual(clamped.values[8], -LoomShaderInstanceSpec.argumentLimit)
        XCTAssertEqual(clamped.values[9], 3.0)
        XCTAssertEqual(clamped.values[10], 0.0)
        XCTAssertEqual(clamped.cell, 65535)
        XCTAssertEqual(clamped.glyph, "A")
        XCTAssertEqual(clamped.key, "star")
    }

    func testTrailKeepsAtlasCellsAndCountsCopiesAgainstTheLimit() throws {
        let input = Value.list([.record([
            "glyph": .string("$"), "cell": .int(3), "x": .int(8), "opacity": .double(0.5),
            "args": .list([.int(8), .int(64), .int(1)]),
            "trail": .record(["move": .list([.double(1.5), .int(0)])])
        ])])
        XCTAssertNil(LoomShaderInstanceSpec.list(input, limit: 2))
        let copies = try XCTUnwrap(LoomShaderInstanceSpec.list(input, limit: 3))
        XCTAssertEqual(copies.map { $0.values[0] }, [6.5, 7.25, 8])
        XCTAssertTrue(copies.allSatisfy { $0.glyph == "$" && $0.cell == 3 })
        XCTAssertEqual(copies.reduce(Float(0)) { $0 + $1.values[6] }, 0.5, accuracy: 0.00001)
    }

    func testSpringHandlesIncompleteValuesAndInvalidFrameTimes() throws {
        let motion = LoomInstanceMotion()
        let start = [LoomShaderInstanceSpec(values: [])]
        let end = [try XCTUnwrap(LoomShaderInstanceSpec(.record(["x": .int(24)])))]
        motion.retarget(old: [], new: start, curve: nil)
        motion.retarget(old: start, new: end, curve: .spring(response: 0.3, bounce: 0.2))
        motion.step(.nan)
        motion.step(.infinity)
        motion.step(-1)
        XCTAssertEqual(motion.shown, [LoomShaderInstanceSpec.defaults])
        motion.step(.greatestFiniteMagnitude)
        XCTAssertEqual(motion.shown, [end[0].values])
        XCTAssertFalse(motion.isMoving)
    }

    func testRejectsInvalidInputs() {
        XCTAssertNil(LoomShaderInstanceSpec(.int(1)))
        XCTAssertNil(LoomShaderInstanceSpec(.record(["x": .double(.nan)])))
        XCTAssertNil(LoomShaderInstanceSpec(.record(["args": .list([.int(1), .int(2), .int(3), .int(4), .int(5)])])))
        XCTAssertNil(LoomShaderInstanceSpec(.record(["cell": .double(.infinity)])))
        XCTAssertNil(LoomShaderInstanceSpec(.record(["glyph": .string(String(repeating: "a", count: 33))])))
        XCTAssertNil(LoomShaderInstanceSpec(.record(["glyph": .int(42)])))
    }
}
