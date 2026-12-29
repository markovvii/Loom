
#if os(Linux) || os(Windows)

// Append to RustHostedPageTests.swift at 9e15e17940. Run the current Rust page once.
// The expected actions and editor states are from the Swift rows of checked-after
// on 453b89393. No second renderer is started here.

extension RustHostedPageTests {
    private enum SubmitInput {
        case click(Int), type(String), mark(String), escape, busy(Bool), release, caret(Int)
        case enter(UInt32, window: Bool? = nil)
    }

    private struct SubmitStep {
        let name: String, input: SubmitInput, text: String, binding: String
        let marked: Range<UInt32>?, submitted: String?
        let offered: Bool, returned: Bool, caret: UInt32

        init(_ name: String, _ input: SubmitInput, _ text: String, binding: String? = nil, marked: Range<UInt32>? = nil,
             submitted: String? = nil, offered: Bool = false, returned: Bool = false, caret: UInt32? = nil) {
            self.name = name
            self.input = input
            self.text = text
            self.binding = binding ?? text
            self.marked = marked
            self.submitted = submitted
            self.offered = offered
            self.returned = returned
            self.caret = caret ?? UInt32(text.utf16.count)
        }
    }

    private func checkRustPage(_ screen: Screen, _ label: String) {
        XCTAssertTrue(screen.drawsRustPage, label)
        XCTAssertNotNil(screen.hostedPage?.handle, label)
        XCTAssertNil(screen.fallbackReason, label)
        XCTAssertNil(screen.painter.field, label)
    }

    private func checkSubmitEvents(_ scenario: String, _ source: String, id: String, event: String, payload: String? = nil,
                                   noPayload: Bool = false, _ steps: [SubmitStep]) throws {
        prepareDesktopText()
        let size = CGSize(width: 300, height: 100)
        let screen = try open(source, size), window = TestRenderWindow()
        window.screen = screen
        screen.clock.uptime = { 0 }
        var emits: [Value] = [], direct: [Bool] = []
        var offers = 0, returns = 0, checked = 0, before: UInt64 = 0
        var first: UInt32?
        screen.returned = { returns += 1 }
        screen.emitted = { [weak screen] name, args in
            direct.append(screen?.runtime.isHandlingDirectInput == true)
            emits.append(.list([.string(name)] + args))
            return true
        }
        defer { window.perform { screen.unfocus() } }
        _ = try captureData(size, frame: { scale in
            window.perform { screen.frame(size, scale: scale, time: 0) }
        }, step: { index in
            self.checkRustPage(screen, "\(scenario) frame \(index)")
            if index > 0 {
                let step = steps[index - 1], label = "\(scenario) \(step.name)"
                XCTAssertTrue(Screen.rustTypist === screen, label)
                XCTAssertTrue(screen.editing, label)
                guard let field = window.field, field.session != 0,
                      let binding = screen.runtime.value(of: "note")?.asString else {
                    XCTFail("Missing field or binding at \(label)")
                    return false
                }
                if first == nil {
                    first = field.session
                    window.perform {
                        screen.wakeForReading()
                        XCTAssertEqual(screen.rustFieldElement?.style.id, id, label)
                    }
                }
                XCTAssertEqual(screen.editorSession, field.session, label)
                XCTAssertEqual(first, field.session, label)
                let expected: [Value] = step.submitted.map { text in
                    let args: [Value] = noPayload ? [] : [.string(payload ?? text)]
                    return [.list([.string(event)] + args)]
                } ?? []
                let actions = screen.runtime.userActions - before
                print("SUBMIT Rust \(label) field=\(id) textUnits=\(field.text.utf16.count) bindingUnits=\(binding.utf16.count) selection=\(field.anchor)..\(field.caret) marked=\(field.marked != nil) emits=\(emits.count) direct=\(direct) actions=\(actions) window=\(offers) returned=\(returns)")
                XCTAssertEqual(field.text, step.text, label)
                XCTAssertEqual(field.marked, step.marked, label)
                XCTAssertEqual(Screen.composesInRust, step.marked != nil, label)
                XCTAssertEqual([field.anchor, field.caret], [step.caret, step.caret], label)
                XCTAssertEqual(binding, step.binding, label)
                XCTAssertEqual(emits, expected, label)
                XCTAssertEqual(direct, Array(repeating: true, count: expected.count), label)
                XCTAssertEqual(actions, UInt64(expected.count), label)
                XCTAssertEqual(offers, step.offered ? 1 : 0, label)
                XCTAssertEqual(returns, step.returned ? 1 : 0, label)
                checked += 1
            }
            guard index < steps.count else { return false }
            emits = []
            direct = []
            offers = 0
            returns = 0
            before = screen.runtime.userActions
            window.perform {
                let session = window.field?.session ?? 0
                switch steps[index].input {
                case let .click(y): screen.click(CGPoint(x: 120, y: CGFloat(y)))
                case let .type(text): screen.edit(0, session: session, range: nil, text: text, selected: nil)
                case let .mark(text): screen.edit(1, session: session, range: nil, text: text, selected: nil)
                case let .caret(offset): screen.edit(3, session: session, range: offset..<offset, text: "", selected: nil)
                case .release: screen.releaseFieldKey("enter")
                case .escape: screen.key("escape", modifiers: 0)
                case let .busy(waiting): screen.change(0) { $0.set("waiting", .bool(waiting)) }
                case let .enter(flags, take):
                    if let take { screen.key("enter", modifiers: flags) { offers += 1; return take } }
                    else { screen.key("enter", modifiers: flags) }
                }
                XCTAssertTrue(Screen.rustTypist === screen, "\(scenario) immediately after \(steps[index].name)")
            }
            return true
        })
        XCTAssertEqual(checked, steps.count, scenario)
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

    func testSubmitEventsMarkedReturnRepeats() throws {
        try checkSubmitEvents("repeat", """
        meta returnKey = "primary"
        state note = ""
        TextField("Details", text: $note).limit(3).id("comment").frame(width: 300, height: 100)
            .onTap { emit("submit", "comment") }
        """, id: "comment", event: "submit", payload: "comment", [
            .init("focus", .click(50), ""),
            .init("prefix", .type("12"), "12"),
            .init("preedit", .mark("猫ab"), "12猫ab", binding: "12", marked: 2..<5),
            .init("commit", .enter(0, window: true), "12猫", submitted: "12猫"),
            .init("held", .enter(32, window: true), "12猫", submitted: "12猫"),
            .init("fresh", .enter(0, window: true), "12猫", offered: true),
            .init("held after fresh", .enter(32, window: true), "12猫", offered: true),
            .init("new preedit", .mark("界"), "12猫界", binding: "12猫", marked: 3..<4),
            .init("second commit", .enter(0, window: true), "12猫", submitted: "12猫"),
            .init("release", .release, "12猫"),
            .init("repeat after release", .enter(32, window: true), "12猫", offered: true)
        ])
    }

    func testSubmitEventsPickerHexReplacement() throws {
        try checkSubmitEvents("picker", """
        state note = ""
        TextField("Hex", text: $note).id("picker-hex").frame(width: 300, height: 100)
            .onTap {
                emit("pickerHexEntered")
                note = upper(trim(note))
            }
        """, id: "picker-hex", event: "pickerHexEntered", noPayload: true, [
            .init("focus", .click(50), ""),
            .init("raw hex", .type(" ab12cd "), " ab12cd "),
            .init("middle", .caret(3), " ab12cd ", caret: 3),
            .init("normalize", .enter(0), "AB12CD", submitted: " ab12cd ", caret: 2),
            .init("next character", .type("f"), "ABf12CD", caret: 3)
        ])
    }

    private func rustRemoveSteps(_ source: String, _ size: CGSize, _ acts: [(name: String, act: Act)]) throws -> [String] {
        prepareDesktopText()
        let window = TestRenderWindow(), screen = try open(source, size)
        window.screen = screen
        var log: [String] = [], heard = ""
        Screen.copy = { heard += " copied \($0)"; return true }
        screen.hear { heard += Self.describeEvent($0, $1) }
        defer { window.perform { screen.unfocus() } }
        _ = try captureData(size, frame: { scale in
            window.perform { screen.frame(size, scale: scale, time: 0) }
        }, step: { index in
            self.checkRustPage(screen, "Backspace frame \(index)")
            guard index < acts.count else { return false }
            window.perform { acts[index].act(screen) }
            log.append("\(acts[index].name): \(screen.runtime.value(of: "note")?.text ?? "") \(screen.editing) \(window.field?.isSecret == true)\(heard)")
            heard = ""
            return true
        })
        return log
    }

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
        let result = try rustRemoveSteps(source, CGSize(width: 240, height: 80), actions)
        XCTAssertEqual(result, ["open: x false false", "click: x true false", "route: x true false", "home: x true false", "start: x true false", "end: x true false", "erase:  true false", "forward:  true false", "empty: R true false removed[R]", "next: R true false", "type: Rz true false", "all: Rz true false", "copy: Rz true false copied Rz", "erase2:  true false", "empty2: RR true false removed[RR]", "last: RR true false"])
        guard result.count == actions.count else { return XCTFail("Missing Backspace steps") }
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
        let result = try rustRemoveSteps(source, CGSize(width: 240, height: 80), actions)
        XCTAssertEqual(result, ["listen:  false false", "second:  true false", "end:  true false", "erase:  true false", "empty:  true false", "remove:  true false moveFocus[first]", "settle:  true false", "type: z true false", "check: z true false", "select: z true false", "copy: z true false copied z"])
        guard result.count == actions.count else { return XCTFail("Missing Backspace steps") }
        XCTAssertEqual(result.filter { $0.contains("moveFocus[") }.count, 1)
        XCTAssertTrue(result[5].contains("moveFocus[first]"))
        XCTAssertTrue(result[10].contains("copied z"))
        XCTAssertFalse(result.joined().contains("wrong["))
    }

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
        prepareDesktopText()
        let steps = ["open", "focus", "marked", "submitted", "settled", "next", "repeat", "typed", "finished"]
        let screen = try open(source, size), window = TestRenderWindow()
        window.screen = screen
        screen.clock.uptime = { 0 }
        var events: [Value] = [], direct: [Bool] = []
        var offers = 0, returns = 0, first: UInt32 = 0, checked = 0
        let initial = screen.runtime.userActions
        screen.returned = { returns += 1 }
        screen.emitted = { [weak screen] name, args in
            direct.append(screen?.runtime.isHandlingDirectInput == true)
            events.append(.list([.string(name)] + args))
            if name == "sent", focusNext { screen?.wantFocus("next", selectAll: false) }
            return true
        }
        defer { window.perform { screen.unfocus() } }
        _ = try captureData(size, frame: { scale in
            window.perform { screen.frame(size, scale: scale, time: 0) }
        }, step: { index in
            let label = "\(scenario) \(steps[index])"
            let session = window.field?.session ?? 0
            let live = session != 0
            let firstField = (1...2).contains(index)
            let nextField = index >= 5 || (focusNext && index >= 3)
            let shouldEdit = firstField || nextField
            let note = screen.runtime.value(of: "note")?.text
            let reply = screen.runtime.value(of: "reply")?.text
            let sent = index >= 3
            var expected: [Value] = []
            if sent { expected.append(.list([.string("sent"), .string("猫")])) }
            if index == 8 { expected.append(.list([.string("reply"), .string("z")])) }
            self.checkRustPage(screen, label)
            XCTAssertEqual(events, expected, label)
            XCTAssertEqual(direct, Array(repeating: true, count: expected.count), label)
            XCTAssertEqual(screen.runtime.userActions - initial, UInt64(expected.count), label)
            XCTAssertEqual(offers, index >= 6 ? 1 : 0, label)
            XCTAssertEqual(returns, 0, label)
            XCTAssertEqual(screen.editing, shouldEdit, label)
            XCTAssertEqual(Screen.rustTypist === screen, shouldEdit, label)
            XCTAssertEqual(live, shouldEdit, label)
            XCTAssertEqual(screen.editorSession ?? 0, session, label)
            XCTAssertEqual(Screen.composesInRust, index == 2, label)
            XCTAssertEqual(window.field?.marked != nil, index == 2, label)
            XCTAssertEqual(live && session == first, index == 2, label)
            XCTAssertEqual(screen.runtime.value(of: "done"), .bool(sent), label)
            XCTAssertEqual(note, sent ? "猫" : "", label)
            XCTAssertEqual(reply, index >= 7 ? "z" : "", label)
            print("SUBMIT Rust \(label) emits=\(events.count) direct=\(direct) window=\(offers) returned=\(returns) live=\(live) same=\(live && session == first) marked=\(Screen.composesInRust)")
            checked += 1
            guard index < steps.count - 1 else { return false }
            window.perform {
                switch index {
                case 0:
                    screen.click(CGPoint(x: 120, y: 25))
                case 1:
                    XCTAssertTrue(live, label)
                    first = session
                    screen.edit(1, session: session, range: nil, text: "猫x", selected: nil)
                case 2:
                    XCTAssertNotNil(window.field?.marked, label)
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
        XCTAssertEqual(checked, steps.count, scenario)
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


#if os(Linux) || os(Windows)
// Append to RustHostedPageTests.swift on a revision including ee6f0222d.
// Build with LOOM_NO_SWIFT_ENGINE=0 and run with TG_RUST_ONLY=0.
extension RustHostedPageTests {
    func testSubmitEventsBusyParentSwift() throws {
        try checkBusyHost(rustChild: false)
    }

    func testSubmitEventsBusyParentRust() throws {
        try checkBusyHost(rustChild: true)
    }

    private func checkBusyHost(rustChild: Bool) throws {
        guard !RustHostedPage.rustOnly else {
            return XCTFail("This probe needs a Swift-capable parent. Check LOOM_NO_SWIFT_ENGINE and TG_RUST_ONLY.")
        }
        prepareDesktopText()
        let previous = RustHostedPage.isOn
        defer { RustHostedPage.isOn = previous }
        RustHostedPage.isOn = rustChild
        let size = CGSize(width: 300, height: 80)
        let child = try open("""
        state note = ""
        TextField("Message", text: $note).id("composer").frame(width: 300, height: 80).onTap { emit("send", note) }
        """, size)
        let parent = try open("""
        state waiting = false
        VStack(spacing: 0) {
            Media("screen:child").frame(width: 300, height: 80)
        }.busy(waiting)
        """, size, ["screen:child": child])
        let window = TestRenderWindow()
        window.screen = parent
        for page in [parent, child] { page.clock.uptime = { 0 } }
        var emits: [Value] = [], offers = 0, returns = 0, checked = 0
        var editor: UInt32?, actions: UInt64 = 0
        let renderer = rustChild ? "Rust" : "Swift"
        child.returned = { returns += 1 }
        parent.returned = { returns += 1 }
        child.emitted = { name, args in
            emits.append(.list([.string(name)] + args))
            return true
        }
        defer { window.perform { child.unfocus() } }
        _ = try captureData(size, frame: { scale in
            window.perform { parent.frame(size, scale: scale, time: 0) }
        }, step: { frame in
            let label = "\(renderer) child, frame \(frame)"
            let busy = frame == 3 || frame == 4
            guard !parent.drawsRustPage, parent.nested["screen:child"] === child,
                  child.parent === parent, let slot = child.hostElement,
                  child.drawsRustPage == rustChild else {
                XCTFail("\(label) missing expected renderer or child. Parent Rust=\(parent.drawsRustPage) refusal=\(parent.fallbackReason ?? "-"), child Rust=\(child.drawsRustPage) refusal=\(child.fallbackReason ?? "-")")
                return false
            }
            if rustChild {
                XCTAssertNotNil(parent.fallbackReason, label)
                XCTAssertNotNil(child.hostedPage?.handle, label)
                XCTAssertNil(child.fallbackReason, label)
                XCTAssertNil(child.painter.field, label)
            }
            XCTAssertEqual(parent.runtime.value(of: "waiting"), .bool(busy), label)
            XCTAssertEqual(parent.isBusy(slot), busy, label)
            if frame > 0 {
                guard let field = window.field, field.session != 0, child.editing,
                      parent.keyboardChild === child, child.editorSession == field.session else {
                    XCTFail("\(label) child lost its editor or keyboard route")
                    return false
                }
                if editor == nil { editor = field.session }
                XCTAssertEqual(editor, field.session, label)
                XCTAssertEqual(Screen.rustTypist === child, rustChild, label)
                if rustChild { window.perform { child.wakeForReading() } }
                guard let element = rustChild ? child.rustFieldElement : child.painter.field?.element else {
                    XCTFail("\(label) missing live field")
                    return false
                }
                XCTAssertEqual(element.style.id, "composer", label)
                XCTAssertEqual(child.isBusy(element), busy, label)
                let expected = frame == 1 ? "" : frame < 6 ? "hi" : "hi!"
                XCTAssertEqual(field.text, expected, label)
                XCTAssertEqual(child.runtime.value(of: "note"), .string(expected), label)
                XCTAssertEqual(offers, frame < 4 ? 0 : frame < 7 ? 1 : 2, label)
                XCTAssertEqual(returns, 0, label)
                let expectedEmits: [Value] = frame == 7 ? [.list([.string("send"), .string("hi!")])] : []
                XCTAssertEqual(emits, expectedEmits, label)
                if frame == 4 || frame == 7 {
                    let delta = child.runtime.userActions - actions
                    print("BUSY \(label) parentBusy=\(parent.isBusy(slot)) inherited=\(child.isBusy(element)) active=\(child.editing) offers=\(offers) returns=\(returns) emits=\(emits.count) actions=\(delta)")
                    XCTAssertEqual(delta, busy ? 0 : 1, label)
                }
            }
            checked += 1
            guard frame < 7 else { return false }
            window.perform {
                switch frame {
                case 0: parent.click(CGPoint(x: 120, y: 40))
                case 1, 5: parent.edit(0, session: editor ?? 0, range: nil, text: frame == 1 ? "hi" : "!", selected: nil)
                case 2, 4: parent.change(0) { $0.set("waiting", .bool(frame == 2)) }
                case 3, 6:
                    actions = child.runtime.userActions
                    parent.key("enter", modifiers: 0) { offers += 1; return false }
                    parent.releaseFieldKey("enter")
                default: XCTFail(label)
                }
            }
            return true
        })
        XCTAssertEqual(checked, 8, renderer)
    }
}
#endif
