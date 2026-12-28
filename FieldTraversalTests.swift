@testable import LoomDesktop
@testable import LoomRenderer
import Foundation
import LoomCompiler
import XCTest

final class FieldTraversalTests: XCTestCase {
    func testReplaceBothFields() throws {
        let doc = try LoomCompiler.compile("""
        state first = "Ada"
        state last = "Lovelace"
        VStack {
            TextField("First", text: $first).frame(width: 200, height: 36).id("first")
            TextField("Last", text: $last).frame(width: 200, height: 36).id("last")
        }
        """)
        let env = ProcessInfo.processInfo.environment
        let rust = try XCTUnwrap(Bool(env["LOOM_EXPECT_RUST"] ?? ""))
        XCTAssertEqual(Screen.rustKeys, rust)
        XCTAssertEqual(RustHostedPage.isOn, rust)
        let target: CGPoint?
        if rust {
            let x = try XCTUnwrap(Double(env["LOOM_CLICK_X"] ?? ""))
            let y = try XCTUnwrap(Double(env["LOOM_CLICK_Y"] ?? ""))
            target = CGPoint(x: x, y: y)
        } else {
            target = nil
        }
        let size = CGSize(width: 300, height: 130)
        let screen = try Screen(document: doc, title: "", size: size, state: [:])
        let oldCopy = Screen.copy
        var copied = [String]()
        Screen.copy = { copied.append($0); return true }
        defer { Screen.copy = oldCopy }
        func values() -> [String] {
            ["first", "last"].map { screen.runtime.value(of: $0)?.asString ?? "?" }
        }
        func route(_ step: Int) -> Bool {
            let page = screen.hostedPage?.handle != nil
            let typing = Screen.rustTypist === screen
            guard screen.drawsRustPage == rust, page == rust, typing == rust else {
                XCTFail("Step \(step) unexpected route: drawing=\(screen.drawsRustPage) hosted=\(page) typing=\(typing)")
                return false
            }
            return true
        }
        _ = try captureData(size, frame: { screen.frame(size, scale: $0, time: 0) }, step: { step in
            if step > 0 && !route(step) { return false }
            switch step {
            case 0:
                XCTAssertEqual(screen.drawsRustPage, rust)
                XCTAssertEqual(values(), ["Ada", "Lovelace"])
                let initial = find(screen, "first").map { screen.absoluteFrame($0) } ?? .zero
                print("traverse initial frame=\(initial) rust=\(screen.drawsRustPage)")
                guard target != nil || !initial.isEmpty else { XCTFail("No click point"); return false }
                let point = target ?? CGPoint(x: initial.midX, y: initial.midY)
                print("traverse-target \(Double(point.x)) \(Double(point.y))")
                screen.click(point)
                guard let first = find(screen, "first") else { XCTFail("No first field"); return false }
                let rect = screen.absoluteFrame(first)
                print("traverse frame after click=\(rect)")
                XCTAssertTrue(rect.contains(point))
                XCTAssertTrue(screen.hit(point, { $0 === first })?.element === first)
            case 1:
                screen.key("tab", modifiers: 0)
            case 2:
                screen.key("c", modifiers: 16)
            case 3:
                screen.edit(0, session: 0, range: nil, text: "B", selected: nil)
            case 4:
                screen.edit(0, session: 0, range: nil, text: "y", selected: nil)
            case 5:
                screen.key("tab", modifiers: 1)
            case 6:
                screen.key("c", modifiers: 16)
            case 7:
                screen.edit(0, session: 0, range: nil, text: "E", selected: nil)
            case 8:
                screen.edit(0, session: 0, range: nil, text: "l", selected: nil)
            case 9:
                print("traverse settled rust=\(screen.drawsRustPage) typist=\(Screen.rustTypist === screen) values=\(values()) copied=\(copied)")
                return false
            default:
                return false
            }
            guard route(step) else { return false }
            print("traverse step=\(step) rust=\(screen.drawsRustPage) typist=\(Screen.rustTypist === screen) values=\(values()) copied=\(copied)")
            return true
        })
        XCTAssertEqual(copied, ["Lovelace", "Ada"], "Tab and Shift-Tab selection")
        XCTAssertEqual(values(), ["El", "By"], "Typed replacements")
    }
}
