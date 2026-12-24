@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class ChildScreenTests: XCTestCase {
    private let size = CGSize(width: 200, height: 300)

    override func setUp() { prepareDesktopText() }

    private func open(_ source: String) throws -> Screen {
        try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
    }

    private func draw(_ screen: Screen, scale: Double = 1) { screen.frame(size, scale: scale, time: 0) }

    private func element(_ id: String, in screen: Screen) throws -> Element {
        var found: Element?
        screen.runtime.root.forEachDescendant { if $0.style.id == id { found = $0 } }
        return try XCTUnwrap(found)
    }

    private func frame(_ id: String, in screen: Screen) throws -> CGRect { try element(id, in: screen).frame }

    func testReplacingMessagesReleasesTheOpeningList() throws {
        let document = try LoomCompiler.compile("state messages = []\nRect()")
        weak var first: LoomParsedSpans?
        let screen: Screen
        do {
            let message = LoomParsedSpans(plain: "First")
            first = message
            screen = try Screen(document: document, title: "", size: size, state: ["messages": .list([.spans(message)])])
        }
        XCTAssertEqual(screen.runtime.value(of: "messages")?.asList?.count, 1)
        screen.runtime.set("messages", .list([]))
        draw(screen)
        XCTAssertNil(first)
        XCTAssertEqual(screen.runtime.value(of: "messages"), .list([]))
    }

    func testOpeningArgumentsStillSupplyMetadataAndRequirementsAfterAChange() throws {
        for header in ["meta width = amount", "requires amount"] {
            let document = try LoomCompiler.compile("state amount = 100\n\(header)\nRect()")
            let screen = try Screen(document: document, title: "", size: size, state: ["amount": .int(200)])
            screen.runtime.set("amount", .null)
            if header == "requires amount" {
                XCTAssertTrue(screen.unmetNeeds.isEmpty)
            } else {
                XCTAssertEqual(screen.meta("width"), .int(200))
            }
        }
    }

    func testFieldsOfStateAreWrittenIntoTheChildWhenTheyChange() throws {
        let window = try open("""
        state name = "Alpha"
        state count = 1
        Media("screen:child", state: ["title": name, "count": count, "unknown": 5]).frame(width: 200, height: 80)
        """)
        let child = try open("state title = \"\"\nstate count = 0\nstate own = 7\nText(title)")
        window.embedded = { $0 == "screen:child" ? child : nil }
        draw(window)
        XCTAssertEqual(child.runtime.value(of: "title"), .string("Alpha"))
        XCTAssertEqual(child.runtime.value(of: "count"), .int(1))
        child.runtime.set("title", .string("typed"))
        child.runtime.set("own", .int(8))
        draw(window)
        XCTAssertEqual(child.runtime.value(of: "title"), .string("typed"))
        window.runtime.set("count", .int(2))
        draw(window)
        XCTAssertEqual(child.runtime.value(of: "count"), .int(2))
        XCTAssertEqual(child.runtime.value(of: "title"), .string("typed"))
        XCTAssertEqual(child.runtime.value(of: "own"), .int(8))
        window.runtime.set("name", .string("Beta"))
        draw(window)
        XCTAssertEqual(child.runtime.value(of: "title"), .string("Beta"))
    }

    func testAnotherChildGetsEveryField() throws {
        let window = try open("Media(\"screen:child\", state: [\"title\": \"Alpha\"]).frame(width: 200, height: 80)")
        let source = "state title = \"\"\nText(title)", first = try open(source), second = try open(source)
        window.embedded = { _ in first }
        draw(window)
        XCTAssertEqual(first.runtime.value(of: "title"), .string("Alpha"))
        window.embedded = { _ in second }
        draw(window)
        XCTAssertEqual(second.runtime.value(of: "title"), .string("Alpha"))
    }

    func testAStillWindowWritesNothing() throws {
        let window = try open("""
        state ratio = 0
        VStack(spacing: 0) {
            Media("screen:child", state: ["value": 1]).frame(width: 200, height: 80)
            Media("screen:child", state: ["value": ratio]).frame(width: 200, height: 80)
        }
        """)
        let child = try open("state value = 0\nstate writes = 0\nRect().onChange(of: value) { writes = writes + 1 }")
        window.embedded = { _ in child }
        window.runtime.set("ratio", .double(.nan))
        draw(window)
        draw(window)
        let writes = try XCTUnwrap(child.runtime.value(of: "writes")?.asInt)
        XCTAssertGreaterThan(writes, 0)
        for _ in 0..<5 { draw(window) }
        XCTAssertEqual(child.runtime.value(of: "writes"), .int(writes))
    }

    func testAFieldThatIsNotANumberIsNotWrittenAgainWithItsNeighbour() throws {
        let window = try open("""
        state ratio = 0
        state count = 1
        Media("screen:child", state: ["ratio": ratio, "point": [ratio, 1], "count": count]).frame(width: 200, height: 80)
        """)
        let child = try open("state ratio = 0\nstate point = []\nstate count = 0\nText(str(count))")
        window.embedded = { _ in child }
        window.runtime.set("ratio", .double(.nan))
        draw(window)
        child.runtime.set("ratio", .double(0.5))
        child.runtime.set("point", .null)
        window.runtime.set("count", .int(2))
        draw(window)
        XCTAssertEqual(child.runtime.value(of: "count"), .int(2))
        XCTAssertEqual(child.runtime.value(of: "ratio"), .double(0.5))
        XCTAssertEqual(child.runtime.value(of: "point"), .null)
    }

    func testAChildWithoutAHeightIsAsTallAsItsDocument() throws {
        let window = try open("""
        state rows = 2
        VStack(spacing: 0) { Media("screen:child", state: ["rows": rows]).fillWidth().id("card"); Rect().frame(height: 10).id("below") }
        """)
        let child = try open("""
        state rows = 0
        VStack(spacing: 0) { for i in range(rows) { Rect().fillWidth().frame(height: 40) } }.fillWidth()
        """)
        draw(window)
        XCTAssertEqual(try frame("card", in: window).height, 0)
        window.embedded = { $0 == "screen:child" ? child : nil }
        draw(window)
        XCTAssertEqual(try frame("card", in: window).size, CGSize(width: 200, height: 80))
        XCTAssertEqual(child.size, CGSize(width: 200, height: 80))
        window.runtime.set("rows", .int(3))
        draw(window)
        XCTAssertEqual(try frame("card", in: window).height, 120)
        XCTAssertEqual(try frame("below", in: window).minY - frame("card", in: window).minY, 120)
        XCTAssertEqual(child.size.height, 120)
        window.embedded = nil
        draw(window)
        XCTAssertEqual(try frame("card", in: window).height, 0)
    }

    func testAChildWrapsItsTextAtTheWidthOfItsPlace() throws {
        let window = try open("VStack { Media(\"screen:child\", state: [\"title\": \"one two three four five six seven eight nine ten\"]).frame(width: 80) }")
        let child = try open("state title = \"\"\nVStack { Text(title).lineLimit(20).id(\"title\") }")
        window.embedded = { _ in child }
        draw(window)
        let title = child.type.placed(try element("title", in: child))
        XCTAssertGreaterThan(title.block.lines, 2)
        XCTAssertEqual(child.size.width, 80)
        XCTAssertGreaterThanOrEqual(child.size.height, title.block.size.height)
    }

    func testAChildIsMeasuredAgainWhenItsTextChanges() throws {
        let long = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen"
        let window = try open("""
        state name = "A"
        VStack(spacing: 0) { Media("screen:child", state: ["title": name]).fillWidth().id("card"); Rect().frame(height: 10).id("below") }
        """)
        let child = try open("state title = \"\"\nVStack(spacing: 0) { Text(title).lineLimit(10) }.fillWidth()")
        window.embedded = { _ in child }
        draw(window)
        let line = try frame("card", in: window).height
        XCTAssertGreaterThan(line, 0)
        for (name, grows) in [(long, true), ("A", false), (long, true)] {
            window.runtime.set("name", .string(name))
            draw(window)
            let card = try frame("card", in: window)
            if grows { XCTAssertGreaterThan(card.height, line * 1.5) } else { XCTAssertEqual(card.height, line) }
            XCTAssertEqual(try frame("below", in: window).minY, card.maxY)
            XCTAssertEqual(child.size.height, card.height)
        }
    }

    func testAChildThatFillsItsPlaceKeepsTheSizeOfThePlace() throws {
        let sources: [(place: String, card: CGSize)] = [
            ("VStack(spacing: 0) { Media(\"screen:child\").fillWidth().fillHeight().id(\"card\"); Rect().frame(height: 100) }", CGSize(width: 200, height: 200)),
            ("VStack(spacing: 0) { Media(\"screen:child\").fillWidth().grow().id(\"card\"); Rect().frame(height: 100) }", CGSize(width: 200, height: 200)),
            ("VStack(spacing: 0) { Media(\"screen:child\").fillWidth().aspect(2).id(\"card\"); Rect().frame(height: 100) }", CGSize(width: 200, height: 100)),
            ("ScrollView { VStack(spacing: 0) { Media(\"screen:child\").fillWidth().fillHeight().id(\"card\") } }", CGSize(width: 200, height: 600)),
            ("VStack { HStack(spacing: 0) { Media(\"screen:child\").grow().id(\"card\"); Rect().frame(width: 50, height: 10) } }", CGSize(width: 150, height: 600)),
        ]
        for (place, card) in sources {
            let window = try open(place), child = try open("ScrollView { Rect().fillWidth().frame(height: 600) }.id(\"feed\")")
            window.embedded = { _ in child }
            draw(window)
            XCTAssertEqual(try frame("card", in: window).size, card, place)
        }
    }

    func testAChildWithAListHasTheHeightOfItsRows() throws {
        for height in [20, 100] {
            let window = try open("VStack(spacing: 0) { Media(\"screen:child\", state: [\"rows\": 3]).fillWidth().id(\"card\") }")
            let child = try open("""
            state rows = 0
            List(spacing: 0) { for i in range(rows) key i { Rect().fillWidth().frame(height: \(height)) } }.fillWidth()
            """)
            window.embedded = { _ in child }
            draw(window)
            XCTAssertEqual(try frame("card", in: window).height, CGFloat(height * 3))
        }
    }

    func testAChildInsideAChildChangesTheHeightOfBoth() throws {
        let inner = try open("Rect().fillWidth().frame(height: 100)")
        let media = "VStack(spacing: 0) { Media(\"screen:child\").fillWidth().id(\"card\") }"
        for above in [0, 2000] {
            let window = try open("ScrollView { VStack(spacing: 0) { Rect().frame(height: \(above)); \(media) } }"), child = try open(media)
            window.embedded = { _ in child }
            draw(window)
            XCTAssertEqual(try frame("card", in: window).height, 0)
            child.embedded = { _ in inner }
            draw(window)
            XCTAssertEqual(try frame("card", in: window).height, 100, "\(above)")
            child.embedded = nil
            draw(window)
            XCTAssertEqual(try frame("card", in: window).height, 0, "\(above)")
        }
    }

    func testAChildIsMeasuredAtTheScaleOfTheWindow() throws {
        let media = "VStack(spacing: 0) { Media(\"screen:child\").fillWidth().id(\"card\") }"
        let window = try open(media), child = try open(media)
        let inner = try open("import theme\nstate scale = 0 from theme.scale()\nRect().fillWidth().frame(height: scale * 50)")
        window.embedded = { _ in child }
        child.embedded = { _ in inner }
        for scale in [2.0, 1.0] {
            draw(window, scale: scale)
            XCTAssertEqual(try frame("card", in: window).height, CGFloat(scale * 50))
        }
    }

    func testAnOpenChildTakesTheFontSizesOfItsNewParent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appendingPathComponent("page.loom"), themes = folder.appendingPathComponent("themes.json")
        try "VStack(spacing: 0) { Media(\"screen:child\").fillWidth().id(\"card\") }".write(to: page, atomically: true, encoding: .utf8)
        try ##"{"Day":{"colors":{},"fonts":{"body":[40,"regular"]},"isDark":false}}"##.write(to: themes, atomically: true, encoding: .utf8)
        let source = "VStack(spacing: 0) { Text(\"Title\").id(\"title\") }.fillWidth()"
        func title(_ child: Screen) throws -> CGRect {
            let window = try Screen(Options([page.path, "--theme", themes.path]))
            window.embedded = { _ in child }
            draw(window)
            XCTAssertEqual(try frame("card", in: window).height, child.size.height)
            return try frame("title", in: child)
        }
        let open = try open(source)
        draw(open)
        let small = try frame("title", in: open).height, fresh = try title(self.open(source))
        XCTAssertGreaterThan(fresh.height, small * 2)
        XCTAssertEqual(try title(open), fresh)
    }

    func testAChildFollowsTheThemeOfItsParentAndKeepsItsState() throws {
        let media = "Media(\"screen:child\").frame(width: 200, height: 80)"
        let window = try open(media), child = try open("state taps = 0\n\(media)")
        let inner = try open("meta background = \"card\"\nmeta tokens = [\"card\": \"accent\"]\nRect()")
        window.embedded = { _ in child }
        child.embedded = { _ in inner }
        draw(window)
        let light = (child.background, inner.background)
        child.runtime.set("taps", .int(3))
        window.repaint(dark: true)
        draw(window)
        let dark = try Palette(file: nil, name: "Night")
        XCTAssertNotEqual(child.background, light.0)
        XCTAssertEqual(child.background, dark.ink(.token("background")))
        XCTAssertEqual(inner.background, dark.ink(.token("accent")))
        XCTAssertEqual(child.runtime.value(of: "taps"), .int(3))
        window.repaint(dark: false)
        draw(window)
        XCTAssertEqual(child.background, light.0)
        XCTAssertEqual(inner.background, light.1)
    }

    func testAChildOpenedInADarkWindowIsDark() throws {
        let window = try open("Media(\"screen:child\").frame(width: 200, height: 80)"), child = try open("Rect()")
        window.repaint(dark: true)
        window.embedded = { _ in child }
        draw(window)
        XCTAssertEqual(child.background, window.background)
    }

    func testAnOverlayLeavesToTheScreenBelowWhatItsControlsDoNotTake() throws {
        let inputs = ".onTap { emit(\"tap\") }.onHover { emit(\"hover\", hovering) }.onMenu { emit(\"menu\") }.onMagnify { emit(\"pinch\") }.onDrop { emit(\"drop\") }"
        let page = try open("ZStack(alignment: .topLeading) { Media(\"below\").fillWidth().fillHeight(); Media(\"above\").fillWidth().fillHeight() }.fillWidth().fillHeight()")
        let below = try open("ScrollView { Rect().frame(width: 200, height: 900)\(inputs) }.fillWidth().fillHeight()")
        let above = try open("""
        state shown = true
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 40, height: 40).background("#FF0000").margin(leading: 10, top: 10)
            Media("unclaimed").frame(width: 40, height: 40).margin(leading: 60, top: 10)
            if shown { ZStack { Media("claimed").frame(width: 40, height: 40) }.frame(width: 40, height: 40).margin(leading: 120, top: 10)\(inputs) }
        }.fillWidth().fillHeight()
        """)
        page.embedded = { $0 == "below" ? below : above }
        var events: [String] = []
        for (name, screen) in [("below", below), ("above", above)] {
            screen.emitted = { event, arguments in
                events.append(([name, event] + arguments.map(\.text)).joined(separator: " "))
                return true
            }
        }
        draw(page)
        func heard(at x: CGFloat, _ y: CGFloat) throws -> [String] {
            let p = CGPoint(x: x, y: y), scroll = try XCTUnwrap(below.hit(p) { $0.kind == .scroll }?.element)
            events = []
            page.move(p, held: false)
            for button in [0, 1] as [UInt32] {
                page.down(p, button: button, clicks: 1, modifiers: 0)
                page.up(p, button: button, clicks: 1, modifiers: 0)
            }
            page.hold(p)
            page.pinch(p, by: 0, .began)
            page.pinch(p, by: 0, .cancelled)
            page.files = ["a"]
            page.dropFiles(at: p)
            page.scroll(p, dx: 0, dy: -30, precise: true)
            if scroll.scrollOffset.y != 0 { events.append("below scrolls") }
            scroll.scrollOffset.y = 0
            page.move(CGPoint(x: -10, y: -10), held: false)
            return events
        }
        func all(_ name: String, scrolls: Bool = true) -> [String] {
            ["hover true", "tap", "menu", "menu", "pinch", "pinch", "drop"].map { "\(name) \($0)" } + (scrolls ? ["below scrolls"] : []) + ["\(name) hover false"]
        }
        for (x, y) in [(30, 30), (80, 30), (28, 178)] as [(CGFloat, CGFloat)] { XCTAssertEqual(try heard(at: x, y), []) }
        XCTAssertEqual(try heard(at: 140, 30), all("above", scrolls: false))
        above.passesThroughNonInteractive = true
        for (x, y) in [(30, 30), (80, 30), (28, 178)] as [(CGFloat, CGFloat)] { XCTAssertEqual(try heard(at: x, y), all("below")) }
        XCTAssertEqual(try heard(at: 140, 30), all("above"))
        above.runtime.set("shown", .bool(false))
        draw(page)
        XCTAssertEqual(try heard(at: 140, 30), all("below"))
    }

    func testAWheelGoesToTheFirstScreenThatScrolls() throws {
        let page = try open("ZStack(alignment: .topLeading) { for name in [\"list\", \"strip\", \"button\"] key name { Media(name).fillWidth().fillHeight() } }.fillWidth().fillHeight()")
        let screens = try [
            "list": open("ScrollView { Rect().frame(width: 200, height: 900) }.fillWidth().fillHeight()"),
            "strip": open("ZStack(alignment: .topLeading) { ScrollView { Rect().frame(width: 40, height: 100).onTap { } }.frame(width: 40, height: 40) }.fillWidth().fillHeight()"),
            "button": open("ZStack(alignment: .topLeading) { Rect().frame(width: 80, height: 40).onTap { } }.fillWidth().fillHeight()"),
        ]
        page.embedded = { screens[$0] }
        for name in ["strip", "button"] { screens[name]?.passesThroughNonInteractive = true }
        draw(page)
        func offsets(after x: CGFloat) -> [CGFloat?] {
            XCTAssertTrue(page.scroll(CGPoint(x: x, y: 20), dx: 0, dy: -30, precise: false))
            draw(page)
            return ["list", "strip"].map { name in screens[name].flatMap { screen in screen.hit(CGPoint(x: 20, y: 20)) { $0.kind == .scroll }?.element.scrollOffset.y } }
        }
        XCTAssertEqual(offsets(after: 20), [0, 30])
        XCTAssertEqual(offsets(after: 60), [30, 30])
        screens["button"]?.passesThroughNonInteractive = false
        XCTAssertFalse(page.scroll(CGPoint(x: 60, y: 20), dx: 0, dy: -30, precise: false))
    }

    func testAnOverlayKeepsItsOpenMenuAndTheFocusOfTheWindow() throws {
        let page = try open("""
        VStack(spacing: 0) {
            TextField("Search").id("search").frame(width: 200, height: 40)
            ZStack(alignment: .topLeading) { Media("below").fillWidth().fillHeight(); Media("above").fillWidth().fillHeight() }.frame(width: 200, height: 260)
            Rect().frame(width: 0, height: 0).takesFocus(false)
        }
        """)
        let below = try open("Rect().fillWidth().fillHeight().takesFocus(false).onTap { }")
        let above = try open("ZStack(alignment: .topLeading) { TextField(\"Name\").id(\"name\").frame(width: 200, height: 30) }.fillWidth().fillHeight()")
        page.embedded = { $0 == "below" ? below : above }
        above.passesThroughNonInteractive = true
        draw(page)
        func press(_ p: CGPoint, button: UInt32 = 0) {
            page.down(p, button: button, clicks: 1, modifiers: 0)
            page.up(p, button: button, clicks: 1, modifiers: 0)
        }
        press(CGPoint(x: 20, y: 20))
        XCTAssertTrue(page.editing)
        press(CGPoint(x: 100, y: 200))
        XCTAssertTrue(page.editing)
        let far = CGPoint(x: 100, y: 200)
        XCTAssertTrue(page.child(far) === below)
        press(CGPoint(x: 20, y: 55), button: 1)
        XCTAssertNotNil(above.painter.menu)
        XCTAssertTrue(page.child(far) === above)
        press(CGPoint(x: 195, y: 295))
        XCTAssertNil(above.painter.menu)
        XCTAssertTrue(page.child(far) === below)
    }
}
