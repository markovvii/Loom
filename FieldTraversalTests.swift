@testable import LoomDesktop
@testable import LoomRenderer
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
        let rust = ProcessInfo.processInfo.environment["TG_RUST_KEYS"] == "1"
        let size = CGSize(width: 300, height: 130)
        let screen = try Screen(document: doc, title: "", size: size, state: [:])
        let oldCopy = Screen.copy
        var copied = [String]()
        Screen.copy = { copied.append($0); return true }
        defer { Screen.copy = oldCopy }
        func values() -> [String] {
            ["first", "last"].map { screen.runtime.value(of: $0)?.asString ?? "?" }
        }
        _ = try captureData(size, frame: { screen.frame(size, scale: $0, time: 0) }, step: { step in
            switch step {
            case 0:
                guard let first = find(screen, "first") else { XCTFail("No first field"); return false }
                let rect = screen.window(first).bounds(CGRect(origin: .zero, size: first.frame.size))
                screen.click(CGPoint(x: rect.midX, y: rect.midY))
            case 1:
                XCTAssertEqual(screen.drawsRustPage, rust)
                XCTAssertEqual(Screen.rustTypist === screen, rust)
                screen.key("tab", modifiers: 0)
            case 2:
                screen.key("c", modifiers: 16)
                screen.edit(0, session: 0, range: nil, text: "B", selected: nil)
            case 3:
                screen.edit(0, session: 0, range: nil, text: "y", selected: nil)
            case 4:
                screen.key("tab", modifiers: 1)
            case 5:
                screen.key("c", modifiers: 16)
                screen.edit(0, session: 0, range: nil, text: "E", selected: nil)
            case 6:
                screen.edit(0, session: 0, range: nil, text: "l", selected: nil)
            default:
                return false
            }
            print("traverse step=\(step) rust=\(screen.drawsRustPage) values=\(values()) copied=\(copied)")
            return true
        })
        XCTAssertEqual(copied, ["Lovelace", "Ada"])
        XCTAssertEqual(values(), ["El", "By"])
    }
}
