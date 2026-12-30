
#if os(Linux) || os(Windows)
extension RustHostedAppScrollTests {
    func testReplacingTheOnlyLiveObserverBetweenGestures() throws {
        let doc = "ScrollView { Rect().frame(width: 240, height: 600) }.id(\"feed\").fillWidth().fillHeight()"
        try readScroll(doc, update: false) { view, screen in
            var clock = 1.0, first: [Bool] = [], second: [Bool] = []
            screen.clock.uptime = { clock }
            let feed = try XCTUnwrap(view.scrollElement(id: "feed"))
            let token = view.addLiveScrollObserver { item, began in
                XCTAssertTrue(item === feed)
                first.append(began)
            }
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -20, precise: true))
            XCTAssertTrue(screen.documentLiveScroll === feed)
            XCTAssertEqual(first, [true])
            view.removeLiveScrollObserver(token)
            _ = screen.lift()
            clock = 1.5
            screen.frame(size, scale: 1, time: clock)
            XCTAssertNil(screen.documentLiveScroll)
            view.addLiveScrollObserver { item, began in
                XCTAssertTrue(item === feed)
                second.append(began)
            }
            XCTAssertTrue(screen.scroll(point, dx: 0, dy: -20, precise: true))
            _ = screen.lift()
            clock = 2.0
            screen.frame(size, scale: 1, time: clock)
            print("REPLACED first=\(first) second=\(second) offset=\(view.visualScrollOffset(of: feed).y)")
            XCTAssertEqual(first, [true])
            XCTAssertEqual(second, [true, false])
            XCTAssertNil(screen.documentLiveScroll)
            XCTAssertEqual(view.visualScrollOffset(of: feed).y, 40, accuracy: 0.001)
        }
    }
}
#endif
