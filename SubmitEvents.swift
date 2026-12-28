
#if os(Linux) || os(Windows)
import class LoomTools.LoomRecordingTrace

extension RustHostedPageTests {
    private enum SubmitInput {
        case click(Int), type(String), mark(String), escape, busy(Bool)
        case enter(UInt32, window: Bool? = nil)
    }

    private struct SubmitStep {
        let name: String, input: SubmitInput, text: String, binding: String
        let marked: Range<UInt32>?, submitted: String?
        let offered: Bool, returned: Bool

        init(_ name: String, _ input: SubmitInput, _ text: String, binding: String? = nil, marked: Range<UInt32>? = nil,
             submitted: String? = nil, offered: Bool = false, returned: Bool = false) {
            self.name = name
            self.input = input
            self.text = text
            self.binding = binding ?? text
            self.marked = marked
            self.submitted = submitted
            self.offered = offered
            self.returned = returned
        }
    }

    private struct SubmitRecord: Equatable {
        let text: String, binding: String, anchor: UInt32, caret: UInt32, marked: Range<UInt32>?
        let inputs: [Value], emits: [Value], direct: UInt64, offered: Int, returned: Int
    }

    private func checkSubmitEvents(_ scenario: String, _ source: String, id: String, event: String, payload: String? = nil,
                                   _ steps: [SubmitStep]) throws {
        let size = CGSize(width: 300, height: 100)
        let stock = ProcessInfo.processInfo.environment["LOOM_SUBMIT_STOCK"] == "1"
        func play(_ rust: Bool) throws -> [SubmitRecord] {
            RustHostedPage.isOn = rust
            let expectsRust = rust && !stock
            let screen = try open(source, size), window = TestRenderWindow()
            let trace = try LoomRecordingTrace<Int>(document: screen.document, seconds: 10, live: false, clock: { 0 })
            try trace.attach(to: screen.runtime)
            var records: [SubmitRecord] = [], emits: [Value] = []
            var offers = 0, returns = 0, before: UInt64 = 0
            window.screen = screen
            screen.clock.uptime = { 0 }
            screen.returned = { returns += 1 }
            screen.emitted = { name, args in
                emits.append(.list([.string(name)] + args))
                return true
            }
            defer {
                trace.detach()
                window.perform { screen.unfocus() }
            }
            let route = !rust ? "swift" : stock ? "stock" : "fixed"
            _ = try captureData(size, frame: { scale in
                window.perform { screen.frame(size, scale: scale, time: 0) }
            }, step: { index in
                trace.capture(size: size, slots: screen.runtime.slots, scroll: nil, scrollKey: nil, rows: [])
                if index == 0 {
                    XCTAssertEqual(screen.drawsRustPage, rust, scenario)
                    if rust { XCTAssertEqual(screen.hostedPage?.takesKeys, expectsRust, scenario) }
                    print("SUBMIT \(scenario) \(route) initial page=\(screen.drawsRustPage) keys=\(screen.hostedPage?.takesKeys == true)")
                } else {
                    let step = steps[index - 1], label = "\(scenario) \(route) \(step.name)"
                    XCTAssertEqual(screen.drawsRustPage, expectsRust, label)
                    XCTAssertEqual(Screen.rustTypist === screen, expectsRust, label)
                    XCTAssertEqual(screen.painter.field != nil, !expectsRust, label)
                    if rust && stock { XCTAssertEqual(screen.fallbackReason, "open menu or field", label) }
                    XCTAssertTrue(screen.editing, label)
                    guard let field = window.field, field.session != 0, let binding = screen.runtime.value(of: "note")?.asString else {
                        XCTFail("Missing field or binding at \(label)")
                        return false
                    }
                    let inputs = trace.frames.last!.events.filter { $0.fields?["kind"] == .string("input") }.map { $0.fields?["arguments"] ?? .null }
                    let expectedInputs = step.submitted.map { [Value.list([.string(id), .string($0)])] } ?? []
                    let expectedEmits = step.submitted.map { [Value.list([.string(event), .string(payload ?? $0)])] } ?? []
                    let direct = screen.runtime.userActions - before
                    print("SUBMIT \(label) page=\(screen.drawsRustPage) typist=\(Screen.rustTypist === screen) text=\(field.text.debugDescription) binding=\(binding.debugDescription) marked=\(String(describing: field.marked)) calls=\(inputs) emitted=\(emits) direct=\(direct) window=\(offers) returned=\(returns)")
                    XCTAssertEqual(field.text, step.text, label)
                    XCTAssertEqual(field.marked, step.marked, label)
                    XCTAssertEqual(binding, step.binding, label)
                    XCTAssertEqual(inputs, expectedInputs, label)
                    XCTAssertEqual(emits, expectedEmits, label)
                    XCTAssertEqual(direct, UInt64(expectedInputs.count), label)
                    XCTAssertEqual(offers, step.offered ? 1 : 0, label)
                    XCTAssertEqual(returns, step.returned ? 1 : 0, label)
                    records.append(SubmitRecord(text: field.text, binding: binding, anchor: field.anchor, caret: field.caret, marked: field.marked,
                                                inputs: inputs, emits: emits, direct: direct, offered: offers, returned: returns))
                }
                guard index < steps.count else { return false }
                emits = []
                offers = 0
                returns = 0
                before = screen.runtime.userActions
                window.perform {
                    let session = window.field?.session ?? 0
                    switch steps[index].input {
                    case let .click(y): screen.click(CGPoint(x: 120, y: CGFloat(y)))
                    case let .type(text): screen.edit(0, session: session, range: nil, text: text, selected: nil)
                    case let .mark(text): screen.edit(1, session: session, range: nil, text: text, selected: nil)
                    case .escape: screen.key("escape", modifiers: 0)
                    case let .busy(waiting): screen.change(0) { $0.set("waiting", .bool(waiting)) }
                    case let .enter(flags, take):
                        if let take { screen.key("enter", modifiers: flags) { offers += 1; return take } }
                        else { screen.key("enter", modifiers: flags) }
                    }
                    XCTAssertEqual(Screen.rustTypist === screen, expectsRust, "\(scenario) \(route) immediately after \(steps[index].name)")
                }
                return true
            })
            XCTAssertEqual(trace.dropped, 0)
            XCTAssertEqual(records.count, steps.count)
            return records
        }
        let swift = try play(false), hosted = try play(true)
        for (index, pair) in zip(swift, hosted).enumerated() {
            XCTAssertEqual(pair.0, pair.1, "\(scenario) \(steps[index].name)")
        }
    }

    func testSubmitEventsComposer() throws {
        try checkSubmitEvents("composer", """
        state note = ""
        state other = ""
        state waiting = false
        VStack(spacing: 0) {
            TextField("Other", text: $other).id("other").frame(width: 300, height: 50).onTap { emit("wrong", other) }
            TextField("Message", text: $note).id("composer-field").frame(width: 300, height: 50).onTap { emit("send", note) }
        }.busy(waiting)
        """, id: "composer-field", event: "send", [
            .init("focus", .click(75), ""),
            .init("type", .type("hi"), "hi"),
            .init("plain", .enter(0), "hi", submitted: "hi"),
            .init("primary takes Return", .enter(0, window: true), "hi", offered: true),
            .init("primary passes", .enter(0, window: false), "hi", submitted: "hi", offered: true),
            .init("shift", .enter(1), "hi", submitted: "hi"),
            .init("alt", .enter(4), "hi", submitted: "hi"),
            .init("parent busy", .busy(true), "hi"),
            .init("busy Return", .enter(0), "hi"),
            .init("available", .busy(false), "hi"),
            .init("type again", .type("!"), "hi!"),
            .init("send again", .enter(0), "hi!", submitted: "hi!")
        ])
    }

    func testSubmitEventsReportDetails() throws {
        let comment = "A\nB\nC"
        try checkSubmitEvents("report", """
        meta returnKey = "primary"
        state note = ""
        TextField("Details", text: $note).lineLimit(128).id("comment").frame(width: 300, height: 100)
            .onTap { emit("submit", "comment") }
        """, id: "comment", event: "submit", payload: "comment", [
            .init("focus", .click(30), ""),
            .init("first", .type("A"), "A"),
            .init("shift", .enter(1), "A\n"),
            .init("second", .type("B"), "A\nB"),
            .init("alt", .enter(4), "A\nB\n"),
            .init("third", .type("C"), comment),
            .init("plain", .enter(0), comment, submitted: comment),
            .init("command", .enter(16), comment, submitted: comment),
            .init("command shift", .enter(17), comment, submitted: comment),
            .init("command alt", .enter(20), comment, submitted: comment),
            .init("primary", .enter(0, window: true), comment, offered: true)
        ])
    }

    func testSubmitEventsComposition() throws {
        try checkSubmitEvents("composition", """
        state note = ""
        TextField("Name", text: $note).limit(3).id("name").frame(width: 300, height: 100)
            .onTap { emit("save", note) }
        """, id: "name", event: "save", [
            .init("focus", .click(50), ""),
            .init("prefix", .type("12"), "12"),
            .init("preedit", .mark("abc"), "12abc", binding: "12", marked: 2..<5),
            .init("cancel", .escape, "12"),
            .init("another preedit", .mark("猫ab"), "12猫ab", binding: "12", marked: 2..<5),
            .init("commit before submit", .enter(0, window: true), "12猫", submitted: "12猫"),
            .init("window after commit", .enter(0, window: true), "12猫", offered: true)
        ])
    }

    func testSubmitEventsReplacedBinding() throws {
        try checkSubmitEvents("clear", """
        state note = ""
        TextField("Message", text: $note).id("draft").frame(width: 300, height: 100)
            .onTap { emit("send", note); note = "" }
        """, id: "draft", event: "send", [
            .init("focus", .click(50), ""),
            .init("first", .type("first"), "first"),
            .init("clear", .enter(0), "", submitted: "first"),
            .init("second", .type("second"), "second"),
            .init("clear again", .enter(0), "", submitted: "second")
        ])
    }

    func testSubmitEventsPlainSiblingReturnsToWindow() throws {
        try checkSubmitEvents("sibling", """
        state other = ""
        state note = ""
        VStack(spacing: 0) {
            TextField("Other", text: $other).id("other").frame(width: 300, height: 50).onTap { emit("wrong", other) }
            TextField("Note", text: $note).id("plain").frame(width: 300, height: 50)
        }
        """, id: "plain", event: "wrong", [
            .init("focus", .click(75), ""),
            .init("type", .type("ok"), "ok"),
            .init("no handler", .enter(0), "ok", returned: true),
            .init("window", .enter(0, window: true), "ok", offered: true)
        ])
    }
}
#endif
