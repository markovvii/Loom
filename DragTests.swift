@testable import LoomDesktop
@testable import LoomRenderer
import Foundation
import LoomCompiler
import XCTest

#if os(Linux) || os(Windows)
final class TripleClickDragTests: XCTestCase {
    func testSingleLine() throws {
        try replay("one two, three", options: "", offset: 5, word: "two",
                   selection: "one two, three", replacement: "X")
    }

    func testMiddleParagraph() throws {
        try replay("one two\nthree four\nfive six", options: ".lineLimit(5)", offset: 10, word: "three",
                   selection: "three four\n", replacement: "one two\nXfive six")
    }

    func testHoldThirdClickAndDragAcrossParagraphs() throws {
        try replay("one two\nthree four\nfive six", options: ".lineLimit(5)", offset: 10, word: "three",
                   selection: "three four\n", replacement: "Xfive six", drag: true)
    }

    private func replay(_ text: String, options: String, offset: Int, word: String, selection: String, replacement: String, drag: Bool = false) throws {
        let literal = text.replacingOccurrences(of: "\n", with: "\\n")
        let document = try LoomCompiler.compile("""
        state note = "\(literal)"
        VStack { TextField("Note", text: $note)\(options).fillWidth().id("note") }
        """)
        let env = ProcessInfo.processInfo.environment
        let rust = try XCTUnwrap(Bool(env["LOOM_EXPECT_RUST"] ?? ""))
        XCTAssertEqual(Screen.rustKeys, rust)
        XCTAssertEqual(RustHostedPage.isOn, rust)
        let letters = drag ? [offset, 21, 2] : [offset]
        var targets = [CGPoint]()
        if rust {
            let raw = try XCTUnwrap(env["LOOM_CLICK_POINTS"]).split(separator: " ")
            let coords = try raw.map { try XCTUnwrap(Double($0)) }
            guard coords.count == letters.count * 2 else { return XCTFail("Missing recorded coordinates") }
            targets = letters.indices.map { CGPoint(x: coords[2 * $0], y: coords[2 * $0 + 1]) }
        }
        let size = CGSize(width: 300, height: drag ? 400 : 160)
        let screen = try Screen(document: document, title: "", size: size, state: [:])
        let oldCopy = Screen.copy
        var copied = [String]()
        Screen.copy = { copied.append($0); return true }
        defer { Screen.copy = oldCopy }
        func values() -> [String] {
            [screen.runtime.value(of: "note")?.asString ?? "?"]
        }
        func route(_ step: Int, focused: Bool) -> Bool {
            let hosted = screen.hostedPage?.handle != nil
            let typing = Screen.rustTypist === screen
            guard screen.drawsRustPage == rust, hosted == rust, !focused || typing == rust else {
                XCTFail("Step \(step) unexpected route drawing=\(screen.drawsRustPage) hosted=\(hosted) typing=\(typing)")
                return false
            }
            return true
        }
        var settled = false
        _ = try captureData(size, frame: { screen.frame(size, scale: $0, time: 0) }, step: { step in
            guard route(step, focused: step > 0) else { return false }
            if step == 0 {
                XCTAssertEqual(values(), [text])
                if !rust {
                    guard let field = find(screen, "note") else { XCTFail("Missing Swift text field"); return false }
                    let layout = FieldLayout(field, screen.type, field: nil, texts: screen.painter.texts)
                    targets = letters.map { letter in
                        let start = layout.caret(letter), end = layout.caret(letter + 1)
                        XCTAssertGreaterThan(end.minX, start.minX)
                        let point = CGPoint(x: start.minX + (end.minX - start.minX) * (drag ? 0.5 : 0.25), y: start.midY)
                        return screen.window(field).apply(point)
                    }
                }
                if drag {
                    XCTAssertGreaterThan(targets[1].y, targets[0].y)
                    XCTAssertLessThan(targets[2].y, targets[0].y)
                }
                print("triple-target " + targets.map { "\(Double($0.x)) \(Double($0.y))" }.joined(separator: " "))
            }
            func checkCopy(_ phase: String, _ expected: [String]) {
                copied.removeAll()
                screen.key("c", modifiers: 16)
                print("triple \(phase) rust=\(screen.drawsRustPage) typist=\(Screen.rustTypist === screen) copied=\(copied)")
                XCTAssertEqual(values(), [text])
                XCTAssertEqual(copied, expected, phase)
            }
            let editStep = drag ? 12 : 6
            switch step {
            case 0, 2, 4:
                let target = targets[0], count = step / 2 + 1
                screen.down(target, button: 0, clicks: count, modifiers: 0)
                if !drag || count < 3 { screen.up(target, button: 0, clicks: count, modifiers: 0) }
                XCTAssertEqual(Screen.pressesRustField, rust)
                guard let field = find(screen, "note") else { XCTFail("Missing text field"); return false }
                for point in targets {
                    XCTAssertTrue(screen.absoluteFrame(field).contains(point))
                    XCTAssertTrue(screen.hit(point, { $0 === field })?.element === field)
                }
            case 1: checkCopy("clicks=1", [])
            case 3: checkCopy("clicks=2", [word])
            case 5: checkCopy("clicks=3", [selection])
            case editStep:
                screen.edit(0, session: 0, range: nil, text: "X", selected: nil)
            case editStep + 1:
                print("triple settled rust=\(screen.drawsRustPage) typist=\(Screen.rustTypist === screen) values=\(values())")
                XCTAssertEqual(values(), [replacement], "Typed replacement")
                settled = true
                return false
            case 6: screen.move(targets[1], held: true)
            case 7: checkCopy("drag=down", ["three four\nfive six"])
            case 8: screen.move(targets[2], held: true)
            case 9: checkCopy("drag=up", ["one two\nthree four\n"])
            case 10: screen.up(targets[2], button: 0, clicks: 3, modifiers: 0)
            case 11: checkCopy("drag=released", ["one two\nthree four\n"])
            default:
                XCTFail("Unexpected frame \(step)")
                return false
            }
            return route(step, focused: true)
        })
        XCTAssertTrue(settled)
    }
}
#endif
