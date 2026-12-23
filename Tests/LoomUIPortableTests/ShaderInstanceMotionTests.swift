import XCTest
@testable import LoomCore
@testable import LoomUI

final class ShaderInstanceMotionTests: XCTestCase {
    func testShaderInstanceParsingClampsPortableValues() throws {
        let packed = 33.0 * 65536 + 153 * 256 + 73
        let instance = try XCTUnwrap(LoomShaderInstance(.record(["x": .double(2_000_000), "args": .list([.double(packed), .double(-20_000_000), .double(0.5)])])))
        XCTAssertEqual(instance.values[0], 1_000_000)
        XCTAssertEqual(instance.values[7], Float(packed))
        XCTAssertEqual(instance.values[8], -16_777_216)
        XCTAssertEqual(instance.values[9], 0.5)
        XCTAssertNil(LoomShaderInstance(.record(["x": .double(.nan)])))
    }

    func testTrailsAreExpandedAndBoundedWithoutAHost() {
        let record = LoomRecord(["args": .list([.int(1), .int(2), .int(1), .int(0)]),
                                "trail": .record(["move": .list([.int(200), .int(0)]), "frame": .double(1.0 / 120)])])
        let one = LoomShaderInstance.list(.list([.record(record)]), limit: 100)
        XCTAssertEqual(one?.count, LoomShaderTrail.maxCopies)
        XCTAssertNil(LoomShaderInstance.list(.list(Array(repeating: .record(record), count: 6)), limit: 100))
        XCTAssertNil(LoomShaderInstance.list(.list([.record(["trail": .record([:])])]), limit: 100))
        var still = record
        still["trail"] = .record([:])
        XCTAssertEqual(LoomShaderInstance.list(.list([.record(still)]), limit: 100)?.count, 1)
    }

    func testKeyedSpringsAreReaimedWithoutJumps() {
        let curve = LoomCurve.spring(response: 0.3, bounce: 0.2)
        let motion = LoomInstanceMotion()
        let first = [LoomShaderInstance(values: [0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0], key: "a"), LoomShaderInstance(values: [50, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0], key: "b")]
        motion.retarget(old: [], new: first, curve: curve)
        XCTAssertFalse(motion.isMoving)
        var changed = first
        changed[0].values[0] = 100
        motion.retarget(old: first, new: changed, curve: curve)
        XCTAssertTrue(motion.isMoving)
        for _ in 0..<6 { motion.step(1 / 60) }
        let middle = motion.shown[0][0]
        XCTAssertGreaterThan(middle, 5)
        XCTAssertLessThan(middle, 100)
        XCTAssertEqual(motion.shown[1][0], 50)
        let reordered = [LoomShaderInstance(values: [40, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0], key: "b"), LoomShaderInstance(values: [20, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0], key: "a")]
        motion.retarget(old: changed, new: reordered, curve: curve)
        XCTAssertEqual(motion.shown[1][0], middle)
        XCTAssertEqual(motion.shown[0][0], 50)
        for _ in 0..<240 { motion.step(1 / 60) }
        XCTAssertFalse(motion.isMoving)
        XCTAssertEqual(motion.shown[1][0], 20)
        XCTAssertEqual(motion.shown[0][0], 40)
    }
}
