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
