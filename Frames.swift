
#if os(Linux) || os(Windows)
extension RustHostedAppScrollTests {
    private func checkObserved(_ label: String, _ source: String, _ expected: [String]?, observer: Bool = true,
                               _ perform: (LoomView, Screen, (Double) -> Void) throws -> Void) throws {
        func capture(_ rust: Bool) throws -> ([String], [String]) {
            RustHostedPage.isOn = rust
            defer { RustHostedPage.isOn = true }
            let window = LoomViewWindow(size: size)
            let view = LoomView(document: try LoomCompiler.compile(source), frame: window.root.bounds, trust: .app)
            window.root.addSubview(view)
            let screen = try XCTUnwrap(view.surface as? Screen)
            var now = 1.0, document: [String] = [], parent: [String] = []
            screen.clock.uptime = { now }
            screen.hear { event, values in
                if event == "live" { document.append(values.map(\.text).joined(separator: " ")) }
            }
            func frame(_ time: Double) {
                now = time
                screen.frame(size, scale: 1, time: now)
                XCTAssertEqual(screen.drawsRustPage, rust, "\(label) \(time) \(screen.fallbackReason ?? "-")")
            }
            frame(1)
            if observer {
                view.addLiveScrollObserver { item, began in
                    parent.append("\(item.style.id) \(began ? "began" : "ended")")
                }
            }
            if rust { XCTAssertTrue(screen.usesRustWheel) }
            try withExtendedLifetime(window) { try perform(view, screen, frame) }
            XCTAssertEqual(screen.drawsRustPage, rust, "\(label): \(screen.fallbackReason ?? "-")")
            print("OBSERVED \(label) rust=\(rust) events=\(document) listeners=\(parent)")
            return (document, parent)
        }
        let swift = try capture(false)
        if let expected { XCTAssertEqual(swift.0, expected, "\(label) reference") }
        let rust = try capture(true)
        XCTAssertEqual(rust.0, swift.0, "\(label) document")
        XCTAssertEqual(rust.1, swift.1, "\(label) observer")
    }

    private var reportEvent: String { "on liveScroll(phase, y, id, t) { emit(\"live\", phase, y, id) }\n" }
    private var observedList: String { "ScrollView { Rect().frame(width: 240, height: 600) }.id(\"feed\").fillWidth().fillHeight()" }

    func testObserverListWheelAndTrackpad() throws {
        try checkObserved("wheel", reportEvent + observedList, ["began 0 feed", "changed 40 feed", "changed 80 feed", "ended 80 feed", "began 80 feed", "changed 100 feed", "ended 100 feed"]) { _, screen, frame in
            screen.scroll(point, dx: 0, dy: -40, precise: false)
            frame(1.015625)
            screen.scroll(point, dx: 0, dy: -40, precise: false)
            frame(1.03125)
            screen.scroll(point, dx: 0, dy: -20, precise: true)
            frame(1.5)
            frame(2)
        }
    }

    func testObserverListHostAlone() throws {
        try checkObserved("host", observedList, []) { view, screen, frame in
            let feed = try XCTUnwrap(view.scrollElement(id: "feed"))
            screen.scroll(point, dx: 0, dy: -20, precise: true)
            screen.scroll(point, dx: 0, dy: -20, precise: true)
            _ = screen.lift()
            XCTAssertTrue(screen.glide(point, dx: 0, dy: -15))
            XCTAssertEqual(view.animatedScrollOffset(of: feed), 55)
            view.scrollByUser(feed, by: 30)
            frame(1.5)
        }
    }

    func testObserverListNestedHandoff() throws {
        try checkObserved("nested", reportEvent + """
        ScrollView { VStack(spacing: 0) {
            ScrollView { Rect().frame(width: 240, height: 160) }.id("inner").frame(width: 240, height: 100)
            Rect().frame(width: 240, height: 600)
        } }.id("outer").fillWidth().fillHeight()
        """, ["began 0 inner", "changed 20 inner", "changed 60 inner", "ended 60 inner", "began 0 outer", "changed 30 outer", "changed 40 outer", "ended 40 outer"]) { view, screen, frame in
            screen.scroll(point, dx: 0, dy: -20, precise: true)
            screen.scroll(point, dx: 0, dy: -70, precise: true)
            _ = screen.lift()
            XCTAssertTrue(screen.glide(point, dx: 0, dy: -10))
            let outer = try XCTUnwrap(view.scrollElement(id: "outer"))
            XCTAssertEqual(view.animatedScrollOffset(of: outer), 40)
            frame(1.5)
            frame(2)
        }
    }

    func testObserverListBeginResize() throws {
        try checkObserved("resize", """
        state tall = true
        on liveScroll(phase, y) {
            if phase == "began" { tall = false }
            emit("live", phase, y)
        }
        ScrollView { Rect().frame(width: 240, height: tall ? 600 : 140) }.id("feed").fillWidth().fillHeight()
        """, ["began 0", "changed 20", "ended 20"], observer: false) { _, screen, frame in
            screen.scroll(point, dx: 0, dy: -50, precise: true)
            frame(1.5)
            frame(2)
            XCTAssertEqual(screen.runtime.value(of: "tall"), .bool(false))
        }
    }

    func testObserverListKeyedSiblings() throws {
        try checkObserved("keyed", reportEvent + """
        HStack(spacing: 0) {
            for i in [7, 42] key i {
                ScrollView { Rect().frame(width: 120, height: 600) }.frame(width: 120, height: 120).id("feed" + str(i))
            }
        }
        """, ["began 0 feed42", "changed 25 feed42", "ended 25 feed42", "began 0 feed7", "changed 10 feed7", "ended 10 feed7"]) { _, screen, frame in
            screen.scroll(point, dx: 0, dy: -25, precise: true)
            frame(1.5)
            screen.scroll(CGPoint(x: 45, y: 30), dx: 0, dy: -10, precise: true)
            frame(2)
        }
    }

    func testObserverListStopsAtEdge() throws {
        try checkObserved("edge", reportEvent + observedList, ["began 0 feed", "changed 465 feed", "changed 480 feed", "ended 480 feed"]) { _, screen, _ in
            screen.scroll(point, dx: 0, dy: -465, precise: true)
            _ = screen.lift()
            XCTAssertFalse(screen.glide(point, dx: 0, dy: -25))
        }
    }

    func testObserverListActionAlone() throws {
        try checkObserved("action", "import scroll\n" + reportEvent + "on jump() { scroll.toOffset(\"feed\", 300, false) }\n" + observedList, []) { _, screen, frame in
            _ = screen.send("jump")
            frame(1.5)
            frame(2)
        }
    }

    func testObserverListActionBetweenSteps() throws {
        try checkObserved("jump", "import scroll\n" + reportEvent + "on jump() { scroll.toOffset(\"feed\", 300, false) }\n" + observedList, ["began 0 feed", "changed 20 feed", "changed 300 feed", "ended 300 feed"]) { _, screen, frame in
            screen.scroll(point, dx: 0, dy: -20, precise: true)
            _ = screen.send("jump")
            frame(1.5)
            frame(2)
        }
    }
    func testObserverListResizeAfterRest() throws {
        try checkObserved("next resize", """
        state tall = true
        on liveScroll(phase, y) {
            if phase == "began" && y > 0 { tall = false }
            emit("live", phase, y)
        }
        ScrollView { Rect().frame(width: 240, height: tall ? 600 : 180) }.id("feed").fillWidth().fillHeight()
        """, ["began 0", "changed 100", "ended 100", "began 100", "changed 40", "ended 40"]) { view, screen, frame in
            screen.scroll(point, dx: 0, dy: -100, precise: true)
            frame(1.5)
            frame(2)
            screen.scroll(point, dx: 0, dy: 20, precise: true)
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            for time in [2.0625, 2.5, 3.0] {
                frame(time)
                print("SHRINK rust=\(screen.drawsRustPage) t=\(time) y=\(item.scrollPosition) animated=\(view.animatedScrollOffset(of: item))")
                XCTAssertEqual(view.animatedScrollOffset(of: item), 40)
            }
        }
    }

    func testObserverListWhileTheKeyOrLayoutMovesTheFeed() throws {
        for (name, offset) in [("key", 480), ("layout", 10)] {
            try checkObserved("frame " + name, """
            state tall = true
            state seen = 0.0
            on liveScroll(phase, y, id, t) {
                seen = y
                emit("live", phase, y, id)
            }
            ScrollView { Rect().frame(width: 240, height: tall ? 600 : 130).opacity(seen > 0 ? 1 : 0.5) }.id("feed").fillWidth().fillHeight()
            """, ["began 0 feed", "changed 20 feed", "changed \(offset) feed", "ended \(offset) feed"]) { view, screen, frame in
                screen.scroll(point, dx: 0, dy: -20, precise: true)
                if name == "key" { screen.key("end", modifiers: 32) }
                else { screen.change(0) { $0.set("tall", .bool(false)) } }
                let item = try XCTUnwrap(view.scrollElement(id: "feed"))
                for time in [1.125, 1.5, 2.0] {
                    frame(time)
                    let seen = screen.runtime.value(of: "seen")?.asDouble
                    print("DURING \(name) rust=\(screen.drawsRustPage) t=\(time) seen=\(String(describing: seen)) pending=\(screen.runtime.hasPendingChanges) y=\(item.scrollPosition) animated=\(view.animatedScrollOffset(of: item))")
                    XCTAssertEqual(seen, Double(offset))
                    XCTAssertFalse(screen.runtime.hasPendingChanges)
                    XCTAssertEqual(view.animatedScrollOffset(of: item), CGFloat(offset))
                }
            }
        }
    }
}
#endif
