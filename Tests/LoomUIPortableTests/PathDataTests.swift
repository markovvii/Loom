import Foundation
import LoomCore
import XCTest

private final class Recorder: LoomPathSink {
    var steps: [String] = []
    var points: [CGPoint] = []

    func pathMove(_ point: CGPoint) { add("M", point) }
    func pathLine(_ point: CGPoint) { add("L", point) }
    func pathCurve(_ point: CGPoint, control1: CGPoint, control2: CGPoint) { add("C", control1, control2, point) }
    func pathQuad(_ point: CGPoint, control: CGPoint) { add("Q", control, point) }
    func pathClose() { add("Z") }

    private func add(_ step: String, _ added: CGPoint...) {
        steps.append(step)
        points += added
    }
}

final class PathDataTests: XCTestCase {
    private func parse(_ data: String) -> Recorder? {
        let recorder = Recorder()
        return LoomPathData.parse(data, into: recorder) ? recorder : nil
    }

    func testRelativeAndShorthandCommandsResolveToAbsolutePoints() throws {
        let path = try XCTUnwrap(parse("m1 1 h4 v4 c0 1 1 1 1 0 s2 2 3 3 q1 1 2 0 t2 0 z l1 0"))
        XCTAssertEqual(path.steps.joined(), "MLLCCQQZML")
        XCTAssertEqual(path.points, [
            CGPoint(x: 1, y: 1), CGPoint(x: 5, y: 1), CGPoint(x: 5, y: 5),
            CGPoint(x: 5, y: 6), CGPoint(x: 6, y: 6), CGPoint(x: 6, y: 5),
            CGPoint(x: 6, y: 4), CGPoint(x: 8, y: 7), CGPoint(x: 9, y: 8),
            CGPoint(x: 10, y: 9), CGPoint(x: 11, y: 8),
            CGPoint(x: 12, y: 7), CGPoint(x: 13, y: 8),
            CGPoint(x: 1, y: 1), CGPoint(x: 2, y: 1)
        ])
    }

    func testArcsEndExactlyOnTheirPoint() throws {
        let half = try XCTUnwrap(parse("M0 0 A10 10 0 0 1 20 0"))
        XCTAssertEqual(half.steps.joined(), "MCC")
        XCTAssertEqual(half.points.last, CGPoint(x: 20, y: 0))
        XCTAssertEqual(Double(half.points[3].x), 10, accuracy: 1e-9)
        XCTAssertEqual(Double(half.points[3].y), -10, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(parse("M0 0 A0 5 0 0 1 9 9")).steps.joined(), "ML")
    }

    func testBrokenDataIsRefused() {
        for data in ["", "L10 10", "M0 0 Z 5", "M0 0 A10 10 0 2 1 20 0", "M0 0 L", "5 5", "M0 0 X3"] {
            XCTAssertNil(parse(data), data)
        }
        XCTAssertNil(parse("M0 0" + String(repeating: " L1 1", count: 14_000)))
    }

    func testNumbersAreTheSameDoublesAsTheirText() throws {
        var random = SystemRandomNumberGenerator()
        func digits(_ range: ClosedRange<Int>) -> String {
            String((0..<Int.random(in: range, using: &random)).map { _ in "0123456789".randomElement(using: &random)! })
        }
        var numbers = ["0", "-0", "+0", "-0.0", "00012.50", "5.", ".5", "-.25", "+7", "0.1", "53.3888407", "1000000000", "999999999.999999",
                       "123456789.123456", "123456789.1234567", "0.000000000000001", "0.12345678901234567890", "000000000000000000001", "900719.9254740992", "900719.9254740993", "0.9007199254740993", "0.0000000000000000001",
                       "0.00000000000000000001", "1e3", "-2.5E-3", "1e-320"]
        for _ in 0..<4_000 {
            let sign = ["", "-", "+"].randomElement(using: &random)!, exponent = Int.random(in: 0..<8, using: &random) == 0 ? "e-\(digits(1...2))" : ""
            numbers.append(sign + digits(1...9) + (Bool.random(using: &random) ? "." + digits(0...18) : "") + exponent)
        }
        for number in numbers {
            let expected = try XCTUnwrap(Double(number), number)
            let point = try XCTUnwrap(parse("M\(number) 1")?.points.first, number)
            XCTAssertEqual(Double(point.x).bitPattern, expected.bitPattern, number)
        }
        for number in ["1000000001", "-1000000000.01", "999999999999999", "1e10", "1000000000000000000000", "-", ".", "1e400"] {
            XCTAssertNil(parse("M\(number) 1"), number)
        }
    }

    func testOnlyPathLettersAreCommands() {
        for byte in UInt8(0)..<128 {
            let letter = String(UnicodeScalar(byte))
            let isKnown = ["M 1 1": "MmLlTt", "M 1": "HhVv", "M 1 1 1 1": "SsQq", "M 1 1 1 1 1 1": "Cc", "M 1 1 0 0 0 9 9": "Aa", "M": "Zz"].first { $0.value.contains(letter) }
            guard let isKnown else {
                if !"0123456789 ,\n\t\r\u{0C}".contains(letter) { XCTAssertNil(parse("M0 0 \(letter)"), letter) }
                continue
            }
            XCTAssertNotNil(parse("M0 0 \(letter)\(isKnown.key.dropFirst())"), letter)
        }
    }
}
