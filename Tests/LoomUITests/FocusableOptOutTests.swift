import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class FocusableOptOutTests: XCTestCase {
    var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.contentView = nil; $0.close() }
        windows = []
    }

    private func makeView(_ body: String) throws -> LoomView {
        let doc = try Document(data: LoomCompiler.compile("""
        state taps = 0
        state size = 0.5
        state text = ""
        state tabbable = false
        \(body)
        """).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        return view
    }

    private func event(_ view: LoomView, _ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func press(_ view: LoomView, _ keyCode: UInt16, _ characters: String) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
        view.keyDown(with: e)
    }

    private func tab(_ view: LoomView) { press(view, 48, "\t") }

    private let picker = """
    ZStack(alignment: .topLeading) {
        Rect().frame(width: 32, height: 32).margin(leading: 20, top: 20).onTap { taps += 1 }.id("close")
        Rect().frame(width: 32, height: 32).margin(leading: 100, top: 20).onTap { taps += 1 }.focusable(false).id("swatch")
        Button("Done") { taps += 10 }.margin(leading: 160, top: 20).focusable(false).id("done")
        Slider(size).frame(width: 100, height: 20).margin(leading: 220, top: 20).onChange { size = newValue }.focusable(false).id("slider")
        TextField("Hex", text: $text).frame(width: 100, height: 22).margin(leading: 20, top: 100).id("hex")
    }
    """

    func testOptedOutControlsLeaveTheTabOrder() throws {
        let view = try makeView(picker)
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["close", "hex"])
    }

    func testWithoutTheModifierEveryControlIsATabStop() throws {
        let view = try makeView(picker.replacingOccurrences(of: ".focusable(false)", with: ""))
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["close", "swatch", "done", "slider", "hex"])
        let explicit = try makeView(picker.replacingOccurrences(of: ".focusable(false)", with: ".focusable()"))
        XCTAssertEqual(explicit.focusables().map { $0.style.id }, ["close", "swatch", "done", "slider", "hex"])
    }

    func testTabSkipsOptedOutControls() throws {
        let view = try makeView("""
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 32, height: 32).margin(leading: 20, top: 20).onTap { taps += 1 }.id("close")
            Rect().frame(width: 32, height: 32).margin(leading: 100, top: 20).onTap { taps += 1 }.focusable(false).id("swatch")
            Rect().frame(width: 32, height: 32).margin(leading: 160, top: 20).onTap { taps += 1 }.id("eyedropper")
        }
        """)
        tab(view)
        XCTAssertEqual(view.focused?.style.id, "close")
        tab(view)
        XCTAssertEqual(view.focused?.style.id, "eyedropper")
        tab(view)
        XCTAssertEqual(view.focused?.style.id, "close")
    }

    func testAnOptedOutViewStillTapsWithTheMouse() throws {
        let view = try makeView(picker)
        view.mouseDown(with: event(view, .leftMouseDown, CGPoint(x: 116, y: 36)))
        view.mouseUp(with: event(view, .leftMouseUp, CGPoint(x: 116, y: 36)))
        XCTAssertEqual(view.runtime.value(of: "taps")?.asInt, 1)
        XCTAssertNil(view.focused)
    }

    func testTabSkipsDisabledViewsAndMovesOnFromOneThatBecameDisabled() throws {
        let view = try makeView("""
        VStack {
            Button("First") {}.id("first")
            Button("Save") {}.disabled(tabbable).id("save")
            Rect().frame(width: 32, height: 32).onTap { taps += 1 }.disabled(true).id("row")
            Toggle(value: false).onTap { taps += 1 }.disabled(true).id("toggle")
            Button("Last") {}.id("last")
        }
        """)
        view.focus(view.element(id: "save"))
        view.runtime.set("tabbable", .bool(true))
        view.updateNow()
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["first", "last"])
        tab(view)
        XCTAssertEqual(view.focused?.style.id, "last")
    }

    func testKeysRunTheRowAndEachControlInsideItSeparately() throws {
        let view = try makeView("""
        state log = []
        VStack {
            for i in range(2) key i {
                HStack {
                    Button("Accept") { log = log + ["accept \\(i)"] }.id("accept\\(i)")
                    Text("Decline").onTap { log = log + ["decline \\(i)"] }.id("decline\\(i)")
                }.onTap { log = log + ["row \\(i)"] }.id("row\\(i)")
            }
        }
        """)
        let row = try XCTUnwrap(view.element(id: "row0"))
        let elements = view.accessibilityChildren()?.count
        for (code, characters) in [(UInt16(36), "\r"), (49, " ")] {
            view.runtime.set("log", .list([]))
            view.focus(nil)
            for _ in 0..<6 {
                tab(view)
                press(view, code, characters)
            }
            XCTAssertEqual(view.runtime.value(of: "log")?.asList?.compactMap(\.asString), ["row 0", "accept 0", "decline 0", "row 1", "accept 1", "decline 1"])
        }
        tab(view)
        XCTAssertTrue(view.focused === row)
        XCTAssertEqual(view.accessibilityChildren()?.count, elements)
    }

    func testAScreenReaderHearsAndPressesTheFocusedControlInsideARow() throws {
        let view = try makeView("""
        state log = []
        state on = true
        VStack {
            HStack {
                Text("Anna")
                Button("Accept") { log = log + ["accept"] }.id("accept")
                Text("Decline").onTap { log = log + ["decline"] }
                Toggle(isOn: $on)
                Image("probe").onTap { log = log + ["image"] }
                Text("Hidden").accessibility(role: "none").onTap { }
            }.onTap { log = log + ["row"] }
            Button("Last") { }
        }
        """)
        func rows() -> [LoomAccessibilityElement] { view.accessibilityChildren()?.compactMap { $0 as? LoomAccessibilityElement } ?? [] }
        func heard() throws -> LoomAccessibilityElement {
            tab(view)
            return try XCTUnwrap(view.accessibilityFocusedUIElement as? LoomAccessibilityElement)
        }
        let row = try XCTUnwrap(rows().first)
        XCTAssertEqual(rows().map { $0.accessibilityLabel() }, ["Anna, Accept, Decline", "Last"])
        XCTAssertTrue(try heard() === row)
        XCTAssertNil(row.accessibilityChildren())
        for (label, role) in [("Accept", NSAccessibility.Role.button), ("Decline", .button), ("Anna, Accept, Decline", .checkBox), ("", .button)] {
            let control = try heard()
            XCTAssertEqual(control.accessibilityLabel(), label)
            XCTAssertEqual(control.accessibilityRole(), role)
            XCTAssertTrue(control.accessibilityParent() as AnyObject? === row)
            XCTAssertEqual(row.accessibilityChildren()?.count, 1)
            XCTAssertTrue(row.accessibilityChildren()?.first as AnyObject? === control)
            XCTAssertTrue(view.accessibilityFocusedUIElement as AnyObject? === control)
            XCTAssertFalse(control.accessibilityFrame().isEmpty)
            XCTAssertTrue(control.accessibilityPerformPress())
            view.updateNow()
            XCTAssertEqual(rows().map { $0.accessibilityLabel() }, ["Anna, Accept, Decline", "Last"])
        }
        XCTAssertEqual(view.runtime.value(of: "log")?.asList?.compactMap(\.asString), ["accept", "decline", "image"])
        XCTAssertEqual(view.runtime.value(of: "on"), .bool(false))
        XCTAssertEqual(try heard().accessibilityLabel(), "Last")
        XCTAssertNil(row.accessibilityChildren())
        XCTAssertTrue(try heard() === row)
        XCTAssertNil(row.accessibilityChildren())
    }

    func testAScreenReaderIsToldAboutEachFocusChange() throws {
        let view = try makeView("""
        VStack {
            HStack { Text("Anna"); Button("Accept") { }.id("accept") }.onTap { }
            Button("Last") { }
        }
        """)
        var told: [String?] = []
        view.focusAnnouncer = { told.append($0.accessibilityLabel()) }
        view.window?.makeFirstResponder(view)
        tab(view)
        XCTAssertEqual(told, view.readsSensitive ? ["Anna"] : [])
        told = []
        view.focus(nil)
        _ = view.accessibilityChildren()
        for _ in 0..<4 { tab(view) }
        XCTAssertEqual(told, ["Anna", "Accept", "Last", "Anna"])
        view.focus(view.focused)
        XCTAssertEqual(told.count, 4)
    }

    func testFocusChangesNameTheRowsThatScrollingCreated() throws {
        let view = try makeView("""
        ScrollView {
            List(spacing: 0) {
                for i in range(100) key i {
                    HStack { Text("Row \\(i)"); Button("Open \\(i)") { } }.frame(height: 40).onTap { }
                }
            }
        }
        """)
        var told: [String?] = []
        view.focusAnnouncer = { told.append($0.accessibilityLabel()) }
        view.window?.makeFirstResponder(view)
        _ = view.accessibilityChildren()
        for _ in 0..<30 { tab(view) }
        XCTAssertEqual(told, (0..<15).flatMap { ["Row \($0)", "Open \($0)"] })
    }

    func testEnteringAFieldInsideARowIsNotAnnouncedAsTheRow() throws {
        let view = try makeView("""
        HStack { Text("Anna"); Button("Accept") { }; TextField("Note", text: $text) }.onTap { }
        """)
        var told: [String?] = []
        view.focusAnnouncer = { told.append($0.accessibilityLabel()) }
        view.window?.makeFirstResponder(view)
        _ = view.accessibilityChildren()
        for _ in 0..<3 { tab(view) }
        XCTAssertEqual(view.focused?.kind, .textField)
        XCTAssertFalse(view.window?.firstResponder === view)
        XCTAssertEqual(told, ["Anna", "Accept"])
    }

    func testTheModifierRemovesTheWholeSubtree() throws {
        let view = try makeView("""
        VStack {
            Rect().frame(width: 32, height: 32).onTap { taps += 1 }.id("first")
            HStack {
                Rect().frame(width: 32, height: 32).onTap { taps += 1 }.id("inner")
                TextField("Hex", text: $text).frame(width: 100, height: 22).id("field")
            }.focusable(false)
        }
        """)
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["first"])
    }

    func testTheModifierFollowsState() throws {
        let view = try makeView("""
        HStack {
            Rect().frame(width: 32, height: 32).onTap { taps += 1 }.id("first")
            Rect().frame(width: 32, height: 32).onTap { taps += 1 }.focusable(tabbable).id("second")
        }
        """)
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["first"])
        view.runtime.set("tabbable", .bool(true))
        view.updateNow()
        XCTAssertEqual(view.focusables().map { $0.style.id }, ["first", "second"])
    }
}
