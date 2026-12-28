#if os(Linux)
import CLoomHost
import Foundation
import LoomCompiler
import LoomCore
@testable import LoomDesktop
@testable import LoomRenderer
import XCTest

final class ScrollValueWindowTests: DesktopTextTestCase {
    func testATSPIMovesTheVisibleScrollBar() throws {
        let environment = ProcessInfo.processInfo.environment
        let run = try XCTUnwrap(environment["LOOM_SCROLL_CASE"])
        let ack = try XCTUnwrap(environment["LOOM_SCROLL_ACK"])
        let rust = run.hasSuffix("-rust")
        XCTAssertEqual(RustHostedPage.isOn, rust)
        Desktop.followMainQueue()
        let document = try LoomCompiler.compile("""
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    Text("Start").frame(width: 180, height: 40)
                    Rect().frame(width: 180, height: 230)
                    Text("Middle").frame(width: 180, height: 40)
                    Rect().frame(width: 180, height: 330)
                }
            }.frame(width: 200, height: 100).accessibilityLabel("History")
        }
        """)
        let screen = try Screen(document: document, title: "Loom scroll test", size: CGSize(width: 400, height: 300), state: [:])
        var ready = false, settled = false
        func report(_ message: String) {
            FileHandle.standardOutput.write(Data("QA-SCROLL \(message)\n".utf8))
        }
        func observe(_ remaining: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.125) {
                let bars = screen.described.values.filter { $0.role == .scrollBar && $0.label == "History" }
                if let bar = bars.first, let range = bar.range {
                    let page = screen.hostedPage
                    let held = page?.holdsLists == true
                    let offset = held ? page?.scrollOffset?.y : LoomFocusTraversal.firstScroll(in: screen.runtime.root)?.scrollPosition
                    let fromRust = bar.owner is RustHostedPage
                    if !ready {
                        XCTAssertEqual(bars.count, 1)
                        XCTAssertTrue(bar.screen === screen && bar.enabled && bar.allowed.contains(.edit))
                        XCTAssertEqual(screen.drawsRustPage, rust)
                        XCTAssertEqual(page?.handle != nil, rust)
                        XCTAssertEqual(fromRust, run == "after-rust")
                        XCTAssertTrue(fromRust ? bar.owner === page && held : bar.owner == nil)
                        XCTAssertEqual(bar.jump, 76.0 / 540 * 100, accuracy: 0.0001)
                        XCTAssertEqual(range.value, 0)
                        XCTAssertEqual(offset, 0)
                        ready = true
                        report("ready rustPage=\(screen.drawsRustPage) rustBar=\(fromRust) holdsLists=\(held) id=\(bar.id)/\(bar.part) value=\(range.value) offset=\(offset ?? -1) step=\(bar.jump)")
                    } else if !settled {
                        let busy = !screen.scrollActions.isIdle || page?.isMoving == true
                        report("sample rustBar=\(fromRust) moving=\(busy) value=\(range.value) offset=\(offset ?? -1)")
                        if range.value != 50 || busy {
                            if remaining == 0 { return CLoomHost.loom_host_quit() }
                            observe(remaining - 1)
                            return
                        }
                        XCTAssertEqual(fromRust, run == "after-rust")
                        if fromRust { XCTAssertTrue(held) }
                        XCTAssertEqual(bars.count, 1)
                        XCTAssertEqual(offset ?? -1, 270, accuracy: 0.001)
                        settled = true
                        report("settled rustBar=\(fromRust) holdsLists=\(held) value=\(range.value) offset=\(offset ?? -1)")
                    }
                }
                if remaining == 0 || settled && FileManager.default.fileExists(atPath: ack) { return CLoomHost.loom_host_quit() }
                if !ready { CLoomHost.loom_host_redraw() }
                observe(remaining - 1)
            }
        }
        observe(240)
        XCTAssertTrue(try Desktop.run(screen, Options(["scroll.loom"])))
        XCTAssertTrue(ready)
        XCTAssertTrue(settled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ack))
    }
}
#endif
