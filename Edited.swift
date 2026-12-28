@testable import LoomDesktop
@testable import LoomRenderer
import Foundation
import LoomCompiler
import XCTest

#if os(Linux) || os(Windows)
final class DragWholeWordsTests: XCTestCase {
    func testAcrossAndBack() throws {
        try replay("one two three four", letters: [5, 9, 6, 1, 17], selections: ["two", "two three", "two", "one two", "two three four"], replacement: "one X")
    }

    func testChangingLines() throws {
        try replay("one two\nthree four\nfive six", letters: [10, 21, 2, 15, 2], selections: ["three", "three four\nfive", "one two\nthree", "three four", "one two\nthree"], replacement: "X four\nfive six", lines: true)
    }

    func testHebrew() throws {
        try replay("שלום עולם כאן", letters: [6, 11, 1, 7, 2], selections: ["עולם", "עולם כאן", "שלום עולם", "עולם", "שלום עולם"], replacement: "X כאן")
    }

    func testReplacingTheSpaceDuringTheDrag() throws {
        try replay("one two", letters: [3, 5, 1, 5, 1], selections: [" ", "oneXtwo", "oneXtwo", "oneXtwo", "oneXtwo"], replacement: "X", editWhileHeld: true)
    }

    private func replay(_ text: String, letters: [Int], selections: [String], replacement: String, lines: Bool = false, editWhileHeld: Bool = false) throws {
        let options = lines ? ".lineLimit(5)" : ""
        let literal = text.replacingOccurrences(of: "\n", with: "\\n")
        let document = try LoomCompiler.compile("""
        state note = "\(literal)"
        VStack { TextField("Note", text: $note)\(options).fillWidth().id("note") }
        """)
        let env = ProcessInfo.processInfo.environment
        let rust = try XCTUnwrap(Bool(env["LOOM_EXPECT_RUST"] ?? ""))
        XCTAssertEqual(Screen.rustKeys, rust)
        XCTAssertEqual(RustHostedPage.isOn, rust)
        var targets = [CGPoint]()
        if rust {
            let raw = try XCTUnwrap(env["LOOM_CLICK_POINTS"]).split(separator: " ")
            let coords = try raw.map { try XCTUnwrap(Double($0)) }
            guard coords.count == letters.count * 2 else { return XCTFail("Missing recorded coordinates") }
            targets = letters.indices.map { CGPoint(x: coords[2 * $0], y: coords[2 * $0 + 1]) }
        }
        let size = CGSize(width: 300, height: lines ? 400 : 160)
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
                    for letter in letters {
                        guard let bounds = layout.rects(letter..<letter+1).first else {
                            XCTFail("Missing glyph \(letter)")
                            return false
                        }
                        XCTAssertGreaterThan(bounds.width, 0)
                        targets.append(screen.window(field).apply(CGPoint(x: bounds.minX + 0.32 * bounds.width, y: bounds.midY)))
                    }
                }
                if lines {
                    XCTAssertGreaterThan(targets[1].y, targets[0].y)
                    XCTAssertLessThan(targets[2].y, targets[0].y)
                }
                print("word-target " + targets.map { "\(Double($0.x)) \(Double($0.y))" }.joined(separator: " "))
            }
            let frame = editWhileHeld && step >= 4 ? step - 1 : step
            if editWhileHeld && step == 4 {
                screen.edit(0, session: 0, range: nil, text: "X", selected: nil)
                return route(step, focused: true)
            }
            func checkCopy(_ phase: String, _ expected: [String]) {
                copied.removeAll()
                screen.key("c", modifiers: 16)
                print("word \(phase) rust=\(screen.drawsRustPage) typist=\(Screen.rustTypist === screen) copied=\(copied)")
                XCTAssertEqual(values(), [editWhileHeld && frame > 3 ? "oneXtwo" : text])
                XCTAssertEqual(copied, expected, phase)
            }
            switch frame {
            case 0, 2:
                let target = targets[0], count = step / 2 + 1
                screen.down(target, button: 0, clicks: count, modifiers: 0)
                if count == 1 { screen.up(target, button: 0, clicks: count, modifiers: 0) }
                XCTAssertEqual(Screen.pressesRustField, rust)
                guard let field = find(screen, "note") else { XCTFail("Missing text field"); return false }
                for point in targets {
                    XCTAssertTrue(screen.absoluteFrame(field).contains(point))
                    XCTAssertTrue(screen.hit(point, { $0 === field })?.element === field)
                }
            case 1: checkCopy("first", [])
            case 3: checkCopy("second", [selections[0]])
            case 4, 6, 8, 10:
                screen.move(targets[(frame - 2) / 2], held: true)
            case 5, 7, 9, 11:
                let index = (frame - 3) / 2
                checkCopy("move\(index)", [selections[index]])
            case 12: screen.up(targets[4], button: 0, clicks: 2, modifiers: 0)
            case 13: screen.move(targets[0], held: false)
            case 14: checkCopy("released", [selections[4]])
            case 15: screen.edit(0, session: 0, range: nil, text: "X", selected: nil)
            case 16:
                print("word settled rust=\(screen.drawsRustPage) typist=\(Screen.rustTypist === screen) values=\(values())")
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
