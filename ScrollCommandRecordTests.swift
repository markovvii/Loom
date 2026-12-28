@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import XCTest

final class ScrollCommandRecordTests: ScreenTestCase {
    override var size: CGSize { CGSize(width: 200, height: 240) }

    func testScrollCommandReplay() throws {
        let env = ProcessInfo.processInfo.environment
        XCTAssertEqual(env["TG_RUST_UI"], "0")
        XCTAssertNotEqual(env["TG_RUST_ONLY"], "1")
        let folder = try XCTUnwrap(env["LOOM_SCROLL_FIXTURES"])
        let out = try XCTUnwrap(env["LOOM_SCROLL_OUT"])
        let source = try String(contentsOfFile: folder + "/scroll-commands.loom", encoding: .utf8)
        let recorded = try String(contentsOfFile: folder + "/scroll-commands.txt", encoding: .utf8)
        let lines = recorded.split(separator: "\n")
        var output = [String(try XCTUnwrap(lines.first))]
        let end = Screen.endsScrollAtRest
        let reduced = LoomStandardLibrary.reduceMotionOverride
        Screen.endsScrollAtRest = false
        defer {
            Screen.endsScrollAtRest = end
            LoomStandardLibrary.reduceMotionOverride = reduced
        }
        var steps = 0
        for line in lines.dropFirst() {
            let input = line.split(separator: "|").map(String.init)
            let id = input[0], still = input[1] == "true"
            LoomStandardLibrary.reduceMotionOverride = still
            let screen = try make(source)
            var now = 0.0
            screen.clock.uptime = { now }
            screen.frame(size, scale: 1, time: now)
            #if os(Linux) || os(Windows)
            XCTAssertFalse(screen.drawsRustPage)
            #endif
            XCTAssertEqual(screen.reducesMotion, still)
            let element = try XCTUnwrap(find(screen, id))
            var positions = [String]()
            for action in input[2].components(separatedBy: "; ") {
                let parts = action.split(separator: " ")
                let name = String(parts[0])
                let value = parts.count > 1 ? Double(parts[1]) : nil
                switch name {
                case "wait":
                    now += try XCTUnwrap(value)
                case "pull":
                    now += 0.02
                    screen.scroll(CGPoint(x: 100, y: 50), dx: 0, dy: try XCTUnwrap(value), precise: true)
                default:
                    XCTAssertTrue(screen.runtime.handle(name, value.map { [.double($0)] } ?? []))
                }
                screen.frame(size, scale: 1, time: now)
                positions.append(String(Double(element.scrollOffset.x + element.scrollOffset.y)))
                steps += 1
            }
            output.append((Array(input.prefix(3)) + [positions.joined(separator: " ")]).joined(separator: "|"))
        }
        try (output.joined(separator: "\n") + "\n").write(toFile: out + "/scroll-commands.txt", atomically: true, encoding: .utf8)
        print("Recorded \(lines.count - 1) scroll commands with \(steps) steps on a Swift Screen")
    }
}
