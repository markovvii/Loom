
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
        // Both launch configurations now use the Rust page.
        let selector = try XCTUnwrap(ProcessInfo.processInfo.environment["TG_RUST_UI_PAGES"])
        XCTAssertTrue(selector == "0" || selector == "1")
        let rust = true, previous = RustHostedPage.isOn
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
        XCTAssertEqual(screen.glideOwner?.kind, .page)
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

    private func splitDelta(_ first: Bool, report: Bool) throws {
        let middle = first ? ["changed 20 inner"] : []
        let expected = ["began 0 inner"] + middle + ["changed 60 inner", "ended 60 inner", "began 0 outer", "changed 30 outer", "ended 30 outer"]
        try checkObserved("split first=\(first) report=\(report)", (report ? reportEvent : "") + """
        ScrollView { VStack(spacing: 0) {
            ScrollView { Rect().frame(width: 240, height: 160) }.id("inner").frame(width: 240, height: 100)
            Rect().frame(width: 240, height: 600)
        } }.id("outer").fillWidth().fillHeight()
        """, report ? expected : [], listeners: ["inner began", "inner ended", "outer began", "outer ended"]) { view, screen, frame in
            let inner = try XCTUnwrap(view.scrollElement(id: "inner"))
            let outer = try XCTUnwrap(view.scrollElement(id: "outer"))
            if first { wheel(screen, -20) }
            wheel(screen, first ? -70 : -90)
            _ = screen.lift()
            frame(1.5)
            frame(2)
            print("PAIR \(inner.scrollPosition) \(outer.scrollPosition) \(view.visualScrollOffset(of: inner).y) \(view.visualScrollOffset(of: outer).y)")
            checkPosition(view, screen, inner, 60, settled: true)
            checkPosition(view, screen, outer, 30, settled: true)
        }
    }

    func testObserverListSingle() throws { try splitDelta(false, report: true) }
    func testObserverListSplit() throws { try splitDelta(true, report: true) }
    func testObserverListSingleListener() throws { try splitDelta(false, report: false) }
    func testObserverListSplitListener() throws { try splitDelta(true, report: false) }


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
