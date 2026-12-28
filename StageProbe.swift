
#if os(Linux) || os(Windows)
extension LayerStageTests {
    func testStagePresentsAnInsetPageAndItsNextFrame() throws {
        let rust = ProcessInfo.processInfo.environment["TG_RUST_UI_PAGES"] != "0"
        let source = """
        state shift = 0
        ZStack(alignment: .topLeading) {
            Rect().fill("#ff0000").frame(width: 240, height: 160)
            Rect().fill("#0000ff").frame(width: 64, height: 64).margin(leading: 24 + shift, top: 48)
        }
        """
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }),
                            frame: CGRect(x: 60, y: 50, width: 240, height: 160), trust: .app)
        try show(view)
        XCTAssertTrue(stage.screen.painter.isStage)
        func check(_ expected: [String]) throws {
            let pixels = try colors([(116, 130), (180, 130), (244, 130)])
            let reason = stage.screen.fallbackReason ?? "no stage refusal"
            XCTAssertEqual(pixels, expected, reason)
            let child = try XCTUnwrap(view.surface as? Screen, reason)
            XCTAssertTrue(stage.screen.nestedScreens.contains { $0 === child }, reason)
            XCTAssertEqual(child.drawsRustPage, rust, child.fallbackReason ?? reason)
            if rust { XCTAssertNotNil(child.hostedPage?.handle) }
        }
        try check(["blue", "red", "red"])
        view.runtime.set("shift", .int(128))
        view.updateNow()
        draw()
        try check(["red", "red", "blue"])
    }
}
#endif
