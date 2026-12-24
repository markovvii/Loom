@testable import LoomDesktop
import CLoomHost
import LoomCompiler
import LoomCore
import XCTest

final class ReplicateTests: XCTestCase {
    private let dot = "Rect().fill(\"accent\").frame(width: 12, height: 20)"

    private func placed(_ modifiers: String, of mark: String) -> String {
        "ZStack { ZStack { \(mark) }.frame(width: 60, height: 60)\(modifiers) }.frame(width: 200, height: 160)"
    }

    func testCopiesMoveTurnScaleAndFadeFromThePreviousOne() throws {
        for theme in ["Day", "Night"] {
            func shot(_ source: String) throws -> Data { try PaintStage(source, theme: theme).shot() }
            func copies(_ poses: [String]) -> String {
                "ZStack { \(poses.map { "ZStack { \(dot) }.frame(width: 60, height: 60)\($0)" }.joined(separator: "\n")) }.frame(width: 200, height: 160)"
            }
            let one = try shot(placed("", of: dot))
            XCTAssertEqual(try shot(placed(".replicate(count: 1, x: 30)", of: dot)), one)
            XCTAssertEqual(try shot(placed(".replicate(count: 3, x: 20, y: -10)", of: dot)), try shot(copies(["", ".offset(x: 20, y: -10)", ".offset(x: 40, y: -20)"])))
            XCTAssertEqual(try shot(placed(".replicate(count: 2, rotation: 90)", of: dot)), try shot(copies(["", ".rotation(90)"])))
            XCTAssertEqual(try shot(placed(".replicate(count: 2, x: 40, scale: 0.5)", of: dot)), try shot(copies(["", ".scale(0.5).offset(x: 40)"])))
            let red = "Rect().fill(\"#ff0000\").frame(width: 12, height: 20)", faded = red.replacingOccurrences(of: "#ff0000", with: "#ff000099")
            XCTAssertEqual(try shot(placed(".replicate(count: 2, x: 40, opacity: -0.4)", of: red)), try shot(placed("", of: "ZStack { \(red)\n\(faded).offset(x: 40) }")))
            XCTAssertEqual(try shot(placed(".replicate(count: 9, x: 40, opacity: -1)", of: red)), try shot(placed("", of: red)))
        }
    }

    func testTheViewItselfIsDrawnOnce() throws {
        let plate = "ZStack { ZStack { \(dot) }.frame(width: 60, height: 60).background(\"card\").replicate(count: 2, x: 20) }.frame(width: 200, height: 160)"
        let same = "ZStack { ZStack { \(dot)\n\(dot).offset(x: 20) }.frame(width: 60, height: 60).background(\"card\") }.frame(width: 200, height: 160)"
        XCTAssertEqual(try PaintStage(plate).shot(), try PaintStage(same).shot())
    }

    private let sliding = ".keyframes(x: [0, 80], duration: 1, repeat: false)"

    func testDelayShiftsTheAnimationsOfEveryCopy() throws {
        let moving = try PaintStage(placed(".replicate(count: 3, y: 24, delay: 0.25)", of: dot + sliding))
        let still = try PaintStage("ZStack { \([40, 20, 0].enumerated().map { "ZStack { \(dot).offset(x: \($1)) }.frame(width: 60, height: 60).offset(y: \($0 * 24))" }.joined(separator: "\n")) }.frame(width: 200, height: 160)")
        XCTAssertEqual(try moving.shot(0, 0.5), try still.shot())
        XCTAssertNotNil(moving.frame(1.4))
        XCTAssertNil(moving.frame(1.6))
    }

    func testDelayedCopiesMoveWithAViewThatAnAnimatedUpdateMoves() throws {
        func marks(_ views: String, _ y: String) -> String { "ZStack { ZStack { \(views) }.offset(y: \(y)) }.frame(width: 200, height: 160)" }
        func mark(_ x: String, _ radius: String, _ modifiers: String) -> String { "ZStack { \(dot).shadow(radius: \(radius), y: 4, opacity: 0.5).offset(x: \(x)) }.frame(width: 60, height: 60)\(modifiers)" }
        func eased(_ progress: Double) -> Double { LoomCurve(kind: .timing("easeOut"), duration: 1, delay: 0).progress(at: progress) }
        let moving = try PaintStage("state on = false\non turn() { withAnimation(1) { on = !on } }\n" + marks(mark("on ? 80 : 0", "on ? 12 : 4", ".replicate(count: 2, y: 24, delay: 0.25)"), "on ? 40 : 0"))
        moving.painter.follow(moving.session)
        XCTAssertNil(moving.frame(0))
        XCTAssertTrue(moving.session.runtime.handle("turn", []))
        let still = try PaintStage(marks(mark("\(80 * eased(0.5))", "\(4 + 8 * eased(0.5))", "") + "\n" + mark("\(80 * eased(0.25))", "\(4 + 8 * eased(0.25))", ".offset(y: 24)"), "\(40 * eased(0.5))"))
        XCTAssertEqual(try moving.shot(1, 1.5), try still.shot())
        XCTAssertNotNil(moving.frame(2.1))
        XCTAssertNil(moving.frame(2.3))
        XCTAssertNil(moving.frame(2.4))
    }

    func testReducedMotionKeepsCopiesStill() throws {
        let stage = try PaintStage(placed(".replicate(count: 3, y: 24, delay: 0.25)", of: dot + sliding))
        stage.painter.reducesMotion = true
        XCTAssertNil(stage.frame(0))
        XCTAssertNil(stage.frame(0.5))
        XCTAssertEqual(try stage.shot(0.7), try PaintStage(placed(".replicate(count: 3, y: 24)", of: dot)).shot())
    }

    func testDelayedCopiesTakeTheColorsOfANewTheme() throws {
        let source = placed(".replicate(count: 3, y: 24, delay: 0.25)", of: "Rect().fill(\"card\").frame(width: 12, height: 20).offset(x: 20).animation(duration: 1)")
        let stage = try PaintStage(source)
        for time in [0, 1] { XCTAssertNil(stage.frame(Double(time))) }
        stage.painter.type.palette = try Palette(file: nil, name: "Night")
        XCTAssertEqual(try stage.shot(2), try PaintStage(source, theme: "Night").shot())
    }

    func testAGradientRunsAcrossTheMarksOfARing() throws {
        try XCTSkipUnless(loom_glass_supported())
        let marks = "ZStack { Rect().fill(\"#000000\").frame(width: 4, height: 14).cornerRadius(2).offset(y: -40) }.frame(width: 120, height: 120).replicate(count: 12, rotation: 30, opacity: -0.05)"
        func ring(_ colors: String) -> String {
            "ZStack { Rect().gradient(colors: [\(colors)], angle: 90).frame(width: 120, height: 120).mask { \(marks) } }.frame(width: 200, height: 160)"
        }
        for theme in ["Day", "Night"] {
            func shot(_ source: String) throws -> Data { try PaintStage(source, theme: theme).shot() }
            let blended = try shot(ring("\"#ff0000\", \"#0000ff\""))
            XCTAssertNotEqual(blended, try shot(ring("\"#ff0000\", \"#ff0000\"")))
            XCTAssertNotEqual(blended, try shot(ring("\"#ff0000\", \"#0000ff\"").replacingOccurrences(of: "count: 12", with: "count: 1")))
        }
    }
}
