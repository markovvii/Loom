
#if os(Linux) || os(Windows)
extension RustHostedAppMotionTests {
    private final class Timing: TestRenderWindow {
        var asks: [Double] = []
        override var isActive: Bool { true }
        override func wake(after seconds: Double) { asks.append(seconds) }
    }

    private var uncut: String { "InfiniteProgress(nil, lineWidth: 4).frame(width: 40, height: 40)" }
    private var cut: String { "ZStack { \(uncut).offset(x: 8) }.frame(width: 40, height: 40).cornerRadius(20).clip()" }

    func testHostDeadlineInAnActiveWindow() throws {
        let saved = RustHostedPage.isOn
        RustHostedPage.isOn = true
        defer { RustHostedPage.isOn = saved }
        for (kind, page) in [("arc", uncut), ("cut", cut), ("rest", "Rect().fill(\"#993300\").frame(width: 30, height: 30)")] {
            let win = Timing()
            let screen = try open(page)
            win.screen = screen
            win.perform {
                for ms in [0.0, 100.0, 350.0, 358.342, 366.683, 616.0, 624.342] {
                    win.asks = []
                    win.redraws = 0
                    screen.frame(size, scale: 1, time: 1 + ms / 1000)
                    print("CLOCK \(kind) \(ms) redraw=\(win.redraws) wakes=\(win.asks) rust=\(screen.drawsRustPage) fallback=\(String(describing: screen.fallbackReason))")
                    XCTAssertTrue(screen.drawsRustPage)
                }
            }
        }
    }

    func testArcPicturesOnFastDisplays() throws {
        for (kind, page) in [("arc", uncut), ("cut", cut)] {
            for hz in [60.0, 90.0, 120.0, 144.0] {
                var old: [UInt8] = []
                for i in 0...3 {
                    var steps: [Step] = [("start", 0.1, { _ in }), ("settle", 0.25, { _ in })]
                    for _ in 0..<i { steps.append(("next", 1.0 / hz, { _ in })) }
                    let data = try pixels(page, steps[...], rust: true)
                    let different = old.isEmpty ? 0 : zip(old, data).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
                    let fingerprint = data.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
                    print("ARCFRAME \(kind) \(Int(hz)) \(i) \(fingerprint) \(different)")
                    old = data
                }
            }
        }
    }
}
#endif
