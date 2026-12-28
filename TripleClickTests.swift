@testable import LoomDesktop
@testable import LoomRenderer
import Foundation
import LoomCompiler
import XCTest

#if os(Linux) || os(Windows)
final class TripleClickTests: XCTestCase {
    func testSingleLine() throws {
        try replay("one two, three", options: "", offset: 5, word: "two",
                   selection: "one two, three", replacement: "X")
    }

    func testMiddleParagraph() throws {
        try replay("one two\nthree four\nfive six", options: ".lineLimit(5)", offset: 10, word: "three",
                   selection: "three four\n", replacement: "one two\nXfive six")
    }

    private func replay(_ text: String, options: String, offset: Int, word: String, selection: String, replacement: String) throws {
        let literal = text.replacingOccurrences(of: "\n", with: "\\n")
        let document = try LoomCompiler.compile("""
        state note = "\(literal)"
        VStack { TextField("Note", text: $note)\(options).fillWidth().id("note") }
        """)
        let env = ProcessInfo.processInfo.environment
        let rust = try XCTUnwrap(Bool(env["LOOM_EXPECT_RUST"] ?? ""))
        XCTAssertEqual(Screen.rustKeys, rust)
        XCTAssertEqual(RustHostedPage.isOn, rust)
        var target: CGPoint?
        if rust {
            let x = try XCTUnwrap(Double(env["LOOM_CLICK_X"] ?? ""))
            let y = try XCTUnwrap(Double(env["LOOM_CLICK_Y"] ?? ""))
            target = CGPoint(x: x, y: y)
        }
        let size = CGSize(width: 300, height: 160)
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
                    let start = layout.caret(offset), end = layout.caret(offset + 1)
                    XCTAssertGreaterThan(end.minX, start.minX)
                    let point = CGPoint(x: start.minX + (end.minX - start.minX) * 0.25, y: start.midY)
                    target = screen.window(field).apply(point)
                }
                guard let target else { XCTFail("Missing click point"); return false }
                print("triple-target \(Double(target.x)) \(Double(target.y))")
            }
            switch step {
            case 0, 2, 4:
                guard let target else { XCTFail("Missing click point"); return false }
                screen.click(target, clicks: step / 2 + 1)
                XCTAssertEqual(Screen.pressesRustField, rust)
                guard let field = find(screen, "note") else { XCTFail("Missing text field"); return false }
                XCTAssertTrue(screen.absoluteFrame(field).contains(target))
                XCTAssertTrue(screen.hit(target, { $0 === field })?.element === field)
            case 1, 3, 5:
                copied.removeAll()
                screen.key("c", modifiers: 16)
                print("triple clicks=\(step / 2 + 1) rust=\(screen.drawsRustPage) typist=\(Screen.rustTypist === screen) copied=\(copied)")
                XCTAssertEqual(values(), [text])
                if step == 1 { XCTAssertEqual(copied, [], "Single click") }
                if step == 3 { XCTAssertEqual(copied, [word], "Double selection") }
                if step == 5 { XCTAssertEqual(copied, [selection], "Triple selection") }
            case 6:
                screen.edit(0, session: 0, range: nil, text: "X", selected: nil)
            case 7:
                print("triple settled rust=\(screen.drawsRustPage) typist=\(Screen.rustTypist === screen) values=\(values())")
                XCTAssertEqual(values(), [replacement], "Typed replacement")
                settled = true
                return false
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
