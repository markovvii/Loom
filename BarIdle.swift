@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import XCTest

final class BarIdleTests: DesktopTextTestCase {
    override var size: CGSize { CGSize(width: 200, height: 100) }
    override var holdsClock: Bool { true }
    func testWaitingDoesNotUseTheTimeOfTheLastTurn() throws {
        hold(LoomStandardLibrary.reduceMotionOverride, false) { LoomStandardLibrary.reduceMotionOverride = $0 }
        let screen = try open("ScrollView { Rect().frame(width: 100, height: 640) }.frame(width: 200, height: 100)")
        let time = screen.clock.now + 3
        screen.frame(size, scale: 1, time: time)
        let bar = try XCTUnwrap(screen.accessNodes().first { $0.role == .scrollBar })
        screen.perform(bar, .increment, value: .nan, text: "")
        var samples = [Double]()
        for dt in [0.016, 0.045, 0.1, 0.18, 0.4, 1, 2] {
            screen.frame(size, scale: 1, time: time + dt)
            let current = try XCTUnwrap(screen.accessNodes().first { $0.role == .scrollBar })
            let amount = try XCTUnwrap(current.range?.value)
            print("BAR-IDLE rust=\(current.owner is RustHostedPage) t=\(dt) time=\(screen.clock.now) value=\(amount)")
            samples.append(Double(amount))
        }
        XCTAssertTrue(samples.contains { $0 > 0 && $0 < 14 })
        XCTAssertEqual(samples.last, 14)
    }
}
