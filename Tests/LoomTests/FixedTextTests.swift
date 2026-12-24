import XCTest
@testable import LoomCore

final class FixedTextTests: XCTestCase {
    private func check(_ value: Double, file: StaticString = #filePath, line: UInt = #line) {
        for digits in 0 ... 10 {
            XCTAssertEqual(FixedText.string(value, digits: digits), String(format: "%.\(digits)f", value), "\(value) with \(digits) digits", file: file, line: line)
        }
    }

    func testTiesSignsAndLimitsMatchTheSystemFormat() {
        let values: [Double] = [
            0, 0.5, 1.5, 2.5, 0.05, 0.25, 0.125, 0.375, 0.0625, 0.0005, 0.05078125, 9.5, 9.95, 9.96875, 99.995, 999.9995,
            0.00048828125, 0.00048828125.nextDown, 0.00048828125.nextUp, 1e-9, .leastNonzeroMagnitude, .leastNormalMagnitude,
            4_503_599_627_370_495.5, 4_503_599_627_370_496, 9_007_199_254_740_992, 1e22, .greatestFiniteMagnitude, .infinity, .nan
        ]
        for value in values {
            check(value)
            check(-value)
        }
        XCTAssertEqual(FixedText.string(2.5, digits: 0), "2")
        XCTAssertEqual(FixedText.string(-0.04, digits: 1), "-0.0")
        XCTAssertEqual(FixedText.string(7.007, digits: 3), "7.007")
    }

    func testRandomNumbersMatchTheSystemFormat() {
        var bits: UInt64 = 1
        for _ in 0 ..< 4_000 {
            bits = bits &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let mixed = bits ^ bits >> 29
            check(Double(bitPattern: mixed))
            check(Double(Int64(bitPattern: mixed) >> 44) / 16)
            check(Double(Int64(bitPattern: mixed) >> 40) / 1000)
            check(Double(sign: mixed & 1 == 0 ? .plus : .minus, exponent: Int(mixed >> 57) - 72, significand: 1 + Double(mixed & 0xFFFF_FFFF) / 4_294_967_296))
        }
    }
}
