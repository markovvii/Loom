@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class TextRollTests: XCTestCase {
    private let size = CGSize(width: 320, height: 160)
    private let mono = ".font(size: 30, design: .monospaced)"

    override func setUp() { prepareDesktopText() }

    private func stage(_ body: String, state: String = "") throws -> PaintStage {
        try PaintStage("\(state)\nVStack(alignment: .leading) { \(body) }.padding(20)", size)
    }

    private func text(_ value: String, _ roll: String = "") throws -> PaintStage { try stage("Text(\"\(value)\")\(mono)\(roll)") }

    private func element(_ screen: Screen) throws -> Element {
        var found: Element?
        screen.runtime.root.forEachDescendant { if $0.kind == .text { found = found ?? $0 } }
        return try XCTUnwrap(found)
    }

    func testDigitsWaitAtZeroRollAndEndAsTheText() throws {
        let zeros = try text("$0,000.00").shot(), plain = try text("$1,234.56").shot()
        let roll = ".roll(at: 10, delay: 0.5, duration: 1)"
        XCTAssertNotEqual(zeros, plain)
        XCTAssertEqual(try text("$1,234.56", ".roll(pending: true, at: 0)").shot(9), zeros)
        XCTAssertEqual(try text("$1,234.56", roll).shot(10.4), zeros)
        let middle = try text("$1,234.56", roll).shot(9, 10.4, 10.7, 10.8)
        XCTAssertNotEqual(middle, zeros)
        XCTAssertNotEqual(middle, plain)
        XCTAssertEqual(try text("$1,234.56", roll).shot(10.8), middle)
        XCTAssertEqual(try text("$1,234.56", roll).shot(9, 10.8, 11.5), plain)
        XCTAssertEqual(try text("$1,234.56", roll).shot(12), plain)
        XCTAssertEqual(try text("$1,234.56", ".roll(at: 0)").shot(12), plain)
        XCTAssertEqual(try text("$1,234.56", roll + ".speed(0)").shot(12), plain)
    }

    func testTurnsAndCurveSetWhichDigitsShow() throws {
        func half(_ value: String, _ turns: Int, _ curve: String = "linear") throws -> Data {
            try text(value, ".roll(at: 10, duration: 1, turns: \(turns), curve: \"\(curve)\")").shot(10.5)
        }
        XCTAssertEqual(try half("8", 2), try text("4").shot())
        XCTAssertEqual(try half("26", 0), try text("13").shot())
        XCTAssertEqual(try half("26", 1), try text("18").shot())
        XCTAssertEqual(try half("26", 2), try text("13").shot())
        XCTAssertNotEqual(try half("8", 2, "easeIn"), try text("4").shot())
    }

    func testFramesAreAskedForOnlyWhileTheDigitsMove() throws {
        let stage = try stage("Text(\"128\").roll(pending: waits, at: start, delay: 0.5, duration: 1)", state: "state waits = true\nstate start = 0.0")
        XCTAssertNil(stage.frame(1))
        XCTAssertNil(stage.frame(2))
        stage.session.runtime.set("waits", .bool(false))
        stage.session.runtime.set("start", .double(3))
        XCTAssertEqual(try XCTUnwrap(stage.frame(3)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(stage.frame(3.5)), 1.0 / 60, accuracy: 1e-9)
        XCTAssertNotNil(stage.frame(4.4))
        XCTAssertNil(stage.frame(4.5))
        XCTAssertNil(stage.frame(5))
        stage.session.runtime.set("start", .double(6))
        XCTAssertNotNil(stage.frame(6))
        stage.session.runtime.set("start", .double(0))
        XCTAssertNil(stage.frame(6.7))
    }

    func testAChangedTextEndsItsRoll() throws {
        let stage = try stage("Text(value).color(tint).roll(at: 10, duration: 1)", state: "state value = \"128\"\nstate tint = \"#ff0000\"")
        XCTAssertNotNil(stage.frame(10))
        stage.session.runtime.set("tint", .string("#00ff00"))
        XCTAssertNotNil(stage.frame(10.2))
        stage.session.runtime.set("value", .string("129"))
        XCTAssertNil(stage.frame(10.4))
        XCTAssertNil(stage.frame(10.5))
    }

    func testTextsThatDoNotFitOneLineOrHaveManyDigitsStayPlain() throws {
        let pending = ".roll(pending: true, at: 0)"
        for (value, modifiers) in [("12\\n34", ""), ("12345678901234567890", ".lineLimit(1).frame(width: 90)"), (String(repeating: "7", count: 33), ".font(size: 8)"), ("no digits", "")] {
            let plain = "Text(\"\(value)\")\(modifiers)"
            XCTAssertEqual(try stage(plain + pending).shot(), try stage(plain).shot(), value)
        }
        let longest = "Text(\"\(String(repeating: "7", count: 32))\").font(size: 8)"
        XCTAssertNotEqual(try stage(longest + pending).shot(), try stage(longest).shot())
    }

    func testSpansKeepTheirStyleAndPicturesStay() throws {
        func spans(_ first: String, _ second: String, _ roll: String = "") -> String {
            "Text(spans: [[\"text\": \"\(first) \", \"color\": \"#ff0000\", \"size\": 20], [\"emoji\": \"7\", \"text\": \"7\"], [\"text\": \"\(second)\", \"weight\": \"bold\", \"background\": \"#00ff0080\"]])\(mono)\(roll)"
        }
        XCTAssertEqual(try stage(spans("12", "+34", ".roll(pending: true, at: 0)")).shot(), try stage(spans("00", "+00")).shot())
        XCTAssertEqual(try stage(spans("26", "+08", ".roll(at: 10, duration: 1, turns: 0, curve: \"linear\")")).shot(10.5), try stage(spans("13", "+04")).shot())
        XCTAssertNotEqual(try stage(spans("12", "+34")).shot(), try stage(spans("00", "+00")).shot())
    }

    func testDigitsStandWhereTheyEndInRightToLeftText() throws {
        for (value, zeros) in [("57 הודעות", "00 הודעות"), ("הודעות 57", "הודעות 00")] {
            XCTAssertEqual(try text(value, ".roll(pending: true, at: 0)").shot(), try text(zeros).shot(), value)
        }
    }

    func testTheSizeAndTheReadTextStayFinal() throws {
        let source = "VStack { Text(\"$1,234.56\").font(size: 34).id(\"sum\")%@ }"
        func open(_ roll: String) throws -> Screen {
            let screen = try Screen(document: LoomCompiler.compile(source.replacingOccurrences(of: "%@", with: roll)), title: "", size: size, state: [:])
            screen.frame(size, scale: 1, time: 0)
            return screen
        }
        let plain = try open(""), pending = try open(".roll(pending: true, at: 0)")
        XCTAssertEqual(try element(pending).frame, try element(plain).frame)
        let read = String(decoding: try pending.elementTree(), as: UTF8.self)
        XCTAssertTrue(read.contains("$1,234.56"))
        XCTAssertFalse(read.contains("$0,000.00"))
    }

    func testASecretTextRollsAndIsNotRemembered() throws {
        let screen = try Screen(document: LoomCompiler.compile("VStack { Text(\"\").secretText(\"pin\").roll(pending: true, at: 0) }"), title: "", size: size, state: [:])
        screen.setSecretText("4821", for: "pin")
        screen.frame(size, scale: 1, time: 0)
        let e = try element(screen)
        XCTAssertEqual((e.renderObject as? Look)?.roll?.digits.map(\.steps), [4, 28, 22, 21])
        XCTAssertFalse(screen.type.blocks.keys.contains { $0.spans.contains { $0.text == "4821" || $0.text == "0" } })
    }

    func testTheRollStartsWithTimeMedia() throws {
        let screen = try Screen(document: LoomCompiler.compile("""
        import time
        state startedAt = 0.0
        VStack(alignment: .leading) { Text("$1,234.56").roll(pending: startedAt == 0, at: startedAt, duration: 0.8) }
        on play() { startedAt = time.media() }
        """), title: "", size: size, state: [:])
        var uptime = 5000.0
        screen.clock.uptime = { uptime }
        func roll(at time: Double) throws -> TextRollPlayback.Phase {
            uptime = 5000 + time
            screen.frame(size, scale: 1, time: time)
            let e = try element(screen), look = screen.painter.look(e), placed = screen.type.placed(e)
            return try XCTUnwrap(look.roll).phase(XCTUnwrap(TextRollSpec(e.style.roll)), placed, e, screen.type, at: time, media: screen.painter.media) { $0 - screen.clock.mediaOffset }
        }
        XCTAssertEqual(try roll(at: 0), .pending)
        uptime = 5007
        XCTAssertTrue(screen.runtime.handle("play", []))
        XCTAssertEqual(screen.runtime.value(of: "startedAt")?.asDouble ?? 0, 5007, accuracy: 1e-6)
        guard case let .rolling(progress) = try roll(at: 7.4) else { return XCTFail() }
        XCTAssertGreaterThan(progress, 0)
        XCTAssertLessThan(progress, 1)
        XCTAssertEqual(try roll(at: 7.9), .text)
    }
}
