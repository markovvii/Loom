
extension DesktopStageTests {
    func testRangeWithDirectHandler() throws {
        try inspectRange(actionText)
    }

    func testRangeWithContainingHandler() throws {
        try inspectRange(#"VStack { Text(spans: text).id("hosted") }.onTextAction { emit("text", phase, id, payload) }"#)
    }

    private func inspectRange(_ source: String) throws {
        let action = LoomHostTextAction(range: NSRange(location: 3, length: 4), id: "time", payload: .int(90))
        let (view, hosted, screen) = try showText("at 1:30 stop", actions: [action], in: source)
        let nodes = stage.screen.accessNodes().filter { $0.label == "at 1:30 stop" || $0.label == "1:30" }
        print("READOUT rust=\(screen.drawsRustPage) labels=\(nodes.map(\.label)) roles=\(nodes.map(\.role))")
        XCTAssertEqual(nodes.map(\.label), ["at 1:30 stop", "1:30"])
        XCTAssertEqual(nodes.map(\.role), [.text, .link])
        let target = try XCTUnwrap(nodes.first { $0.label == "1:30" })
        let body = try XCTUnwrap(nodes.first { $0.label == "at 1:30 stop" })
        XCTAssertNotEqual(body.part, target.part)
        XCTAssertTrue(target.allowed.contains(.press))
        XCTAssertTrue(target.allowed.contains(.menu))
        XCTAssertFalse(body.allowed.contains(.press))
        XCTAssertTrue(target.frame.width > 0 && target.frame.height > 0)
        XCTAssertTrue(target.frame.intersects(body.frame))
        let point = CGPoint(x: target.frame.midX, y: target.frame.midY)
        print("READOUT action=\(target.frame) body=\(body.frame) view=\(view.rect(of: hosted))")
        textEvents = []
        try perform(.press, on: "at 1:30 stop")
        XCTAssertEqual(textEvents, [])
        try perform(.press, on: "1:30")
        XCTAssertEqual(textEvents, ["text tap time 90"])
        try perform(.menu, on: "1:30")
        XCTAssertEqual(textEvents, ["text tap time 90", "text menu time 90"])
        print("READOUT sent=\(textEvents) center=\(point)")
    }
}
