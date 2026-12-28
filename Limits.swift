#if os(Linux) || os(Windows)
@testable import LoomDesktop
@testable import LoomRenderer
import Foundation
import LoomCompiler
import LoomCore
import XCTest

final class LastLineProbeTests: DesktopTextTestCase {
    let win = TestRenderWindow()
    func testWhenTheLastLineIsNotShown() throws {
        let cases = [
            ("plain", #"Text("Hello\nsecret").lineLimit(1)"#, false),
            ("below", #"Text(spans: [["text": "Hello\n"], ["text": "secret", "spoiler": true]]).lineLimit(1)"#, false),
            ("second", #"Text(spans: [["text": "Hello\n"], ["text": "secret", "spoiler": true]]).lineLimit(2)"#, true),
            ("first", #"Text(spans: [["text": "Hello", "spoiler": true], ["text": "\nsecret"]]).lineLimit(1)"#, true),
            ("leading", #"Text(spans: [["text": "First\nSecond\n"], ["text": "secret", "spoiler": true]]).lineLimit(2)"#, false),
            ("middle", #"Text(spans: [["text": "First\n"], ["text": "secret", "spoiler": true], ["text": "\nLast"]]).lineLimit(2)"#, true),
            ("mixed", #"Text(spans: [["text": "||first||\n"], ["text": "later", "spoiler": true]]).markdown("rich").lineLimit(1)"#, true),
            ("narrow", #"Text(spans: [["text": "First text is quite long and its last several words will wrap. "], ["text": "secret", "spoiler": true]]).frame(width: 92).lineLimit(1)"#, false),
            ("markdown", #"Text("Hello\n||later||").markdown("rich").lineLimit(1)"#, false),
        ]
        let rust = try XCTUnwrap(Bool(ProcessInfo.processInfo.environment["LOOM_EXPECT_RUST"] ?? ""))
        let phase = try XCTUnwrap(ProcessInfo.processInfo.environment["LOOM_PHASE"])
        let folder = try XCTUnwrap(ProcessInfo.processInfo.environment["LOOM_PROOF"])
        XCTAssertEqual(RustHostedPage.isOn, rust)
        let saved = RenderWindows.parts
        defer { RenderWindows.parts = saved }
        for (id, source, requested) in cases {
            var pictures = [Data](), wakeCount = 0, sampled = 0
            let screen = try make(source)
            screen.clock.uptime = { [unowned self] in time }
            screen.painter.glass.keyWindow = { true }
            screen.painter.isActive = { true }
            for i in 0..<18 {
                time = 2.0 + Double(i) / 30.0
                win.wake = nil
                win.redraws = 0
                RenderWindows.parts = [:]
                var moving = false, next = Double.infinity, host = false, parts = 0
                let pixels = try captureData(size, frame: { [unowned self] scale in
                    win.perform {
                        screen.frame(size, scale: scale, time: time)
                        XCTAssertEqual(screen.drawsRustPage, rust, id)
                        XCTAssertEqual(screen.hostedPage?.handle != nil, rust, id)
                        if let held = screen.hostedPage {
                            XCTAssertTrue(held.readMotion())
                            moving = held.isMoving
                            next = held.deadline - time
                        } else {
                            parts = RenderWindows.parts[win.id]?.count ?? 0
                            next = min(screen.painter.wake ?? .infinity, screen.painter.paced ?? .infinity)
                        }
                        host = parts > 0 || moving || next.isFinite || win.wake != nil || win.redraws > 0
                    }
                })
                if i < 2 { continue }
                if host { wakeCount += 1 }
                sampled += 1
                pictures.append(pixels)
                if i == 2 { print("QA sample \(id) rust=\(rust) next=\(next) moving=\(moving) parts=\(parts) wake=\(String(describing: win.wake)) redraw=\(win.redraws)") }
            }
            let changes = zip(pictures.dropFirst(), pictures).filter { $0 != $1 }.count
            print("QA turns \(id) rust=\(rust) asks=\(wakeCount)/\(sampled) changed=\(changes)/\(pictures.count - 1) expected=\(requested)")
            if !requested { XCTAssertEqual(changes, 0, id) }
            let lower = ["below", "leading", "markdown"].contains(id)
            let active = requested || id == "narrow" || (lower && rust && phase == "before")
            XCTAssertEqual(wakeCount, active ? sampled : 0, id)
            if let data = pictures.first, !requested {
                let name = "\(phase)-\(rust ? 1 : 0)-\(id).png"
                try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
            }
            if requested { XCTAssertGreaterThan(changes, 0, id) }
        }
    }
}
#endif
