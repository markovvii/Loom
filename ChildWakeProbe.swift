
#if os(Linux) || os(Windows)
// Append to RustHostedAppScrollTests.swift in a LOOM_NO_SWIFT_ENGINE=1 checkout.
extension RustHostedAppScrollTests {
    private final class ChildWakeWindow: TestRenderWindow {
        var delays: [Double] = []
        override func wake(after seconds: Double) { delays.append(seconds) }
        override func pace(_ seconds: Double) { delays.append(seconds) }
    }

    func testChildWakeRootControl() throws {
        try checkChildWake(embedded: false)
    }

    func testChildWakeEmbeddedPage() throws {
        try checkChildWake(embedded: true)
    }

    func testChildWakeClockProbe() throws {
        try checkChildWake(embedded: true, supplyChildWake: true)
    }

    private func checkChildWake(embedded: Bool, supplyChildWake: Bool = false) throws {
        XCTAssertTrue(RustHostedPage.rustOnly, "Build with LOOM_NO_SWIFT_ENGINE=1")
        let recorder = ChildWakeWindow()
        hold(RenderWindows.current, recorder) { RenderWindows.current = $0 }
        let window = LoomViewWindow(size: size)
        defer { withExtendedLifetime(window) {} }
        let source = """
        on liveScroll(phase, y, id, t) { emit("live", phase, y, id) }
        ScrollView { Rect().frame(width: 240, height: 600) }.scrollIndicators(false).id("feed").fillWidth().fillHeight()
        """
        let view = LoomView(document: try LoomCompiler.compile(source), frame: window.root.bounds, trust: .app)
        window.root.addSubview(view)
        let list = try XCTUnwrap(view.surface as? Screen)
        let root: Screen
        if embedded {
            let shell = try LoomCompiler.compile(#"Media("child").frame(width: 240, height: 120)"#)
            root = try Screen(document: shell, title: "ChildWake", size: size, state: [:])
            root.embedded = { $0 == "child" ? list : nil }
        } else {
            root = list
        }
        var now = 1.0, phases: [String] = [], heard: [Bool] = []
        root.clock.uptime = { now }
        list.clock.uptime = { now }
        list.hear { event, values in
            if event == "live" { phases.append(values.map(\.text).joined(separator: " ")) }
        }
        func frame(at time: Double) {
            now = time
            recorder.delays.removeAll()
            root.frame(size, scale: 1, time: time)
            XCTAssertTrue(root.drawsRustPage, root.fallbackReason ?? "")
            if embedded { XCTAssertTrue(root.nested["child"] === list) }
            XCTAssertTrue(list.drawsRustPage, list.fallbackReason ?? "")
            XCTAssertTrue(list.frameRoot === root)
            if supplyChildWake, let at = list.clock.next { recorder.delays.append(max(0, at - time)) }
            print("CHILDWAKE embedded=\(embedded) t=\(now) next=\(String(describing: list.clock.next)) root=\(String(describing: root.clock.next)) wakes=\(recorder.delays) events=\(phases) host=\(heard)")
        }
        frame(at: now)
        let feed = try XCTUnwrap(view.scrollElement(id: "feed"))
        view.addLiveScrollObserver { _, began in heard.append(began) }
        let deadline = now + list.scrollRouter.gestureTimeout
        XCTAssertTrue(list.scroll(point, dx: 0, dy: -40, precise: true))
        XCTAssertEqual(list.glideOwner?.kind, .page)
        _ = list.lift()
        frame(at: now + 1.0 / 60)
        XCTAssertEqual(phases, ["began 0 feed", "changed 40 feed"])
        XCTAssertEqual(heard, [true])
        XCTAssertTrue(list.documentLiveScroll === feed)

        // After the input frame, advance only on a wake requested by the renderer.
        let tick = 1.0 / 120
        while now < deadline && heard == [true] {
            guard let delay = recorder.delays.min(), delay.isFinite, delay <= deadline - now + 1e-8 else {
                XCTFail("No wake before gesture timeout at \(deadline), got \(recorder.delays) at \(now)")
                break
            }
            frame(at: now + max(tick, delay))
        }
        XCTAssertEqual(now, deadline, accuracy: tick + 1e-8)
        XCTAssertEqual(heard, [true, false])
        XCTAssertEqual(phases, ["began 0 feed", "changed 40 feed", "ended 40 feed"])
        XCTAssertNil(list.documentLiveScroll)

        // A later unrelated frame can expose a stranded end, or a duplicate.
        frame(at: deadline + 0.5)
        XCTAssertEqual(heard, [true, false])
        XCTAssertEqual(phases, ["began 0 feed", "changed 40 feed", "ended 40 feed"])
        XCTAssertEqual(view.visualScrollOffset(of: feed).y, 40)
    }
}
#endif
