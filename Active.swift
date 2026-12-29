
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
            screen.painter.glass.keyWindow = { true }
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

    private func movingPixels(_ page: String, _ steps: [Step]) throws -> [UInt8] {
        let saved = RustHostedPage.isOn
        RustHostedPage.isOn = true
        defer { RustHostedPage.isOn = saved }
        let win = Timing()
        return try win.perform {
            let screen = try open(page)
            win.screen = screen
            screen.painter.glass.keyWindow = { true }
            var time = 1.0
            screen.clock.uptime = { time }
            var frames = 0
            let picture = try captureData(size, 1, frame: { scale in
                screen.frame(self.size, scale: scale, time: time)
                frames += 1
            }, step: { at in
                XCTAssertTrue(screen.drawsRustPage)
                guard at < steps.count else { return false }
                time += steps[at].wait
                steps[at].act(screen)
                return true
            })
            print("DRAWN frames=\(frames) requested=\(steps.count+1) time=\(time) screen=\(screen.clock.advanced)")
            return try capturedPixels(picture, byteCount: Int(size.width * size.height) * 4) { read in
                _ = try paintedData(CGSize(width: 10, height: 10)) { _ in read() }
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
                    let data = try movingPixels(page, steps)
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
