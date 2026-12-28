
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


#if os(Linux) || os(Windows)
extension RustHostedPageTests {
    private enum ExtraSubmitInput {
        case focus, release, type(String), mark(String), caret(Int), enter(UInt32, window: Bool? = nil)
    }

    // Append this extension after SubmitEvents.swift in the same XCTest source file.
    // Swift supplies the expected result for each step, including held-key routing.
    private func compareExtraSubmitEvents(_ name: String, _ source: String,
                                          _ steps: [(String, ExtraSubmitInput)]) throws {
        let size = CGSize(width: 300, height: 100)
        let stock = ProcessInfo.processInfo.environment["LOOM_SUBMIT_STOCK"] == "1"
        func play(_ rust: Bool) throws -> [SubmitRecord] {
            RustHostedPage.isOn = rust
            let route = !rust ? "swift" : stock ? "stock" : "fixed"
            let expectsRust = rust && !stock
            let screen = try open(source, size), window = TestRenderWindow()
            let trace = try LoomRecordingTrace<Int>(document: screen.document, seconds: 10, live: false, clock: { 0 })
            try trace.attach(to: screen.runtime)
            var records: [SubmitRecord] = [], emits: [Value] = []
            var offers = 0, returns = 0, before: UInt64 = 0
            window.screen = screen
            screen.clock.uptime = { 0 }
            screen.returned = { returns += 1 }
            screen.emitted = { event, args in
                emits.append(.list([.string(event)] + args))
                return true
            }
            defer {
                trace.detach()
                window.perform { screen.unfocus() }
            }
            _ = try captureData(size, frame: { scale in
                window.perform { screen.frame(size, scale: scale, time: 0) }
            }, step: { index in
                trace.capture(size: size, slots: screen.runtime.slots, scroll: nil, scrollKey: nil, rows: [])
                if index == 0 {
                    XCTAssertEqual(screen.drawsRustPage, rust, name)
                    if rust { XCTAssertEqual(screen.hostedPage?.takesKeys, expectsRust, name) }
                } else {
                    let label = "\(name) \(route) \(steps[index - 1].0)"
                    XCTAssertEqual(screen.drawsRustPage, expectsRust, label)
                    XCTAssertEqual(Screen.rustTypist === screen, expectsRust, label)
                    XCTAssertEqual(screen.painter.field != nil, !expectsRust, label)
                    guard let field = window.field, field.session != 0,
                          let binding = screen.runtime.value(of: "note")?.asString,
                          let frame = trace.frames.last else {
                        XCTFail("Missing field, binding or trace at \(label)")
                        return false
                    }
                    let inputs = frame.events.filter { $0.fields?["kind"] == .string("input") }.map { $0.fields?["arguments"] ?? .null }
                    let direct = screen.runtime.userActions - before
                    print("SUBMIT \(label) window=\(offers) returned=\(returns) direct=\(direct) selection=\(field.anchor)..\(field.caret) text=\(field.text.debugDescription) binding=\(binding.debugDescription) marked=\(String(describing: field.marked)) calls=\(inputs) emitted=\(emits)")
                    records.append(SubmitRecord(text: field.text, binding: binding, anchor: field.anchor, caret: field.caret,
                                                marked: field.marked, inputs: inputs, emits: emits, direct: direct,
                                                offered: offers, returned: returns))
                }
                guard index < steps.count else { return false }
                emits = []
                offers = 0
                returns = 0
                before = screen.runtime.userActions
                window.perform {
                    let session = window.field?.session ?? 0
                    switch steps[index].1 {
                    case .release: screen.releaseFieldKey("enter")
                    case .focus: screen.click(CGPoint(x: 120, y: 50))
                    case let .type(text): screen.edit(0, session: session, range: nil, text: text, selected: nil)
                    case let .mark(text): screen.edit(1, session: session, range: nil, text: text, selected: nil)
                    case let .caret(offset): screen.edit(3, session: session, range: offset..<offset, text: "", selected: nil)
                    case let .enter(flags, take):
                        if let take {
                            screen.key("enter", modifiers: flags) {
                                offers += 1
                                return take
                            }
                        } else {
                            screen.key("enter", modifiers: flags)
                        }
                    }
                    XCTAssertEqual(Screen.rustTypist === screen, expectsRust, "\(name) \(route) after \(steps[index].0)")
                }
                return true
            })
            XCTAssertEqual(trace.dropped, 0)
            XCTAssertEqual(records.count, steps.count)
            return records
        }
        let swift = try play(false)
        let hosted = try play(true)
        for (index, pair) in zip(swift, hosted).enumerated() {
            XCTAssertEqual(pair.1, pair.0, "\(name) \(steps[index].0)")
        }
    }

    func testSubmitEventsMarkedReturnRepeats() throws {
        try compareExtraSubmitEvents("repeat", """
        meta returnKey = "primary"
        state note = ""
        TextField("Details", text: $note).limit(3).id("comment").frame(width: 300, height: 100)
            .onTap { emit("submit", "comment") }
        """, [
            ("focus", .focus),
            ("prefix", .type("12")),
            ("preedit", .mark("猫ab")),
            ("commit", .enter(0, window: true)),
            ("held", .enter(32, window: true)),
            ("fresh", .enter(0, window: true)),
            ("held after fresh", .enter(32, window: true)),
            ("new preedit", .mark("界")),
            ("second commit", .enter(0, window: true)),
            ("release", .release),
            ("repeat after release", .enter(32, window: true))
        ])
    }

    func testSubmitEventsPickerHexReplacement() throws {
        try compareExtraSubmitEvents("picker", """
        state note = ""
        TextField("Hex", text: $note).id("picker-hex").frame(width: 300, height: 100)
            .onTap {
                emit("pickerHexEntered")
                note = upper(trim(note))
            }
        """, [
            ("focus", .focus),
            ("raw hex", .type(" ab12cd ")),
            ("middle", .caret(3)),
            ("normalize", .enter(0)),
            ("next character", .type("f"))
        ])
    }
}
#endif

#if os(Linux) || os(Windows)
extension RustHostedPageTests {
    func testBackspaceCallsRemoveOnlyInAnEmptyTextField() throws {
        let source = """
        state note = "x"
        state log = ""
        VStack(spacing: 0) {
            TextField("First", text: $log).frame(width: 240, height: 40).onRemove { emit("wrong") }
            TextField("Second", text: $note).frame(width: 240, height: 40).onRemove {
                if id == nil { log = log + "R"; note = log; emit("removed", log) }
            }
        }
        """
        let route: Act = { screen in
            if screen.drawsRustPage { XCTAssertTrue(Screen.rustTypist === screen) }
        }
        let actions: [(String, Act)] = [
            ("open", rest), ("click", click(30, 60)), ("route", route), ("home", key("home")),
            ("start", key("backspace")), ("end", key("end")), ("erase", key("backspace")),
            ("forward", key("delete")), ("empty", key("backspace")), ("next", route),
            ("type", type("z")), ("all", key("a",16)), ("copy", key("c",16)),
            ("erase2", key("backspace")), ("empty2", key("backspace")), ("last", route)
        ]
        let result = try compareSteps(source, CGSize(width: 240, height: 80), actions, until: [7, 9, 13, actions.count])
        print("REMOVE", result)
        XCTAssertEqual(result.filter { $0.contains("removed[") }.count, 2)
        XCTAssertTrue(result[8].contains("removed[R]"))
        XCTAssertTrue(result[12].contains("copied Rz"))
        XCTAssertTrue(result[14].contains("removed[RR]"))
        XCTAssertFalse(result.joined().contains("wrong["))
    }

    func testEmptyBackspaceMovesFocusToThePreviousTextField() throws {
        let source = """
        state note = ""
        state tail = "x"
        state log = ""
        VStack(spacing: 0) {
            TextField("First", text: $note).id("first").frame(width: 240, height: 40).onRemove { emit("wrong") }
            TextField("Second", text: $tail).id("second").frame(width: 240, height: 40).onRemove {
                if id == nil { log = log + "R"; emit("moveFocus", "first") }
            }
        }
        """
        // The form requests focus through the host. Never move it directly in the key sequence.
        let listen: Act = { screen in
            let record = screen.emitted
            screen.emitted = { [weak screen] name, args in
                if name == "moveFocus", let id = args.first?.asString { screen?.wantFocus(id, selectAll: false) }
                return record?(name, args) ?? false
            }
        }
        let empty: Act = { screen in
            if screen.drawsRustPage { XCTAssertTrue(Screen.rustTypist === screen) }
            XCTAssertEqual(screen.runtime.value(of: "tail"), .string(""))
            XCTAssertEqual(screen.runtime.value(of: "log"), .string(""))
        }
        let check: Act = { screen in
            if screen.drawsRustPage { XCTAssertTrue(Screen.rustTypist === screen) }
            XCTAssertEqual(screen.runtime.value(of: "note"), .string("z"))
            XCTAssertEqual(screen.runtime.value(of: "tail"), .string(""))
            XCTAssertEqual(screen.runtime.value(of: "log"), .string("R"))
        }
        let actions: [(String, Act)] = [
            ("listen", listen), ("second", click(30, 60)), ("end", key("end")),
            ("erase", key("backspace")), ("empty", empty), ("remove", key("backspace")),
            ("settle", rest), ("type", type("z")), ("check", check),
            ("select", key("a", 16)), ("copy", key("c", 16))
        ]
        let result = try compareSteps(source, CGSize(width: 240, height: 80), actions, until: [5, 7, actions.count])
        print("FOCUS-SHIFT", result)
        XCTAssertEqual(result.filter { $0.contains("moveFocus[") }.count, 1)
        XCTAssertTrue(result[5].contains("moveFocus[first]"))
        XCTAssertTrue(result[10].contains("copied z"))
        XCTAssertFalse(result.joined().contains("wrong["))
    }
}
#endif

#if os(Linux) || os(Windows)
extension RustHostedPageTests {
    // When the commit itself changes the form, the old field can disappear before
    // Swift receives the submit report. A later host action can also move focus.
    private func compareSubmitSwitch(_ scenario: String, condition: String, focusNext: Bool) throws {
        let size = CGSize(width: 300, height: 100)
        let source = """
        state note = ""
        state reply = ""
        state done = false
        VStack(spacing: 0) {
            if \(condition) {
                TextField("First", text: $note).limit(1).id("first").frame(width: 300, height: 50)
                    .onTap {
                        done = true
                        emit("sent", note)
                    }
            } else {
                Rect().frame(width: 300, height: 50)
            }
            TextField("Next", text: $reply).id("next").frame(width: 300, height: 50)
                .onTap { emit("reply", reply) }
        }
        """
        let stock = ProcessInfo.processInfo.environment["LOOM_SUBMIT_STOCK"] == "1"
        let steps = ["open", "focus", "marked", "submitted", "settled", "next", "repeat", "typed", "finished"]
        func play(_ rust: Bool) throws -> [String] {
            RustHostedPage.isOn = rust
            let screen = try open(source, size), window = TestRenderWindow()
            let route = !rust ? "swift" : stock ? "stock" : "fixed"
            window.screen = screen
            screen.clock.uptime = { 0 }
            var trace: [String] = [], events: [String] = []
            var offers = 0, returns = 0, first: UInt32 = 0
            let initial = screen.runtime.userActions
            screen.returned = { returns += 1 }
            screen.emitted = { [weak screen] name, args in
                events.append("\(name)[\(args.first?.text ?? "")]")
                if name == "sent", focusNext { screen?.wantFocus("next", selectAll: false) }
                return true
            }
            defer { window.perform { screen.unfocus() } }
            _ = try captureData(size, frame: { scale in
                window.perform { screen.frame(size, scale: scale, time: 0) }
            }, step: { index in
                let field = window.field
                let session = field?.session ?? 0
                let live = session != 0
                let marked = screen.painter.field?.edit.marked != nil || Screen.composesInRust
                let note = screen.runtime.value(of: "note")?.text ?? "?"
                let reply = screen.runtime.value(of: "reply")?.text ?? "?"
                let done = screen.runtime.value(of: "done") == .bool(true)
                let label = "\(scenario) \(route) \(steps[index])"
                let row = "events=\(events) direct=\(screen.runtime.userActions - initial) window=\(offers) returned=\(returns) editing=\(screen.editing) marked=\(marked) live=\(live) same=\(live && session == first) done=\(done) note=\(note) reply=\(reply)"
                print("SUBMIT \(label) \(row)")
                trace.append(row)
                guard index < steps.count - 1 else { return false }
                window.perform {
                    switch index {
                    case 0:
                        XCTAssertEqual(screen.drawsRustPage, rust, label)
                        screen.click(CGPoint(x: 120, y: 25))
                    case 1:
                        XCTAssertTrue(live, label)
                        XCTAssertEqual(Screen.rustTypist === screen, rust && !stock, label)
                        first = session
                        screen.edit(1, session: session, range: nil, text: "猫x", selected: nil)
                    case 2:
                        XCTAssertTrue(marked, label)
                        XCTAssertEqual(note, "", label)
                        screen.key("enter", modifiers: 0) {
                            offers += 1
                            return true
                        }
                    case 3:
                        break
                    case 4:
                        if !focusNext { screen.click(CGPoint(x: 120, y: 75)) }
                    case 5:
                        XCTAssertTrue(live, label)
                        XCTAssertNotEqual(session, first, label)
                        // Deliver a late commit from the retired editor to check session isolation.
                        screen.edit(0, session: first, range: nil, text: "stale", selected: nil)
                        screen.key("enter", modifiers: 32) {
                            offers += 1
                            return true
                        }
                    case 6:
                        screen.releaseFieldKey("enter")
                        screen.edit(0, session: session, range: nil, text: "z", selected: nil)
                    case 7:
                        screen.key("enter", modifiers: 0)
                    default:
                        XCTFail(label)
                    }
                }
                return true
            })
            XCTAssertEqual(trace.count, steps.count, scenario)
            return trace
        }
        let swift = try play(false)
        let hosted = try play(true)
        for (index, pair) in zip(swift, hosted).enumerated() {
            XCTAssertEqual(pair.1, pair.0, "\(scenario) \(steps[index])")
        }
    }

    func testSubmitEventsRemovedField() throws {
        try compareSubmitSwitch("removed", condition: "!done", focusNext: false)
    }

    func testSubmitEventsCommitReplacesField() throws {
        try compareSubmitSwitch("commit-swap", condition: "note == \"\"", focusNext: false)
    }

    func testSubmitEventsMovesToNextField() throws {
        try compareSubmitSwitch("next-field", condition: "!done", focusNext: true)
    }
}
#endif
