@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import XCTest

final class ScrollAccessTests: DesktopTextTestCase {
    override var size: CGSize { CGSize(width: 200, height: 100) }
    override var holdsClock: Bool { true }

    private let tall = """
    ScrollView { VStack(spacing: 0) { Text("First").frame(width: 100, height: 40); Rect().frame(width: 100, height: 600) } }.frame(width: 200, height: 100)
    """
    private let wide = "ScrollView(.horizontal) { HStack(spacing: 0) { Rect().frame(width: 600, height: 50) } }.frame(width: 200, height: 100)"

    private func area(_ height: Int, _ modifier: String = "") -> String {
        "ScrollView { Rect().frame(width: 100, height: \(height)) }\(modifier).frame(width: 200, height: 100)"
    }

    private func bars(_ screen: Screen) -> [Access.Node] { screen.accessNodes().filter { $0.role == .scrollBar } }

    private func offset(_ screen: Screen) -> CGFloat {
        screen.wakeForReading()
        return LoomFocusTraversal.firstScroll(in: screen.runtime.root, matches: { $0.kind.isScroll })?.scrollPosition ?? -1
    }

    private func perform(_ screen: Screen, _ action: Access.Action, value: Double = .nan, afterTurn: Bool = false, expect: CGFloat, line: UInt = #line) throws {
        let bar = try XCTUnwrap(bars(screen).first)
        if afterTurn {
            screen.perform(bar, .increment, value: .nan, text: "")
            screen.frame(size, scale: 1, time: time + 0.016)
        }
        screen.perform(bar, action, value: value, text: "")
        for _ in 0..<4 {
            time += 1
            screen.frame(size, scale: 1, time: time)
        }
        XCTAssertEqual(offset(screen), expect, line: line)
    }

    func testAScrollAreaIsANodeWithItsPlaceItsPositionAndItsPage() throws {
        let screen = try open(tall)
        let nodes = screen.accessNodes()
        XCTAssertEqual(nodes.map(\.role), [.scrollBar, .text])
        #if os(Linux) || os(Windows)
        XCTAssertEqual(nodes.allSatisfy { $0.owner is RustHostedPage }, RustHostedPage.isOn)
        XCTAssertEqual(screen.hostedPage?.holdsLists == true, RustHostedPage.isOn)
        #endif
        let bar = try XCTUnwrap(nodes.first)
        XCTAssertEqual(bar.frame, CGRect(x: 0, y: 0, width: 200, height: 100))
        XCTAssertEqual(bar.range?.value, 0)
        XCTAssertEqual(bar.range?.low, 0)
        XCTAssertEqual(bar.range?.high, 100)
        XCTAssertEqual(bar.jump, 76.0 / 540 * 100, accuracy: 0.0001)
        XCTAssertFalse(bar.horizontal)
        XCTAssertEqual(bar.allowed, [.reveal, .adjust, .edit])
        XCTAssertEqual(bar.flags & (1 << 8), 1 << 8)
    }

    func testTheNodeFollowsTheWheel() throws {
        let screen = try open(tall)
        screen.scroll(CGPoint(x: 60, y: 50), dx: 0, dy: -150, precise: true)
        screen.frame(size, scale: 1, time: 1)
        let value = bars(screen).first?.range?.value
        let moved = offset(screen)
        XCTAssertGreaterThan(moved, 0)
        XCTAssertEqual(value, Double(moved / 540 * 100).rounded())
    }

    func testAStripAnnouncesItsAxis() throws {
        let screen = try open(wide)
        let bar = try XCTUnwrap(bars(screen).first)
        XCTAssertTrue(bar.horizontal)
        XCTAssertEqual(bar.jump, 176.0 / 400 * 100, accuracy: 0.0001)
        XCTAssertEqual(bar.flags & (1 << 16), 1 << 16)
    }

    func testAreasThatCannotScrollAreNotListed() throws {
        for source in [area(40), "Text(\"Only\")", area(600, ".accessibility(role: \"group\")")] {
            XCTAssertTrue(try bars(open(source)).isEmpty, source)
        }
    }

    func testAPageActionTurnsOneVisiblePageLikeTheKeyboard() throws {
        let screen = try open(tall)
        try perform(screen, .increment, expect: 76)
        XCTAssertEqual(bars(screen).first?.range?.value, 14)
        for (action, offset): (Access.Action, CGFloat) in [(.increment, 152), (.decrement, 76), (.decrement, 0), (.decrement, 0)] {
            try perform(screen, action, expect: offset)
        }
    }

    private func checkPair(button: Bool, reread: Bool) throws {
        func column(_ name: String) -> String {
            #"ScrollView { Rect().frame(width: 100, height: 640) }.frame(width: 100, height: 100).id("\#(name)").accessibilityLabel("\#(name)")"#
        }
        let right = button ? #"Rect().frame(width: 100, height: 100).onTap { emit("second") }.accessibilityLabel("B").accessibility(role: "button")"# : column("B")
        let screen = try open("HStack(spacing: 0) { \(column("A")); \(right) }")
        func describe() -> [Access.Node] {
            let nodes = screen.accessNodes()
            screen.described = Dictionary(nodes.map { (Screen.Described(id: $0.id, part: $0.part), $0) }, uniquingKeysWith: { first, _ in first })
            return nodes
        }
        let nodes = describe()
        let left = try XCTUnwrap(nodes.first { $0.role == .scrollBar && $0.label == "A" })
        let role: Access.Role = button ? .button : .scrollBar
        let rightNode = try XCTUnwrap(nodes.first { $0.role == role && $0.label == "B" })
        let route = RustHostedPage.isOn
        let detail = "rust=\(route) button=\(button) reread=\(reread)"
        let both = [left, rightNode]
        print("fast pair \(detail) hosted=\(screen.drawsRustPage) initial=\(both.map { "\($0.label)=\($0.id)/\($0.part) rust=\($0.owner is RustHostedPage)" })")
        XCTAssertEqual(screen.drawsRustPage, route, detail)
        XCTAssertEqual(screen.hostedPage?.holdsLists == true, route, detail)
        XCTAssertTrue(both.allSatisfy { $0.screen === screen && $0.enabled && ($0.owner is RustHostedPage) == route && $0.owner === screen.hostedPage }, detail)
        XCTAssertNotEqual(Screen.Described(id: left.id, part: left.part), Screen.Described(id: rightNode.id, part: rightNode.part))
        XCTAssertEqual(left.frame, CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(rightNode.frame, CGRect(x: 100, y: 0, width: 100, height: 100))
        XCTAssertTrue(left.allowed.contains(.adjust) && rightNode.allowed.contains(button ? .press : .adjust))
        XCTAssertEqual(left.range?.value, 0)
        if !button { XCTAssertEqual(rightNode.range?.value, 0) }
        screen.perform(left.id, part: left.part, action: Access.Action.increment.rawValue, value: .nan, text: "")
        screen.frame(size, scale: 1, time: 0.016)
        let second = reread ? try XCTUnwrap(describe().first { $0.role == role && $0.label == "B" }) : rightNode
        let action: Access.Action = button ? .press : .increment
        print("fast pair \(detail) t=0.016 hosted=\(screen.hostedPage != nil) B=\(second.id)/\(second.part) rust=\(second.owner is RustHostedPage)")
        screen.perform(second.id, part: second.part, action: action.rawValue, value: .nan, text: "")
        for time in 1...4 { screen.frame(size, scale: 1, time: Double(time)) }
        let values = bars(screen).compactMap { $0.range?.value }
        screen.wakeForReading()
        let offsets = try (button ? ["A"] : ["A", "B"]).map { name in
            try XCTUnwrap(LoomFocusTraversal.firstScroll(in: screen.runtime.root, matches: { $0.kind.isScroll && $0.style.id == name }), name).scrollPosition
        }
        print("fast pair \(detail) offsets=\(offsets) values=\(values) events=\(events)")
        XCTAssertEqual(offsets, button ? [76] : [76, 76], detail)
        XCTAssertEqual(values, button ? [14] : [14, 14], detail)
        XCTAssertEqual(events, button ? ["second"] : [], detail)
    }

    func testOneDescriptionAcceptsTwoFastPageTurns() throws {
        for button in [false, true] {
            try checkPair(button: button, reread: true)
            try checkPair(button: button, reread: false)
        }
        try perform(open(tall), .increment, afterTurn: true, expect: 152)
        hold(LoomStandardLibrary.reduceMotionOverride, true) { LoomStandardLibrary.reduceMotionOverride = $0 }
        try perform(open(tall), .edit, value: 50, afterTurn: true, expect: 270)
    }

    func testTheLastPageStopsAtTheEnd() throws {
        let screen = try open(tall)
        for step in 1...10 { try perform(screen, .increment, expect: min(76 * CGFloat(step), 540)) }
        XCTAssertEqual(bars(screen).first?.range?.value, 100)
    }

    func testASetValueScrollsToThatPartOfTheArea() throws {
        let screen = try open(tall)
        for (percent, offset): (Double, CGFloat) in [(50, 270), (250, 540), (-3, 0), (.nan, 0)] {
            try perform(screen, .edit, value: percent, expect: offset)
        }
    }

    func testAStripTurnsSideways() throws {
        let screen = try open(wide)
        try perform(screen, .increment, expect: 176)
        try perform(screen, .decrement, expect: 0)
    }

    func testADisabledAreaDoesNotMove() throws {
        let screen = try open(area(600, ".disabled(true)"))
        let bar = try XCTUnwrap(bars(screen).first)
        XCTAssertFalse(bar.enabled)
        try perform(screen, .increment, expect: 0)
    }
}
