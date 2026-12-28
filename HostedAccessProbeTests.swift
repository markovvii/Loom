#if os(Linux) || os(Windows)
import Foundation
import LoomCompiler
import LoomCore
@testable import LoomDesktop
import LoomNavigation
@testable import LoomRenderer
@_spi(LoomTools) @testable import LoomUI
import XCTest

final class HostedAccessProbeTests: LayerWindowTestCase {
    func testReadingHostedButtonsAgainStillPressesTheSecondButton() throws {
        let rust = try XCTUnwrap(Bool(ProcessInfo.processInfo.environment["LOOM_EXPECT_RUST"] ?? ""))
        XCTAssertEqual(RustHostedPage.isOn, rust)
        let document = try LoomCompiler.compile("""
        VStack(spacing: 4) {
            Rect().fill("red").frame(width: 120, height: 36).onTap { emit("first") }.accessibilityLabel("First").accessibility(role: "button")
            Rect().fill("green").frame(width: 120, height: 36).onTap { emit("second") }.accessibilityLabel("Second").accessibility(role: "button")
        }
        """)
        let root = LoomHostView(frame: CGRect(origin: .zero, size: size))
        var context = LoomUIContext(theme: .light, localize: { $0 })
        context.libraries = .standard
        let view = LoomView(document: document, context: context, frame: root.bounds, trust: .app)
        var heard: [String] = []
        view.onEmit = { name, _ in heard.append(name) }
        root.addSubview(view)
        try openWindow("Hosted buttons", with: root)
        let screen = stage.screen
        var reads = 0, finished = false
        var firstKeys: [Screen.Described]?
        _ = try captureData(size, step: { step in
            if step < 2 { return true }
            if step == 5 {
                print("hosted-access rust=\(rust) emitted=\(heard)")
                XCTAssertEqual(heard, ["second"], "The second button's accessibility press must reach the second handler")
                finished = true
                return false
            }
            let previous = reads
            let nodes = screen.accessNodes()
            let buttons = nodes.filter { $0.role == .button && ["First", "Second"].contains($0.label) }
            guard buttons.map(\.label) == ["First", "Second"], let child = buttons[0].screen else {
                XCTFail("Missing buttons at step \(step): \(nodes.map(\.label))")
                return false
            }
            guard child !== screen, child.drawsRustPage == rust, (child.hostedPage?.handle != nil) == rust,
                  buttons.allSatisfy({ $0.screen === child && ($0.owner is RustHostedPage) == rust && $0.enabled && $0.allowed.contains(.press) }) else {
                XCTFail("Unexpected route at step \(step): drawsRust=\(child.drawsRustPage) owners=\(buttons.map { $0.owner is RustHostedPage })")
                return false
            }
            if step > 2 { XCTAssertGreaterThan(reads, previous, "The host must return the actual document children") }
            print("hosted-access rust=\(rust) step=\(step) reads=\(reads) buttons=\(buttons.map { "\($0.label):\($0.id)/\($0.part)" })")
            let keys = buttons.map { Screen.Described(id: $0.id, part: $0.part) }
            XCTAssertNotEqual(keys[0], keys[1], "Different buttons need different accessibility targets")
            if let firstKeys { XCTAssertEqual(keys, firstKeys, "A host forwarding the same children must keep the original targets") } else { firstKeys = keys }
            if step == 2 {
                view.hostAccessibilityChildren = { defaults in
                    reads += 1
                    return defaults()
                }
            }
            if step == 4 {
                screen.described = Dictionary(nodes.map { (Screen.Described(id: $0.id, part: $0.part), $0) }, uniquingKeysWith: { first, _ in first })
                let second = buttons[1]
                screen.perform(second.id, part: second.part, action: Access.Action.press.rawValue, value: 0, text: "")
            }
            return true
        })
        XCTAssertTrue(finished)
    }
}
#endif
