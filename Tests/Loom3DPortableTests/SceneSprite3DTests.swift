@testable import Loom3D
import XCTest

final class SceneSprite3DTests: XCTestCase {
    private let single = F4(0, 1, 1, 0)
    private let white = F4(repeating: 1)
    private let center = SIMD2<Float>(repeating: 0.5)

    private func check(_ actual: F4, _ expected: F4, file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<4 { XCTAssertEqual(actual[i], expected[i], accuracy: 1e-5, file: file, line: line) }
    }

    private func sheet() throws -> SceneSprite3D {
        try XCTUnwrap(SceneSprite3D(width: 2, height: 2, bgra: [
            0, 0, 255, 255, 0, 255, 0, 255,
            255, 0, 0, 255, 255, 255, 255, 255
        ]))
    }

    func testSizeLimitsBeforeAllocationAndExactByteCount() {
        XCTAssertTrue(SceneSprite3D.accepts(width: 2048, height: 64))
        XCTAssertTrue(SceneSprite3D.accepts(width: 1024, height: 1024))
        XCTAssertFalse(SceneSprite3D.accepts(width: 2048, height: 513))
        XCTAssertFalse(SceneSprite3D.accepts(width: 1, height: 2049))
        for n in [Int.min, -1, 0, Int.max] {
            XCTAssertFalse(SceneSprite3D.accepts(width: n, height: n))
            XCTAssertNil(SceneSprite3D(width: 1, height: n, bgra: []))
        }
        XCTAssertNil(SceneSprite3D(width: 1, height: 1, bgra: [0, 0, 0]))
        XCTAssertNil(SceneSprite3D(width: 1, height: 1, bgra: [0, 0, 0, 0, 0]))
    }

    func testBilinearBGRAAtTexelCentersAndClampedEdges() throws {
        let image = try sheet()
        check(image.sample(.zero, extra: single, color: white), F4(1, 0, 0, 1))
        check(image.sample(SIMD2(0.75, 0.25), extra: single, color: white), F4(0, 1, 0, 1))
        check(image.sample(SIMD2(-1, 2), extra: single, color: white), F4(0, 0, 1, 1))
        check(image.sample(SIMD2(0.375, 0.5), extra: single, color: white), F4(0.5, 0.25, 0.5, 1))
    }

    func testFrameBlendCrossesRowsAndWrapsToFirstCell() throws {
        let image = try sheet()
        check(image.sample(center, extra: F4(1.25, 2, 2, 0), color: white), F4(0, 0.75, 0.25, 1))
        check(image.sample(center, extra: F4(3.75, 2, 2, 0), color: white), F4(1, 0.25, 0.25, 1))
    }

    func testPremultipliedBlendBeforeLinearTintAndOpacity() throws {
        let image = try XCTUnwrap(SceneSprite3D(width: 2, height: 1, bgra: [128, 128, 128, 128, 0, 0, 0, 0]))
        let tint = F4(0.5, 0.25, 1, 0.5)
        let result = image.sample(center, extra: F4(0.5, 2, 1, 0), color: tint)
        check(result, F4(0.735357, 0.537099, 1, 1) * (32 / Float(255)))
        check(image.sample(center, extra: F4(1, 2, 1, 0), color: white), .zero)
        check(image.sample(center, extra: single, color: .zero), .zero)
    }

    func testTintDecodesUnpremultipliedSRGBBeforeScalingIntensity() throws {
        let image = try XCTUnwrap(SceneSprite3D(width: 1, height: 1, bgra: [64, 64, 64, 128]))
        let result = image.sample(center, extra: single, color: F4(0.01, 0.5, 2, 1))
        check(result, F4(0.0276541, 0.3607802, 0.6858361, 1) * (128 / Float(255)))
    }

    func testNearestMipRespectsBothDerivativesAndSheetBoundaries() throws {
        let image = try sheet()
        XCTAssertEqual(image.level(dx: SIMD2(0.6, 0), dy: .zero, extra: single), 0)
        XCTAssertEqual(image.level(dx: .zero, dy: SIMD2(0.6, 0.6), extra: single), 1)
        check(image.sample(.zero, extra: single, color: white, level: 1), F4(128, 128, 128, 255) / 255)
        let frames = F4(2, 2, 2, 0)
        XCTAssertEqual(image.level(dx: SIMD2(5, 0), dy: .zero, extra: frames), 0)
        check(image.sample(center, extra: frames, color: white, level: .max), F4(0, 0, 1, 1))
    }

    func testStrongMinificationKeepsOneMipTexelPerFrame() throws {
        let image = try XCTUnwrap(SceneSprite3D(width: 4, height: 1, bgra: [
            0, 0, 255, 255, 0, 0, 255, 255, 255, 0, 0, 255, 255, 0, 0, 255
        ]))
        let frames = F4(0, 2, 1, 0)
        let level = image.level(dx: SIMD2(10, 0), dy: .zero, extra: frames)
        XCTAssertEqual(level, 1)
        check(image.sample(center, extra: frames, color: white, level: level), F4(1, 0, 0, 1))
        check(image.sample(center, extra: F4(1, 2, 1, 0), color: white, level: level), F4(0, 0, 1, 1))
    }

    func testInvalidCoordinatesAndExtremeFootprintsAreSafe() throws {
        let image = try sheet()
        for f in [Float.nan, .infinity, -.infinity] {
            check(image.sample(SIMD2(f, 0), extra: single, color: white), .zero)
            check(image.sample(center, extra: F4(f, 1, 1, 0), color: white), .zero)
            check(image.sample(center, extra: F4(0, f, 1, 0), color: white), .zero)
            check(image.sample(center, extra: single, color: F4(f, 1, 1, 1)), .zero)
            XCTAssertEqual(image.level(dx: SIMD2(f, 0), dy: .zero, extra: single), 0)
        }
        XCTAssertEqual(image.level(dx: SIMD2(.greatestFiniteMagnitude, 0), dy: .zero, extra: single), 1)
        check(image.sample(.zero, extra: single, color: white, level: .min), F4(1, 0, 0, 1))
    }
}
