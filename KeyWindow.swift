#if os(Linux) || os(Windows)
@testable import LoomDesktop
@testable import LoomRenderer
import Foundation
import LoomCompiler
import XCTest

final class LeaveWhileTypingTests: XCTestCase {
    func testLimit() throws { try leave(".limit(3)", initial: "ab", marked: "zhong", expected: "abz") }
    func testBackwards() throws { try leave(".limit(3)", initial: "ab", marked: "zhong", expected: "abz", back: true) }
    func testAllowed() throws { try leave(#".allow("[0-9]")"#, initial: "12", marked: "3", expected: "123") }
    func testRefused() throws { try leave(#".allow("[0-9]")"#, initial: "12", marked: "x", expected: "12") }
    func testPlain() throws { try leave("", initial: "ab", marked: "zhong", expected: "abzhong") }
    func testExplicitCommit() throws { try leave(".limit(3)", initial: "ab", marked: "zhong", expected: "abz", commit: true) }

    private func leave(_ modifier: String, initial: String, marked: String, expected: String, back: Bool = false, commit: Bool = false) throws {
        let doc = try LoomCompiler.compile("""
        state first = "First"
        state note = "\(initial)"
        state last = "Last"
        VStack {
            TextField("First", text: $first).frame(width: 200, height: 36).id("first")
            TextField("Note", text: $note)\(modifier).frame(width: 200, height: 36).id("note")
            TextField("Last", text: $last).frame(width: 200, height: 36).id("last")
        }
        """)
        let env = ProcessInfo.processInfo.environment
        let rust = try XCTUnwrap(Bool(env["LOOM_EXPECT_RUST"] ?? ""))
        XCTAssertEqual(Screen.rustKeys, rust)
        XCTAssertEqual(RustHostedPage.isOn, rust)
        let size = CGSize(width: 300, height: 180)
        let screen = try Screen(document: doc, title: "", size: size, state: [:])
        let oldCopy = Screen.copy
        var copied = [String](), finished = false
        Screen.copy = { copied.append($0); return true }
        defer { Screen.copy = oldCopy }
        var values: [String] {
            ["first", "note", "last"].map { screen.runtime.value(of: $0)?.asString ?? "?" }
        }
        let capturing = GlassHost.capturing
        GlassHost.capturing = true
        defer { GlassHost.capturing = capturing }
        _ = try captureData(size, frame: { screen.frame(size, scale: $0, time: 0) }, step: { step in
            XCTAssertTrue(screen.painter.glass.keyWindow())
            if rust { XCTAssertEqual(screen.hostedPage?.surface.map { $0.flags & 64 }, 0) }
            let typing = Screen.rustTypist === screen
            guard screen.drawsRustPage == rust, (screen.hostedPage?.handle != nil) == rust, step == 0 || typing == rust else {
                XCTFail("Step \(step) unexpected route drawing=\(screen.drawsRustPage) hosted=\(screen.hostedPage?.handle != nil) typing=\(typing)")
                return false
            }
            let session = screen.painter.field?.session ?? 0
            let composing = rust ? Screen.composesInRust : screen.painter.field?.edit.marked != nil
            print("ime step=\(step) rust=\(rust) typing=\(typing) marked=\(composing) values=\(values) copied=\(copied)")
            switch step {
            case 0:
                XCTAssertEqual(values, ["First", initial, "Last"])
                let p: CGPoint
                if rust {
                    guard let x = Double(env["LOOM_CLICK_X"] ?? ""), let y = Double(env["LOOM_CLICK_Y"] ?? "") else {
                        XCTFail("No reference field position"); return false
                    }
                    p = CGPoint(x: x, y: y)
                } else {
                    guard let note = find(screen, "note") else { XCTFail("No field"); return false }
                    let f = screen.absoluteFrame(note)
                    p = CGPoint(x: f.midX, y: f.midY)
                }
                print("ime-target \(Double(p.x)) \(Double(p.y))")
                screen.click(p)
                guard let note = find(screen, "note") else { XCTFail("No field"); return false }
                XCTAssertTrue(screen.absoluteFrame(note).contains(p))
                XCTAssertTrue(screen.hit(p, { $0 === note })?.element === note)
            case 1:
                screen.edit(3, session: session, range: 2..<2, text: "", selected: nil)
            case 2:
                screen.edit(1, session: session, range: nil, text: marked, selected: nil)
            case 3:
                XCTAssertTrue(composing)
                if commit { screen.edit(2, session: session, range: nil, text: "", selected: nil) }
            case 4:
                screen.key("tab", modifiers: back ? 1 : 0)
            case 5:
                XCTAssertFalse(composing)
                screen.key("c", modifiers: 16)
            case 6:
                screen.edit(0, session: session, range: nil, text: "Q", selected: nil)
            case 7:
                XCTAssertEqual(copied, [back ? "First" : "Last"])
                XCTAssertEqual(values, back ? ["Q", expected, "Last"] : ["First", expected, "Q"])
                finished = true
                return false
            default:
                return false
            }
            return true
        })
        XCTAssertTrue(finished)
    }
}
#endif
