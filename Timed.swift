
#if os(Linux) || os(Windows)
import CLoomBridge
extension RustHostedAppScrollTests {
    func testReplacingTheOnlyLiveObserverBetweenGestures() throws {
        print("RULE end=\(loom_scroll_event(3, true, false, true, 20, 20))")
        try replaceObserver(cancel: false)
        try replaceObserver(cancel: true)
    }

    private func replaceObserver(cancel: Bool) throws {
        let doc = "ScrollView { Rect().frame(width: 240, height: 600) }.id(\"feed\").fillWidth().fillHeight()"
        try readScroll(doc, update: false) { view, screen in
            var first: [Bool] = [], second: [Bool] = []
            XCTAssertEqual(screen.clock.now, 1)
            let feed = try XCTUnwrap(view.scrollElement(id: "feed"))
            let token = view.addLiveScrollObserver { item, began in
                XCTAssertTrue(item === feed)
                first.append(began)
            }
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -20, precise: true))
            XCTAssertTrue(screen.documentLiveScroll === feed)
            XCTAssertEqual(first, [true])
            view.removeLiveScrollObserver(token)
            if cancel { screen.cancelScroll() } else { _ = screen.lift() }
            screen.frame(size, scale: 1, time: 1.5)
            XCTAssertEqual(screen.clock.now, 1.5)
            XCTAssertNil(screen.documentLiveScroll)
            view.addLiveScrollObserver { item, began in
                XCTAssertTrue(item === feed)
                second.append(began)
            }
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -20, precise: true))
            _ = screen.lift()
            screen.frame(size, scale: 1, time: 2)
            XCTAssertEqual(screen.clock.now, 2)
            print("REPLACED first=\(first) second=\(second) offset=\(view.visualScrollOffset(of: feed).y) cancel=\(cancel)")
            XCTAssertEqual(first, [true])
            XCTAssertEqual(second, [true, false])
            XCTAssertNil(screen.documentLiveScroll)
            XCTAssertEqual(view.visualScrollOffset(of: feed).y, 40, accuracy: 0.001)
        }
    }
}
#endif
