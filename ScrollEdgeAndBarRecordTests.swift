@testable import LoomDesktop
@testable import LoomRenderer
import Foundation
import LoomCompiler
import LoomCore
import LoomUI
import XCTest

final class ScrollEdgeAndBarRecordTests: XCTestCase {
    func testRecord() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["TG_RUST_UI"] == "0", env["TG_RUST_ONLY"] != "1", env["TG_RUST_WHEEL"] != "1",
              env["LOOM_NO_SWIFT_ENGINE"] != "1", env["TG_LOOM_SWIFT_OFF"] != "1" else {
            return XCTFail("Record with TG_RUST_UI=0 and the Swift engine enabled")
        }
        let fixtures = URL(fileURLWithPath: try XCTUnwrap(env["LOOM_SCROLL_FIXTURES"]), isDirectory: true)
        let output = URL(fileURLWithPath: try XCTUnwrap(env["LOOM_SCROLL_OUT"]), isDirectory: true)
        guard fixtures.standardizedFileURL != output.standardizedFileURL else {
            return XCTFail("Use a separate directory for the new recordings")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        prepareDesktopText()
        let previousRest = Screen.endsScrollAtRest
        let previousMotion = LoomStandardLibrary.reduceMotionOverride
        defer {
            Screen.endsScrollAtRest = previousRest
            LoomStandardLibrary.reduceMotionOverride = previousMotion
        }
        Screen.endsScrollAtRest = false
        for bars in [false, true] {
            let name = bars ? "scroll-bar" : "scroll-edge"
            let source = try String(contentsOf: fixtures.appendingPathComponent(name + ".loom"), encoding: .utf8)
            let compiled = try LoomCompiler.compile(source)
            let file = try String(contentsOf: fixtures.appendingPathComponent(name + ".txt"), encoding: .utf8)
            let lines = file.split(whereSeparator: { $0.isNewline })
            let header = String(try XCTUnwrap(lines.first))
            let hex = compiled.encoded().map { String(format: "%02x", $0) }.joined()
            let scripts = try lines.dropFirst().map { line -> (Bool, String) in
                let columns = line.split(separator: "|", maxSplits: 2)
                XCTAssertEqual(columns.count, 3)
                return (try XCTUnwrap(Bool(String(columns[0]))), String(columns[1]))
            }
            XCTAssertEqual(scripts.count, bars ? 78 : 150)
            XCTAssertEqual(scripts.reduce(0) { $0 + $1.1.split(separator: ";").count }, bars ? 500 : 1604)
            let recorded = try replay(compiled, scripts, bars: bars)
            let text = hex + "\n" + recorded
            try text.write(to: output.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
            print("\(name) Swift recorded \(scripts.count) scripts. Identical bytecode: \(header == hex)")
            if header != hex {
                var bytes = Data()
                var digits = header[...]
                while !digits.isEmpty {
                    bytes.append(try XCTUnwrap(UInt8(digits.prefix(2), radix: 16)))
                    digits = digits.dropFirst(2)
                }
                let binary = try replay(Document(data: bytes), scripts, bars: bars)
                let fromBytes = header + "\n" + binary
                try fromBytes.write(to: output.appendingPathComponent(name + "-binary.txt"), atomically: true, encoding: .utf8)
                XCTAssertTrue(recorded == binary, "\(name) compiled and archived documents yielded different results")
            }
        }
    }

    private func positions(_ e: Element) -> [String] {
        var result: [String] = []
        if e.kind == .scroll { result.append(String(Double(e.scrollOffset.y))) }
        if e.kind == .hscroll { result.append(String(Double(e.scrollOffset.x))) }
        return result + e.children.flatMap(positions)
    }

    private func replay(_ document: Document, _ scripts: [(Bool, String)], bars: Bool) throws -> String {
        let size = CGSize(width: 400, height: bars ? 450 : 300)
        var recorded = ""
        for (rtl, script) in scripts {
            LoomStandardLibrary.reduceMotionOverride = false
            let screen = try Screen(document: document, title: "", size: size, state: [:], rightToLeft: rtl)
            screen.clock.uptime = { 0 }
            var time = 1.0
            screen.frame(size, scale: 1, time: time)
            var answers: [String] = []
            for step in script.split(separator: ";") {
                time += 0.016
                screen.frame(size, scale: 1, time: time)
                let words = step.split(separator: " ").map(String.init)
                func number(_ index: Int) -> Double { Double(words[index])! }
                switch words[0] {
                case "wait":
                    time += number(1)
                case "calm":
                    LoomStandardLibrary.reduceMotionOverride = words[1] == "true"
                case "grow":
                    _ = screen.runtime.handle("grow", [.int(Int(words[1])!)])
                case "busy":
                    _ = screen.runtime.handle("work", [.bool(words[1] == "true")])
                case "lift":
                    _ = screen.lift()
                case "cancel":
                    screen.cancelScroll()
                default:
                    let cell = number(1)
                    let column = cell.truncatingRemainder(dividingBy: 4)
                    let row = (cell / 4).rounded(.down)
                    let point = CGPoint(x: (rtl ? 3 - column : column) * 100 + number(2), y: row * 150 + number(3))
                    switch words[0] {
                    case "press":
                        screen.down(point, button: 0, clicks: 1, modifiers: 0)
                    case "drag":
                        screen.move(point, held: true)
                    case "release":
                        screen.up(point, button: 0, clicks: 1, modifiers: 0)
                    case "move":
                        screen.move(point, held: false)
                    case "swipe":
                        _ = screen.scroll(point, dx: rtl ? 20 : -20, dy: 0, precise: true)
                    case "pull", "end", "turn":
                        if words[0] == "turn" { screen.move(point, held: false) }
                        _ = screen.scroll(point, dx: bars ? 0 : number(4), dy: number(bars ? 4 : 5), precise: true)
                        if words[0] == "end" { _ = screen.lift() }
                    case "glide":
                        _ = screen.glide(point, dx: number(4), dy: number(5))
                    case "notch":
                        _ = screen.scroll(point, dx: 0, dy: number(4) * 40, precise: false)
                    default:
                        XCTFail("Unknown step \(step)")
                    }
                }
                screen.frame(size, scale: 1, time: time)
                let offsets = positions(screen.runtime.root)
                XCTAssertEqual(offsets.count, bars ? 10 : 9, String(step))
                let log = bars ? (screen.runtime.value(of: "log")?.text ?? "").trimmingCharacters(in: .whitespaces) + "," : ""
                answers.append(log + offsets.joined(separator: " "))
            }
            recorded += "\(rtl)|\(script)|\(answers.joined(separator: ";"))\n"
        }
        return recorded
    }
}
