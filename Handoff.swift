
#if os(Linux) || os(Windows)
import Foundation
import Dispatch

// Append to RustHostedAppScrollTests.swift in the temporary diagnostic checkout.
extension RustHostedAppScrollTests {
    private var reportEvent: String { "on liveScroll(phase, y, id, t) { emit(\"live\", phase, y, id) }\n" }
    private var observedList: String { "ScrollView { Rect().frame(width: 240, height: 600) }.id(\"feed\").fillWidth().fillHeight()" }
    private var feedGesture: [String] { ["feed began", "feed ended"] }

    private func checkObserved(_ label: String, _ source: String, _ expected: [String],
                               listeners: [String], observe: Bool = true, rollWheel: Bool = false,
                               _ perform: (LoomView, Screen, (Double) -> Void) throws -> Void) throws {
        // The suite's setUp enables Rust by default. Honor the driver's per-process selection.
        let selector = try XCTUnwrap(ProcessInfo.processInfo.environment["TG_RUST_UI_PAGES"])
        XCTAssertTrue(selector == "0" || selector == "1")
        let rust = selector == "1", previous = RustHostedPage.isOn
        RustHostedPage.isOn = rust
        defer { RustHostedPage.isOn = previous }
        let window = LoomViewWindow(size: size)
        let view = LoomView(document: try LoomCompiler.compile(source), frame: window.root.bounds, trust: .app)
        window.root.addSubview(view)
        let screen = try XCTUnwrap(view.surface as? Screen)
        var now = 1.0, events: [String] = [], heard: [String] = [], routes: [String] = []
        screen.clock.uptime = { now }
        screen.hear { event, values in
            if event == "stretch" { print("PULL_EVENT " + values.map(\.text).joined(separator: " ")) }
            if event == "live" { events.append(values.map(\.text).joined(separator: " ")) }
        }
        func frame(_ time: Double) {
            now = (label == "wheel moved its first pixel during a frame" && time == 1.005 || label == "wheel finished in one frame" && time == 1.18) ? 1.003 : time
            if rollWheel { _ = screen.rollWheel() }
            screen.frame(size, scale: 1, time: time)
            let reason = screen.fallbackReason
            let route = screen.drawsRustPage ? "rust" : reason.map { "fallback(\($0))" } ?? "swift"
            routes.append("\(time)=\(route)")
            XCTAssertEqual(screen.drawsRustPage, rust, "\(label) \(time) \(route)")
            if rust { XCTAssertNil(reason) }
        }
        frame(1)
        if observe {
            view.addLiveScrollObserver { item, began in
                heard.append("\(item.style.id) \(began ? "began" : "ended")")
            }
        }
        if rust { XCTAssertTrue(screen.usesRustWheel) }
        try withExtendedLifetime(window) { try perform(view, screen, frame) }
        XCTAssertEqual(screen.drawsRustPage, rust, "\(label) final route")
        print("OBSERVER \(label) rust=\(rust) events=\(events) listeners=\(heard) routes=\(routes)")
        XCTAssertEqual(events, expected, "\(label) document")
        XCTAssertEqual(heard, listeners, "\(label) host")
    }

    private func wheel(_ screen: Screen, _ dy: Double, at location: CGPoint? = nil, precise: Bool = true) {
        let rust = screen.drawsRustPage
        XCTAssertTrue(screen.scroll(location ?? point, dx: 0, dy: dy, precise: precise))
        XCTAssertEqual(screen.glideOwner?.kind, rust ? .page : .scroll)
    }

    private func checkPosition(_ view: LoomView, _ screen: Screen, _ item: Element, _ expected: CGFloat, settled: Bool) {
        let shown = view.visualScrollOffset(of: item).y
        let native = screen.drawsRustPage ? screen.hostedPage?.scrollOffsets(of: item)?.shown.y : nil
        print("POSITION \(item.style.id) rust=\(screen.drawsRustPage) t=\(screen.clock.now) model=\(item.scrollPosition) shown=\(shown) native=\(String(describing: native))")
        XCTAssertEqual(item.scrollPosition, expected)
        XCTAssertEqual(shown, expected)
        XCTAssertFalse(view.isGliding(item))
        XCTAssertNil(view.animatedScrollOffset(of: item))
        if settled, screen.drawsRustPage { XCTAssertEqual(native, expected) }
    }

    func testObserverListWheelAndTrackpad() throws {
        try checkObserved("wheel", reportEvent + observedList, [
            "began 0 feed", "changed 40 feed", "changed 80 feed", "ended 80 feed",
            "began 80 feed", "changed 100 feed", "ended 100 feed"
        ], listeners: feedGesture) { _, screen, frame in
            wheel(screen, -40, precise: false)
            frame(1.015625)
            wheel(screen, -40, precise: false)
            frame(1.03125)
            wheel(screen, -20)
            frame(1.5)
            frame(2)
        }
    }

    func testObserverListWheelTiming() throws {
        let source = "on liveScroll(phase, y, id, t) { emit(\"live\", phase, y, id, t) }\n" + observedList
        try checkObserved("timing", source, ["began 0 feed 1", "changed 40 feed 1", "ended 40 feed 1.125"],
                          listeners: []) { _, screen, frame in
            wheel(screen, -40, precise: false)
            frame(1.0625)
            frame(1.125)
            frame(2)
        }
    }

    func testObserverListHostAlone() throws {
        try checkObserved("host", observedList, [], listeners: feedGesture) { view, screen, frame in
            let feed = try XCTUnwrap(view.scrollElement(id: "feed"))
            wheel(screen, -20)
            wheel(screen, -20)
            _ = screen.lift()
            XCTAssertTrue(screen.glide(point, dx: 0, dy: -15))
            XCTAssertTrue(view.isGliding(feed))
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
        """, [
            "began 0 inner", "changed 20 inner", "changed 60 inner", "ended 60 inner",
            "began 0 outer", "changed 30 outer", "changed 40 outer", "ended 40 outer"
        ], listeners: ["inner began", "inner ended", "outer began", "outer ended"]) { view, screen, frame in
            wheel(screen, -20)
            wheel(screen, -70)
            _ = screen.lift()
            XCTAssertTrue(screen.glide(point, dx: 0, dy: -10))
            let outer = try XCTUnwrap(view.scrollElement(id: "outer"))
            XCTAssertTrue(view.isGliding(outer))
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
        """, ["began 0", "changed 20", "ended 20"], listeners: [], observe: false) { view, screen, frame in
            wheel(screen, -50)
            frame(1.5)
            frame(2)
            XCTAssertEqual(screen.runtime.value(of: "tall"), .bool(false))
            checkPosition(view, screen, try XCTUnwrap(view.scrollElement(id: "feed")), 20, settled: true)
        }
    }

    func testObserverListKeyedSiblings() throws {
        try checkObserved("keyed", reportEvent + """
        HStack(spacing: 0) {
            for i in [7, 42] key i {
                ScrollView { Rect().frame(width: 120, height: 600) }.frame(width: 120, height: 120).id("feed" + str(i))
            }
        }
        """, [
            "began 0 feed42", "changed 25 feed42", "ended 25 feed42",
            "began 0 feed7", "changed 10 feed7", "ended 10 feed7"
        ], listeners: ["feed42 began", "feed42 ended", "feed7 began", "feed7 ended"]) { _, screen, frame in
            wheel(screen, -25)
            frame(1.5)
            wheel(screen, -10, at: CGPoint(x: 45, y: 30))
            frame(2)
        }
    }

    func testObserverListStopsAtEdge() throws {
        try checkObserved("edge", reportEvent + observedList, [
            "began 0 feed", "changed 465 feed", "changed 480 feed", "ended 480 feed"
        ], listeners: feedGesture) { _, screen, _ in
            wheel(screen, -465)
            _ = screen.lift()
            XCTAssertFalse(screen.glide(point, dx: 0, dy: -25))
        }
    }

    private func checkJump(gesture: Bool, command: Bool) throws {
        let source = command ? "import scroll\non jump() { scroll.toOffset(\"feed\", 300, false) }\n" : ""
        // The native view's explicit jump stops the gesture synchronously; a document request settles in the following frame.
        let expected = !gesture ? [] : command
            ? ["began 0 feed", "changed 20 feed", "changed 300 feed", "ended 300 feed"]
            : ["began 0 feed", "changed 20 feed", "ended 20 feed"]
        let label = (command ? "command" : "view") + (gesture ? " during gesture" : " alone")
        try checkObserved(label, source + reportEvent + observedList, expected, listeners: gesture ? feedGesture : []) { view, screen, frame in
            if gesture { wheel(screen, -20) }
            if command { XCTAssertTrue(screen.send("jump")) }
            else {
                XCTAssertTrue(view.scroll(id: "feed", toOffset: 300, animated: false))
                XCTAssertNil(screen.documentLiveScroll)
            }
            frame(1.5)
            checkPosition(view, screen, try XCTUnwrap(view.scrollElement(id: "feed")), 300, settled: false)
            frame(2)
            checkPosition(view, screen, try XCTUnwrap(view.scrollElement(id: "feed")), 300, settled: true)
        }
    }

    func testObserverListActionAlone() throws {
        try checkJump(gesture: false, command: true)
    }

    func testObserverListActionBetweenSteps() throws {
        try checkJump(gesture: true, command: true)
    }

    func testObserverListViewJumpAlone() throws {
        try checkJump(gesture: false, command: false)
    }

    func testObserverListViewJumpDuringGesture() throws {
        try checkJump(gesture: true, command: false)
    }

    func testObserverListResizeAfterRest() throws {
        try checkObserved("next resize", """
        state tall = true
        on liveScroll(phase, y) {
            if phase == "began" && y > 0 { tall = false }
            emit("live", phase, y)
        }
        ScrollView { Rect().frame(width: 240, height: tall ? 600 : 180) }.id("feed").fillWidth().fillHeight()
        """, ["began 0", "changed 100", "ended 100", "began 100", "changed 40", "ended 40"],
                          listeners: feedGesture + feedGesture) { view, screen, frame in
            wheel(screen, -100)
            frame(1.5)
            frame(2)
            wheel(screen, 20)
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            for time in [2.0625, 2.5, 3.0] {
                frame(time)
                checkPosition(view, screen, item, 40, settled: time == 3)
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
            """, ["began 0 feed", "changed 20 feed", "changed \(offset) feed", "ended \(offset) feed"],
                              listeners: feedGesture) { view, screen, frame in
                wheel(screen, -20)
                if name == "key" { screen.key("end", modifiers: 32) }
                else { screen.change(0) { $0.set("tall", .bool(false)) } }
                let item = try XCTUnwrap(view.scrollElement(id: "feed"))
                for time in [1.125, 1.5, 2.0] {
                    frame(time)
                    XCTAssertEqual(screen.runtime.value(of: "seen")?.asDouble, Double(offset))
                    XCTAssertFalse(screen.runtime.hasPendingChanges)
                    checkPosition(view, screen, item, CGFloat(offset), settled: time == 2)
                }
            }
        }
    }
    func testObserverListReplacedBetweenGestures() throws {
        try checkObserved("detached", observedList, [], listeners: [], observe: false) { view, screen, frame in
            var first: [Bool] = [], second: [Bool] = []
            let token = view.addLiveScrollObserver { _, began in first.append(began) }
            wheel(screen, -20)
            XCTAssertNotNil(screen.documentLiveScroll)
            view.removeLiveScrollObserver(token)
            _ = screen.lift()
            frame(1.5)
            XCTAssertNil(screen.documentLiveScroll)
            view.addLiveScrollObserver { _, began in second.append(began) }
            wheel(screen, -20)
            _ = screen.lift()
            frame(2.0)
            XCTAssertEqual(first, [true])
            XCTAssertEqual(second, [true, false])
            XCTAssertNil(screen.documentLiveScroll)
            checkPosition(view, screen, try XCTUnwrap(view.scrollElement(id: "feed")), 40, settled: true)
            print("OBS-REPLACED first=\(first) second=\(second)")
        }
    }

    func testObserverListInTheCallback() throws {
        for jump in [false, true] {
            try checkObserved("callback \(jump)", observedList, [], listeners: [], observe: false) { view, screen, frame in
                var started = 0, ended = 0
                let token = view.addLiveScrollObserver { element, begins in
                    let shown = view.visualScrollOffset(of: element).y
                    let touched = view.isScrollTouched(element)
                    print("OBS-CALLBACK start=\(begins) jump=\(jump) touched=\(touched) model=\(element.scrollPosition) shown=\(shown)")
                    if begins {
                        started += 1
                        XCTAssertTrue(touched)
                        XCTAssertEqual(element.scrollPosition, 0)
                        XCTAssertEqual(shown, 0)
                        if jump { view.scroll(element, toOffset: 300, animated: false) }
                    } else { ended += 1 }
                }
                let item = try XCTUnwrap(view.scrollElement(id: "feed"))
                XCTAssertTrue(screen.scroll(point, dx: 0, dy: -20, precise: true))
                print("OBS-DELIVERED jump=\(jump) touched=\(view.isScrollTouched(item)) model=\(item.scrollPosition) shown=\(view.visualScrollOffset(of: item).y)")
                XCTAssertEqual(item.scrollPosition, jump ? 320 : 20)
                _ = screen.lift()
                frame(1.25)
                frame(1.5)
                XCTAssertEqual(started, 1)
                XCTAssertEqual(ended, 1)
                XCTAssertNil(screen.documentLiveScroll)
                checkPosition(view, screen, item, jump ? 320 : 20, settled: true)
                view.removeLiveScrollObserver(token)
            }
        }
    }

    func testObserverListMomentumAfterLift() throws {
        try checkObserved("touch after lift", observedList, [], listeners: feedGesture) { view, screen, frame in
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            wheel(screen, -15)
            XCTAssertTrue(view.isScrollTouched(item))
            _ = screen.lift()
            XCTAssertFalse(view.isScrollTouched(item))
            XCTAssertTrue(screen.glide(point, dx: 0, dy: -15))
            XCTAssertFalse(view.isScrollTouched(item))
            frame(1.625)
            frame(2)
            XCTAssertFalse(view.isScrollTouched(item))
            XCTAssertNil(screen.documentLiveScroll)
        }
    }

    func testObserverListHandoffCallback() throws {
        for dy in [70.0,90.0] {
            let first = dy == 70 ? ["changed 20 inner"] : []
            try checkObserved("nested edit \(dy)", reportEvent + """
            ScrollView { VStack(spacing: 0) {
                ScrollView { Rect().frame(width: 240, height: 160) }.id("inner").frame(width: 240, height: 100)
                Rect().frame(width: 240, height: 600)
            } }.id("outer").fillWidth().fillHeight()
            """, ["began 0 inner"] + first + [
                "changed 60 inner", "ended 60 inner", "began 100 outer", "changed 130 outer", "ended 130 outer"
            ], listeners: ["inner began", "inner ended", "outer began", "outer ended"]) { view, screen, frame in
                let outer = try XCTUnwrap(view.scrollElement(id: "outer"))
                let id = view.addLiveScrollObserver { item, began in
                    print("HANDOFF \(item.style.id) \(began) \(outer.scrollPosition) \(view.visualScrollOffset(of: outer).y)")
                    if item.style.id == "inner" {
                        if began { XCTAssertEqual(outer.scrollPosition, 0) }
                        else { view.scroll(outer, toOffset: 100, animated: false) }
                    }
                }
                if dy == 70 { wheel(screen, -20) }
                wheel(screen, -dy)
                _ = screen.lift()
                frame(1.5)
                frame(2)
                XCTAssertEqual(outer.scrollPosition, 130)
                view.removeLiveScrollObserver(id)
            }
        }
    }

    func testObserverListCancelInBegan() throws {
        try checkObserved("cancel in began", observedList, [], listeners: feedGesture) { view, screen, frame in
            var fired = false
            let id = view.addLiveScrollObserver { _, began in
                if began && !fired { fired = true; screen.cancelScroll() }
            }
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            _ = screen.scroll(point, dx: 0, dy: -20, precise: true)
            print("CANCEL touched=\(view.isScrollTouched(item)) active=\(screen.documentLiveScroll != nil) offset=\(item.scrollPosition)")
            XCTAssertTrue(fired)
            XCTAssertFalse(view.isScrollTouched(item))
            XCTAssertNil(screen.documentLiveScroll)
            frame(1.5)
            frame(2)
            checkPosition(view, screen, item, 20, settled: true)
            view.removeLiveScrollObserver(id)
        }
    }

    func testObserverListDesktopWheelWithALateFrame() throws {
        let saved = Screen.rollsWheel
        Screen.rollsWheel = true
        defer { Screen.rollsWheel = saved }
        let source = """
        on liveScroll(phase, y, id, t) {
            if phase != "changed" { emit("live", phase, y, id) }
        }
        """ + "\n" + observedList
        try checkObserved("rolling wheel", source, ["began 0 feed", "ended 120 feed"],
                          listeners: [], rollWheel: true) { view, screen, frame in
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -120, precise: false))
            for time in [1.125, 1.15, 1.175, 1.5, 1.75] {
                frame(time)
                print("ROLL \(time) \(item.scrollPosition) \(screen.documentLiveScroll != nil)")
            }
            XCTAssertEqual(item.scrollPosition, 120)
            XCTAssertNil(screen.documentLiveScroll)
        }
    }

    func testObserverListNotchesAtTheEndOfARoll() throws {
        let saved = Screen.rollsWheel
        Screen.rollsWheel = true
        defer { Screen.rollsWheel = saved }
        let source = """
        on liveScroll(phase, y, id, t) {
            if phase != "changed" { emit("live", phase, y, id) }
        }
        """ + "\n" + observedList
        try checkObserved("two consecutive wheel rolls", source, ["began 0 feed", "ended 160 feed"],
                          listeners: [], rollWheel: true) { view, screen, frame in
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -120, precise: false))
            for time in [1.125, 1.15, 1.175, 1.5] {
                frame(time)
                print("ROLL \(time) \(item.scrollPosition) \(screen.documentLiveScroll != nil)")
            }
            XCTAssertEqual(item.scrollPosition, 120)
            XCTAssertNotNil(screen.documentLiveScroll)
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -40, precise: false))
            for time in [1.525, 1.625, 1.85, 2.20, 2.45] { frame(time) }
            XCTAssertEqual(item.scrollPosition, 160)
            XCTAssertNil(screen.documentLiveScroll)
        }
    }

    func testObserverListTinyNotch() throws {
        let saved = Screen.rollsWheel
        Screen.rollsWheel = true
        defer { Screen.rollsWheel = saved }
        let source = """
        on liveScroll(phase, y, id, t) {
            if phase != "changed" { emit("live", phase, y, id) }
        }
        """ + "\n" + observedList
        try checkObserved("small movement", source, ["began 0 feed", "ended 8 feed"],
                          listeners: [], rollWheel: true) { view, screen, frame in
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -8, precise: false))
            for time in [1.125, 1.15, 1.175, 1.5, 1.75] {
                frame(time)
                print("ROLL \(time) \(item.scrollPosition) \(screen.documentLiveScroll != nil)")
            }
            XCTAssertEqual(item.scrollPosition, 8)
            XCTAssertNil(screen.documentLiveScroll)
        }
    }

    func testObserverListFirstPixelInTheFrame() throws {
        let saved = Screen.rollsWheel
        Screen.rollsWheel = true
        defer { Screen.rollsWheel = saved }
        let source = """
        on liveScroll(phase, y, id, t) {
            if phase != "changed" { emit("live", phase, y, id) }
        }
        """ + "\n" + observedList
        try checkObserved("wheel moved its first pixel during a frame", source, ["began 0 feed", "ended 8 feed"],
                          listeners: [], rollWheel: true) { view, screen, frame in
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -8, precise: false))
            for time in [1.005, 1.060, 1.125, 1.180, 1.5, 1.75] {
                frame(time)
                print("ROLL \(time) \(item.scrollPosition) \(screen.documentLiveScroll != nil)")
            }
            XCTAssertEqual(item.scrollPosition, 8)
            XCTAssertNil(screen.documentLiveScroll)
        }
    }

    func testObserverListLastPixelInTheFrame() throws {
        let saved = Screen.rollsWheel
        Screen.rollsWheel = true
        defer { Screen.rollsWheel = saved }
        let source = """
        on liveScroll(phase, y, id, t) {
            if phase != "changed" { emit("live", phase, y, id) }
        }
        """ + "\n" + observedList
        try checkObserved("wheel finished in one frame", source, ["began 0 feed", "ended 8 feed"],
                          listeners: [], rollWheel: true) { view, screen, frame in
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -8, precise: false))
            for time in [1.18, 1.34, 1.5, 1.75] {
                frame(time)
                print("ROLL \(time) \(item.scrollPosition) \(screen.documentLiveScroll != nil)")
            }
            XCTAssertEqual(item.scrollPosition, 8)
            XCTAssertNil(screen.documentLiveScroll)
        }
    }

    func testObserverListKeepsTheNativeStretch() throws {
        for (dy, name) in [(-120.0, "bottom"), (120.0, "top")] {
            let short = observedList.replacingOccurrences(of: "height: 600", with: "height: 128")
                .replacingOccurrences(of: ".id(", with: ".elastic(\"both\").id(")
            var seen: [CGFloat] = []
            for listen in [false, true] {
                try checkObserved("pull " + name, short, [], listeners: listen ? ["feed began"] : [], observe: listen) { view, screen, frame in
                    let item = try XCTUnwrap(view.scrollElement(id: "feed"))
                    _ = screen.scroll(point, dx: 0, dy: dy, precise: true)
                    let shown = view.visualScrollOffset(of: item).y
                    let native = screen.drawsRustPage ? screen.hostedPage?.scrollOffsets(of: item)?.shown.y : nil
                    let model = item.scrollPosition
                    frame(1.015)
                    let next = view.visualScrollOffset(of: item).y
                    print("STRETCH \(name) listen=\(listen) y=\(model) shown=\(shown) native=\(String(describing: native)) next=\(next)")
                    let values = [shown, native ?? shown, next]
                    if listen {
                        XCTAssertEqual(values, seen)
                        XCTAssertEqual(model, seen[0])
                    } else { seen = values }
                }
            }
            let source = "on liveScroll(phase, y, id, t) { emit(\"stretch\", phase, y, id) }\n" + short
            try checkObserved("pull events " + name, source, [], listeners: [], observe: false) { view, screen, frame in
                let item = try XCTUnwrap(view.scrollElement(id: "feed"))
                _ = screen.scroll(point, dx: 0, dy: dy, precise: true)
                let shown = view.visualScrollOffset(of: item).y
                print("STRETCH handler \(name) y=\(item.scrollPosition) shown=\(shown)")
                XCTAssertEqual(shown, seen[0])
            }
        }
    }

    func testObserverListLastEightPoints() throws {
        let saved = Screen.rollsWheel
        Screen.rollsWheel = true
        defer { Screen.rollsWheel = saved }
        let source = """
        on liveScroll(phase, y, id, t) {
            if phase != "changed" { emit("live", phase, y, id) }
        }
        """ + "\n" + observedList.replacingOccurrences(of: "height: 600", with: "height: 128")
        try checkObserved("near end", source, ["began 0 feed", "ended 8 feed"],
                          listeners: [], rollWheel: true) { view, screen, frame in
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -120, precise: false))
            for time in [1.125, 1.15, 1.175, 1.5, 1.75] {
                frame(time)
                print("ROLL \(time) \(item.scrollPosition) \(screen.documentLiveScroll != nil)")
            }
            XCTAssertEqual(item.scrollPosition, 8)
            XCTAssertNil(screen.documentLiveScroll)
        }
    }

    func testObserverListReenteredWhileStarting() throws {
        try checkObserved("nested input", observedList, [], listeners: feedGesture) { view, screen, frame in
            var fired = false
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            let id = view.addLiveScrollObserver { _, began in
                if began && !fired {
                    fired = true
                    XCTAssertTrue(screen.scroll(self.point, dx: 0, dy: -10, precise: true))
                }
            }
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -20, precise: true))
            XCTAssertTrue(fired)
            checkPosition(view, screen, item, 30, settled: false)
            _ = screen.lift()
            frame(1.5)
            frame(2)
            checkPosition(view, screen, item, 30, settled: true)
            view.removeLiveScrollObserver(id)
        }
    }

    func testObserverListHitAfterResize() throws {
        try checkObserved("click after resize", """
        state tall = true
        state picked = 0
        on liveScroll(phase, y) {
            if phase == "began" { tall = false }
            emit("live", phase, y)
        }
        ScrollView { VStack(spacing: 0) {
            Rect().frame(width: 240, height: 60).onTap { picked = 1 }
            Rect().frame(width: 240, height: tall ? 540 : 80).onTap { picked = 2 }
        } }.id("feed").fillWidth().fillHeight()
        """, ["began 0", "changed 20", "ended 20"], listeners: [], observe: false) { view, screen, frame in
            wheel(screen, -50)
            frame(1.5)
            frame(2)
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            checkPosition(view, screen, item, 20, settled: true)
            screen.down(point, button: 0, clicks: 1, modifiers: 0)
            screen.up(point, button: 0, clicks: 1, modifiers: 0)
            frame(2.125)
            XCTAssertEqual(screen.runtime.value(of: "picked"), .int(2))
        }
    }

    func testControlJumpInOneTurn() throws {
        try checkObserved("jump twice", observedList, [], listeners: [], observe: false) { view, screen, frame in
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            for y in [100, 120] {
                view.scroll(item, toOffset: CGFloat(y), animated: false)
                print("JUMP y=\(y) local=\(item.scrollPosition) shown=\(view.visualScrollOffset(of: item).y) cached=\(String(describing: screen.hostedPage?.scrollOffset?.y))")
            }
            frame(1.0625)
            frame(1.5)
            checkPosition(view, screen, item, 120, settled: true)
        }
    }

    func testObserverListHandoffWithoutLift() throws {
        try checkObserved("no lift", reportEvent + observedList, ["began 0 feed", "changed 320 feed", "changed 340 feed", "ended 340 feed"], listeners: feedGesture) { view, screen, frame in
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            let id = view.addLiveScrollObserver { item, began in
                if began { view.scroll(item, toOffset: 300, animated: false) }
            }
            wheel(screen, -20)
            wheel(screen, -20)
            _ = screen.lift()
            frame(1.125)
            frame(1.5)
            checkPosition(view, screen, item, 340, settled: true)
            view.removeLiveScrollObserver(id)
        }
    }

    func testWheelSampleCost() throws {
        let rust = ProcessInfo.processInfo.environment["TG_RUST_UI_PAGES"] == "1"
        let previous = RustHostedPage.isOn
        RustHostedPage.isOn = rust
        defer { RustHostedPage.isOn = previous }
        let nested = """
        ScrollView { VStack(spacing: 0) {
            ScrollView { Rect().frame(width: 240, height: 600) }.id("feed").frame(width: 240, height: 100)
            Rect().frame(width: 240, height: 600)
        } }.id("outer").fillWidth().fillHeight()
        """
        for kind in ["plain", "listen", "document", "nested"] {
            let code = kind == "nested" ? reportEvent + nested : (kind == "document" ? reportEvent : "") + observedList
            let window = LoomViewWindow(size: size)
            let view = LoomView(document: try LoomCompiler.compile(code), frame: window.root.bounds, trust: .app)
            window.root.addSubview(view)
            let screen = try XCTUnwrap(view.surface as? Screen)
            var now = 1.0, events = 0, calls = 0, wheels = 0
            screen.clock.uptime = { now }
            screen.hear { name, _ in if name == "live" { events += 1 } }
            screen.frame(size, scale: 1, time: now)
            if kind == "listen" { view.addLiveScrollObserver { _, _ in calls += 1 } }
            XCTAssertEqual(screen.drawsRustPage, rust)
            let item = try XCTUnwrap(view.scrollElement(id: "feed"))
            var visited = Set<Int>()
            for block in 0..<10 {
                let start = DispatchTime.now().uptimeNanoseconds
                for n in 0..<120 {
                    let dy: Double = n % 20 < 10 ? -18 : 18
                    if screen.scroll(point, dx: 0, dy: dy, precise: true) { wheels += 1 }
                    now += 1.0 / 120
                    screen.frame(size, scale: 1, time: now)
                    if block == 0 { visited.insert(Int(view.visualScrollOffset(of: item).y)) }
                }
                let spent = DispatchTime.now().uptimeNanoseconds - start
                print("TICK kind=\(kind) path=\(rust ? "rust" : "swift") block=\(block) ns=\(spent) wheels=\(wheels) callbacks=\(calls) events=\(events)")
                XCTAssertEqual(screen.drawsRustPage, rust)
            }
            now += 0.6
            screen.frame(size, scale: 1, time: now)
            print("SCROLL \(kind) end=\(view.visualScrollOffset(of: item).y) visited=\(visited.sorted()) callbacks=\(calls) events=\(events) wheels=\(wheels)")
            XCTAssertGreaterThan(visited.count, 3)
            XCTAssertGreaterThan(wheels, 1000)
            withExtendedLifetime(window) {}
        }
    }


    func testObserverListResizeDuringHandoff() throws {
        try checkObserved("shrink", """
        state tall = true
        on liveScroll(phase, y, id, t) {
            if phase == "changed" && id == "inner" { tall = false }
            emit("live", phase, y, id)
        }
        ScrollView { VStack(spacing: 0) {
            ScrollView { Rect().frame(width: 240, height: 160) }.id("inner").frame(width: 240, height: 100)
            Rect().frame(width: 240, height: tall ? 600 : 40)
        } }.id("outer").fillWidth().fillHeight()
        """, [
            "began 0 inner", "changed 60 inner", "ended 60 inner",
            "began 0 outer", "changed 20 outer", "ended 20 outer"
        ], listeners: ["inner began", "inner ended", "outer began", "outer ended"]) { view, screen, frame in
            let outer = try XCTUnwrap(view.scrollElement(id: "outer"))
            _ = screen.scroll(point, dx: 0, dy: -90, precise: true)
            print("SHRINK outer=\(outer.scrollPosition) limit=\(outer.furthestScrollOffset)")
            XCTAssertEqual(screen.runtime.value(of: "tall"), .bool(false))
            XCTAssertEqual(outer.furthestScrollOffset, 20)
            XCTAssertEqual(outer.scrollPosition, 20)
            frame(1.5)
            frame(2)
            checkPosition(view, screen, outer, 20, settled: true)
        }
    }

    func testObserverListCancelDuringHandoff() throws {
        try checkObserved("stop nested", """
        ScrollView { VStack(spacing: 0) {
            ScrollView { Rect().frame(width: 240, height: 160) }.id("inner").frame(width: 240, height: 100)
            Rect().frame(width: 240, height: 600)
        } }.id("outer").fillWidth().fillHeight()
        """, [], listeners: ["inner began", "inner ended"]) { view, screen, frame in
            let inner = try XCTUnwrap(view.scrollElement(id: "inner"))
            let outer = try XCTUnwrap(view.scrollElement(id: "outer"))
            var cancelled = false
            let id = view.addLiveScrollObserver { item, began in
                if began && item === inner && !cancelled {
                    cancelled = true
                    screen.cancelScroll()
                }
            }
            _ = screen.scroll(point, dx: 0, dy: -90, precise: true)
            print("NESTED cancelled=\(cancelled) active=\(screen.documentLiveScroll != nil) offsets=\(inner.scrollPosition),\(outer.scrollPosition) touched=\(view.isScrollTouched(outer))")
            XCTAssertTrue(cancelled)
            XCTAssertNil(screen.documentLiveScroll)
            XCTAssertFalse(view.isScrollTouched(inner))
            XCTAssertFalse(view.isScrollTouched(outer))
            frame(1.5)
            frame(2)
            print("NESTED settled inner=\(inner.scrollPosition) outer=\(outer.scrollPosition)")
            view.removeLiveScrollObserver(id)
        }
    }
}
#endif
