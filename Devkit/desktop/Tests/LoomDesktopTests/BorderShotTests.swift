@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class BorderShotTests: XCTestCase {
    func testCornerValuesAndInsetLimits() throws {
        XCTAssertNil(LoomCornerGeometry(.null, fallback: 7))
        let corners = try XCTUnwrap(LoomCornerGeometry(["all": 20, "topLeading": 80, "bottomTrailing": -5], fallback: 7))
        let size = CGSize(width: 80, height: 50)
        XCTAssertEqual(corners.fitted(to: size, inset: 5),
                       LoomCornerGeometry(topLeading: 25, topTrailing: 15, bottomLeading: 15, bottomTrailing: 0))
        let mask = corners.fitted(to: size, inset: 5, proportional: true)
        XCTAssertEqual(mask.topLeading + mask.bottomLeading, 50, accuracy: 0.00001)
        XCTAssertEqual(mask.topLeading, 5 * mask.topTrailing, accuracy: 0.00001)
        XCTAssertEqual(mask.bottomTrailing, 0)
        let fallback = try XCTUnwrap(LoomCornerGeometry(["topTrailing": 2], fallback: 7))
        XCTAssertEqual(fallback.topLeading, 7)
        XCTAssertEqual(fallback.topTrailing, 2)
    }

    private func shot(_ source: String) throws -> Data {
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: CGSize(width: 120, height: 50), state: [:])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(try Desktop.run(screen, Options(["border.loom", "--scale", "1", "--shot", file.path])))
        return try Data(contentsOf: file)
    }

    func testTranslucentSidesPaintEachCornerOnce() throws {
        let box = "Rect().fill(\"#ffffff\").frame(width: 120, height: 50)"
        func sides(_ values: String) throws -> Data {
            try shot(box + ".border(\"#000000\", opacity: 0.5, \(values))")
        }
        let frame = try sides("top: 8, bottom: 8, leading: 8, trailing: 8")
        XCTAssertEqual(frame, try shot(box + ".border(\"#000000\", 8, opacity: 0.5)"))
        let filled = try sides("top: 50")
        XCTAssertEqual(try sides("top: 34, bottom: 36, leading: 80, trailing: 80"), filled)
        XCTAssertEqual(try sides("leading: 80, trailing: 80"), filled)
        XCTAssertNotEqual(frame, filled)
    }

    func testThickSidesStayInsideTheFrame() throws {
        func tile(_ top: Int) throws -> Data {
            try shot("ZStack { Rect().fill(\"#ffffff\").frame(width: 60, height: 18).border(\"#ff0000\", top: \(top)) }.fillWidth().fillHeight()")
        }
        XCTAssertEqual(try tile(42), try tile(18))
        XCTAssertNotEqual(try tile(9), try tile(18))
    }

    func testZeroLengthIntervalsPreserveDashAndGapParity() throws {
        let box = "Rect().fill(\"#ffffff\").frame(width: 120, height: 50).cornerRadius(16)"
        func border(_ pattern: String) throws -> Data {
            try shot(box + ".border(\"#000000\", 1.5, dash: \(pattern))")
        }
        XCTAssertEqual(try border("[6, 0, 4, 8]"), try border("[10, 8]"))
        XCTAssertEqual(try border("[6, 4, 0, 4]"), try border("[6, 8]"))
        XCTAssertEqual(try border("[6, 0]"), try shot(box + ".border(\"#000000\", 1.5)"))
        XCTAssertEqual(try border("[0, 4]"), try shot(box))
        XCTAssertEqual(try border("[6, 0, 4]"), try border("[10, 10]"))
        XCTAssertNotEqual(try border("[10, 8]"), try border("[6, 4, 8]"))
    }

    func testDashedAndShapedBorderKeyframesMoveAcrossFrames() throws {
        func frame(_ source: String, wait: String) throws -> Data {
            let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: CGSize(width: 120, height: 120), state: [:])
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: file) }
            XCTAssertTrue(try Desktop.run(screen, Options(["border.loom", "--scale", "1", "--wait", wait, "--shot", file.path])))
            return try Data(contentsOf: file)
        }
        let ants = ##"VStack { Rect().fill("#eeeeee").frame(width: 100, height: 100).border("#000000", 6, dash: [30, 20]).keyframes(lineDashPhase: [0, 50], duration: 1, curve: "linear", repeat: true) }.fillWidth().fillHeight().background("#ffffff")"##
        let a1 = try frame(ants, wait: "0.25"), a2 = try frame(ants, wait: "0.5"), a3 = try frame(ants, wait: "0.75")
        XCTAssertNotEqual(a1, a2)
        XCTAssertNotEqual(a2, a3)
        XCTAssertNotEqual(a1, a3)

        let shaped = ##"VStack { Rect().fill("#eeeeee").frame(width: 100, height: 100).cornerRadius(topLeading: 40, bottomTrailing: 20).border("#000000", 6).keyframes(strokeEnd: [0, 1], duration: 1, curve: "linear") }.fillWidth().fillHeight().background("#ffffff")"##
        let s1 = try frame(shaped, wait: "0.25"), s2 = try frame(shaped, wait: "0.5"), s3 = try frame(shaped, wait: "0.75")
        XCTAssertNotEqual(s1, s2)
        XCTAssertNotEqual(s2, s3)
        XCTAssertNotEqual(s1, s3)
    }
}
