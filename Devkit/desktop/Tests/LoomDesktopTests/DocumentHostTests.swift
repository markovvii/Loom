#if os(Linux) || os(Windows)
import LoomCompiler
import LoomCore
@testable import LoomDesktop
import LoomUI
import XCTest

final class DocumentHostTests: XCTestCase {
    func testAHostUpdatesTheMountedDocumentAndReportsTheCurrentViewport() throws {
        let document = try LoomCompiler.compile("""
        state title = "Before"
        VStack { Text(title).id("title") }
        """)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
        let host: any LoomDocumentHost = screen
        screen.frame(screen.initialSize, scale: 1, time: 0)
        XCTAssertEqual(host.bounds.size, screen.initialSize)
        host.runtime.set("title", .string("After"))
        host.updateNow()
        let resized = CGSize(width: 400, height: 160)
        screen.frame(resized, scale: 1, time: 1)
        XCTAssertEqual(host.bounds.size, resized)
        XCTAssertEqual(screen.element(withId: "title")?.style.text, "After")
    }

    func testASourceCanReadItsOwnDocumentWhenTheScreenOpens() throws {
        let library = LoomLibrary(name: "signup", summary: "", functions: [
            LoomFunction("preview", [], kind: .source, access: .public, summary: "")
        ])
        let libraries = LoomLibraries([library])
        var starts = 0
        libraries.implementSource("signup.preview") { _, call, update in
            starts += 1
            if starts == 1, let host = call.origin as? any LoomDocumentHost {
                update(host.runtime.value(of: "photo") ?? .null)
            }
            return {}
        }
        let document = try LoomCompiler.compile("""
        import signup
        state photo = "draft"
        state preview = "" from signup.preview()
        Text(preview)
        """, libraries: libraries)
        let fixture = Screen.Fixture(document: document, scenario: Scenario(), registry: libraries, libraries: { $0 }, prepare: { _ in })
        let screen = try Screen(Options(["signup.loom"]), fixture: fixture)
        XCTAssertEqual(screen.runtime.value(of: "preview"), .string("draft"))
        XCTAssertEqual(starts, 1)
    }

    func testSecretInputCanBeFilledAndSubmittedByTheHostOrTheKeyboard() throws {
        let document = try LoomCompiler.compile("""
        state edits = []
        VStack {
            TextField("Password").secure(true).secretField("password").id("entry")
                .onChange { edits = edits + [newValue] }
        }
        """)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
        let host: any LoomSecretFieldHost = screen
        let field = host.secretField("password")
        var attachments = 0, submissions: [String] = [], legacy: [String] = []
        field.onAttach = { attachments += 1 }
        field.onSubmit = { submissions.append($0) }
        screen.submitted = { legacy.append("\($0) \($1)") }
        XCTAssertFalse(field.isAttached)
        screen.frame(screen.initialSize, scale: 1, time: 0)
        XCTAssertTrue(host.secretField("password") === field)
        XCTAssertTrue(field.isAttached)
        field.set("draft")
        XCTAssertTrue(field.focus())
        field.submit()
        field.clear()
        XCTAssertEqual(field.text, "")
        XCTAssertEqual(host.runtime.value(of: "edits"), .list([]))
        screen.type("typed")
        screen.key("enter", modifiers: 0)
        screen.frame(screen.initialSize, scale: 1, time: 1)
        XCTAssertEqual(attachments, 1)
        XCTAssertEqual(field.text, "typed")
        XCTAssertEqual(submissions, ["draft", "typed"])
        XCTAssertEqual(legacy, ["password draft", "password typed"])
        XCTAssertEqual(host.runtime.value(of: "edits"), .list([.record(["kind": .string("type"), "length": .int(5)])]))
    }

    func testCodeBindingLosesTheOldValueAndReattachesOnlyToASecretField() throws {
        let document = try LoomCompiler.compile("""
        state shown = true
        VStack {
            if shown {
                CodeField(count: 4).secretField("code").id("entry").frame(width: 204, height: 40)
            } else {
                TextField("Name").id("code")
            }
        }
        """)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
        let host: any LoomSecretFieldHost = screen
        let field = host.secretField("code")
        var attachments = 0, submissions: [String] = []
        field.onAttach = { attachments += 1 }
        field.onSubmit = { submissions.append($0) }
        screen.frame(screen.initialSize, scale: 1, time: 0)
        field.set("1234")
        field.submit()
        XCTAssertEqual(submissions, ["1234"])
        host.runtime.set("shown", .bool(false))
        screen.frame(screen.initialSize, scale: 1, time: 1)
        XCTAssertFalse(field.isAttached)
        XCTAssertFalse(field.focus())
        XCTAssertEqual(field.text, "")
        field.set("9876")
        field.submit()
        XCTAssertEqual(screen.text("code"), "")
        host.runtime.set("shown", .bool(true))
        screen.frame(screen.initialSize, scale: 1, time: 2)
        XCTAssertTrue(field.isAttached)
        XCTAssertEqual(attachments, 2)
        XCTAssertEqual(field.text, "")
        XCTAssertTrue(field.focus())
        screen.type("5678")
        XCTAssertEqual(submissions, ["1234", "5678"])
    }

    func testBindingAfterLayoutDoesNotKeepTheScreenAlive() throws {
        let document = try LoomCompiler.compile(#"VStack { TextField("Password").secretField("password") }"#)
        weak var mounted: Screen?
        var field: LoomSecretField?
        do {
            let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
            mounted = screen
            screen.frame(screen.initialSize, scale: 1, time: 0)
            field = screen.secretField("password")
            XCTAssertTrue(try XCTUnwrap(field).isAttached)
            field?.set("temporary")
            XCTAssertEqual(field?.text, "temporary")
        }
        XCTAssertNil(mounted)
        let released = try XCTUnwrap(field)
        XCTAssertFalse(released.isAttached)
        XCTAssertFalse(released.focus())
        XCTAssertEqual(released.text, "")
    }

    func testSecretAndOrdinaryFieldsWithTheSameNameStaySeparateInEitherOrder() throws {
        let secret = #"TextField("Password").secure(true).secretField("password").id("entry")"#
        let ordinary = #"TextField("Nonsecret").id("password")"#
        for fields in [[secret, ordinary], [ordinary, secret]] {
            let document = try LoomCompiler.compile("VStack {\n" + fields.joined(separator: "\n") + "\n}")
            let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
            let host: any LoomSecretFieldHost = screen
            let field = host.secretField("password")
            var submissions: [String] = []
            field.onSubmit = { submissions.append($0) }
            screen.frame(screen.initialSize, scale: 1, time: 0)
            XCTAssertTrue(field.focus())
            field.set("Synthetic-1a2b")
            field.submit()
            screen.frame(screen.initialSize, scale: 1, time: 1)
            XCTAssertEqual(submissions, ["Synthetic-1a2b"])
            XCTAssertEqual(screen.accessNodes().first(where: \.focused)?.label, "Password")
            XCTAssertEqual(screen.accessNodes().map(\.value), ["", ""])
            screen.setText("password", "Legacy")
            screen.submit("password")
            screen.frame(screen.initialSize, scale: 1, time: 2)
            XCTAssertEqual(submissions, ["Synthetic-1a2b", "Legacy"])
            XCTAssertEqual(screen.accessNodes().map(\.value), ["", ""])
        }
    }

    func testHostCodeInputNormalizesDigitsAndSubmitsOnlyACompleteCode() throws {
        let document = try LoomCompiler.compile(#"VStack { CodeField(count: 4).secretField("code") }"#)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
        let field = screen.secretField("code")
        var submissions: [String] = []
        field.onSubmit = { submissions.append($0) }
        screen.frame(screen.initialSize, scale: 1, time: 0)
        field.set("1a2b")
        field.submit()
        XCTAssertEqual(field.text, "12")
        XCTAssertTrue(submissions.isEmpty)
        field.set("١٢3456789")
        XCTAssertEqual(field.text, "1234")
        field.submit()
        XCTAssertEqual(submissions, ["1234"])
    }

    func testChangingAFieldsRoleDoesNotExposeThePreviousValue() throws {
        let document = try LoomCompiler.compile("""
        state hidden = true
        VStack { TextField("Input").secretField(hidden ? "key" : "").id("key") }
        """)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
        let field = screen.secretField("key")
        screen.frame(screen.initialSize, scale: 1, time: 0)
        XCTAssertTrue(field.focus())
        field.set("Synthetic")
        screen.runtime.set("hidden", .bool(false))
        screen.frame(screen.initialSize, scale: 1, time: 1)
        XCTAssertFalse(field.isAttached)
        XCTAssertEqual(screen.accessNodes().first?.value, "")
        XCTAssertTrue(screen.focus(on: "key"))
        screen.type("Public")
        screen.runtime.set("hidden", .bool(true))
        screen.frame(screen.initialSize, scale: 1, time: 2)
        XCTAssertTrue(field.isAttached)
        XCTAssertEqual(field.text, "")
        field.set("Second")
        screen.runtime.set("hidden", .bool(false))
        screen.frame(screen.initialSize, scale: 1, time: 3)
        XCTAssertEqual(screen.accessNodes().first?.value, "Public")
    }

    func testAFieldRequestedDuringAttachmentIsReadyInTheSameFrame() throws {
        let document = try LoomCompiler.compile("""
        VStack {
            TextField("First").secretField("a")
            TextField("Second").secretField("b")
        }
        """)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
        let first = screen.secretField("a")
        var second: LoomSecretField?
        var calls = 0
        first.onAttach = { [weak screen] in
            calls += 1
            second = screen?.secretField("b")
            second?.onAttach = { [weak screen] in
                calls += 1
                XCTAssertTrue(screen?.secretField("a").isAttached == true)
            }
        }
        screen.frame(screen.initialSize, scale: 1, time: 0)
        XCTAssertTrue(try XCTUnwrap(second).isAttached)
        XCTAssertTrue(screen.secretField("b") === second)
        screen.frame(screen.initialSize, scale: 1, time: 1)
        XCTAssertEqual(calls, 2)
    }

    func testValuesSetBeforeLayoutReachTheRightKindOfField() throws {
        let document = try LoomCompiler.compile("""
        VStack {
            TextField("Name").id("name")
            TextField("Password").secretField("proxy.password")
        }
        """)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
        screen.setText("name", "Public")
        screen.setText("proxy.password", "Synthetic")
        XCTAssertEqual(screen.text("name"), "Public")
        screen.frame(screen.initialSize, scale: 1, time: 0)
        XCTAssertEqual(screen.accessNodes().map(\.value), ["Public", ""])
        XCTAssertEqual(screen.secretField("proxy.password").text, "Synthetic")
    }

    func testAReusedEditorCannotCarryASecretIntoAnOnChangeField() throws {
        let document = try LoomCompiler.compile("""
        state hidden = true
        state events = []
        VStack {
            TextField("Input").secretField(hidden ? "key" : "")
                .onChange { events = events + [newValue] }
        }
        """)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
        let field = screen.secretField("key")
        screen.frame(screen.initialSize, scale: 1, time: 0)
        XCTAssertTrue(field.focus())
        field.set("Synthetic")
        screen.runtime.set("hidden", .bool(false))
        screen.frame(screen.initialSize, scale: 1, time: 1)
        XCTAssertFalse(field.isAttached)
        XCTAssertEqual(screen.accessNodes().first?.value, "")
        XCTAssertEqual(screen.runtime.value(of: "events"), .list([]))
    }

    func testSynchronousLayoutRetiresASecretEditorBeforeTheNextFrame() throws {
        let document = try LoomCompiler.compile("""
        state hidden = true
        VStack { TextField("Input").secretField(hidden ? "key" : "").id("key") }
        """)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
        let host: any LoomSecretFieldHost = screen
        let field = host.secretField("key")
        screen.frame(screen.initialSize, scale: 1, time: 0)
        let verbose = Log.verbose, record = Log.record
        defer { Log.verbose = verbose; Log.record = record }
        var messages: [String] = []
        Log.verbose = true
        Log.record = { messages.append($0) }
        for update in [host.updateNow, screen.relayout, screen.layOut] {
            XCTAssertTrue(field.focus())
            field.set("Synthetic")
            host.runtime.set("hidden", .bool(false))
            update()
            XCTAssertNil(screen.painter.field)
            XCTAssertFalse(field.isAttached)
            XCTAssertEqual(field.text, "")
            XCTAssertEqual(screen.accessNodes().first?.value, "")
            screen.key("left", modifiers: 0)
            XCTAssertNil(screen.painter.field)
            XCTAssertFalse(messages.contains { $0.contains("Synthetic") })
            host.runtime.set("hidden", .bool(true))
            update()
            XCTAssertTrue(field.isAttached)
            XCTAssertEqual(field.text, "")
        }
    }

    func testResizingACodeFieldTruncatesTheStoredAndFocusedCode() throws {
        let document = try LoomCompiler.compile("""
        state length = 6
        VStack { CodeField(count: length).secretField("code") }
        """)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
        let field = screen.secretField("code")
        var submissions: [String] = []
        field.onSubmit = { submissions.append($0) }
        screen.frame(screen.initialSize, scale: 1, time: 0)
        XCTAssertTrue(field.focus())
        field.set("123456")
        screen.runtime.set("length", .int(4))
        screen.updateNow()
        XCTAssertEqual(field.text, "1234")
        XCTAssertEqual(screen.painter.field?.edit.text, "1234")
        field.submit()
        screen.frame(screen.initialSize, scale: 1, time: 1)
        screen.key("enter", modifiers: 0)
        XCTAssertEqual(submissions, ["1234", "1234"])
        screen.runtime.set("length", .int(6))
        screen.updateNow()
        XCTAssertEqual(screen.painter.field?.edit.limit, 6)
        field.submit()
        XCTAssertEqual(field.text, "1234")
        XCTAssertEqual(submissions, ["1234", "1234"])
    }

    func testLegacyValuesWaitForTheirFieldAndNeverPopulateAPublicNamesake() throws {
        let document = try LoomCompiler.compile("""
        state ready = false
        VStack {
            TextField("Public").id("key")
            if ready {
                TextField("Password").secretField("key")
                TextField("Name").id("name")
            }
        }
        """)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 140), state: [:])
        let field = screen.secretField("key")
        screen.setText("name", "Public name")
        screen.setText("key", "Synthetic")
        screen.frame(screen.initialSize, scale: 1, time: 0)
        XCTAssertFalse(field.isAttached)
        XCTAssertEqual(screen.accessNodes().map(\.value), [""])
        screen.setText("key", "Second")
        XCTAssertEqual(screen.accessNodes().map(\.value), [""])
        screen.runtime.set("ready", .bool(true))
        screen.updateNow()
        XCTAssertTrue(field.isAttached)
        XCTAssertEqual(field.text, "Second")
        XCTAssertEqual(screen.accessNodes().map(\.value), ["", "", "Public name"])
    }

    func testAttachmentCanHideItsFieldSynchronouslyWithoutReenteringAttachment() throws {
        let document = try LoomCompiler.compile("""
        state hidden = true
        VStack { TextField("Input").secretField(hidden ? "key" : "").id("key") }
        """)
        let screen = try Screen(document: document, title: "", size: CGSize(width: 300, height: 100), state: [:])
        let field = screen.secretField("key")
        var attachments = 0
        field.onAttach = { [weak screen, weak field] in
            guard let screen, let field else { return }
            attachments += 1
            field.set("Synthetic")
            screen.runtime.set("hidden", .bool(false))
            screen.updateNow()
            XCTAssertFalse(field.isAttached)
            XCTAssertEqual(field.text, "")
            XCTAssertEqual(screen.accessNodes().first?.value, "")
        }
        screen.frame(screen.initialSize, scale: 1, time: 0)
        XCTAssertEqual(attachments, 1)
        XCTAssertFalse(field.isAttached)
    }
}
#endif
