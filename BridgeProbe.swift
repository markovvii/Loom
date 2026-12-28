#if os(Linux)
import CLoomHost
import Foundation
import LoomCompiler
import LoomCore
@testable import LoomDesktop
import LoomNavigation
@testable import LoomRenderer
@_spi(LoomTools) @testable import LoomUI
import XCTest

final class HostedAccessWindowTests: LayerWindowTestCase {
    func testNativePressAfterHostReadsAgain() throws {
        let rust = try XCTUnwrap(Bool(ProcessInfo.processInfo.environment["LOOM_EXPECT_RUST"] ?? ""))
        XCTAssertEqual(RustHostedPage.isOn, rust)
        Desktop.followMainQueue()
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
        root.addSubview(view)
        try openWindow("Loom accessible buttons", with: root)
        let screen = stage.screen
        var reads = 0, refreshed = false, heard: [String] = []
        func report(_ message: String) {
            FileHandle.standardOutput.write(Data("QA-WINDOW \(message)\n".utf8))
        }
        func targets(_ nodes: [Access.Node]) -> String {
            let buttons = nodes.filter { $0.role == .button && ["First", "Second"].contains($0.label) }.sorted { $0.label < $1.label }
            guard let child = buttons.first?.screen, child !== screen, child.drawsRustPage == rust,
                  (child.hostedPage?.handle != nil) == rust, buttons.allSatisfy({
                      $0.screen === child && ($0.owner is RustHostedPage) == rust && $0.enabled && $0.allowed.contains(.press)
                  }) else { return "unexpected-route" }
            return buttons.map { "\($0.label)=\($0.id)/\($0.part)" }.joined(separator: ",")
        }
        view.onEmit = { [weak view] name, _ in
            heard.append(name)
            report("press \(heard.count) \(name) rust=\(rust) \(targets(Array(screen.described.values)))")
            if heard.count == 1 {
                view?.hostAccessibilityChildren = { defaults in
                    let parts = defaults()
                    if loom_access_active() {
                        reads += 1
                        if reads <= 2 {
                            let nodes = (parts ?? []).compactMap { ($0 as? DocumentPart)?.node }
                            report("forward \(reads) \(targets(nodes))")
                        }
                    }
                    return parts
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { loom_host_quit() }
            }
        }
        func update(_ remaining: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                if heard.count >= 2 { return }
                if remaining == 0 { return loom_host_quit() }
                if reads >= 2 && !refreshed {
                    refreshed = true
                    report("ready \(targets(Array(screen.described.values)))")
                }
                if !refreshed { CLoomHost.loom_host_redraw() }
                update(remaining - 1)
            }
        }
        update(100)
        XCTAssertTrue(try Desktop.run(screen, Options([])))
        XCTAssertTrue(refreshed)
        XCTAssertEqual(heard, ["second", "second"], "AT-SPI must invoke Second twice")
    }
}
#endif
