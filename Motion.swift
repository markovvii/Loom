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

    private func bars(_ screen: Screen) -> [Access.Node] { screen.accessNodes().filter { $0.role == .scrollBar } }

    private func offset(_ screen: Screen, horizontal: Bool = false) -> CGFloat {
        screen.wakeForReading()
        var scroll: Element?
        screen.runtime.root.forEachDescendant { if $0.kind.isScroll { scroll = $0 } }
        if screen.runtime.root.kind.isScroll { scroll = screen.runtime.root }
        return (horizontal ? scroll?.scrollOffset.x : scroll?.scrollOffset.y) ?? -1
    }

    private func perform(_ screen: Screen, _ action: Access.Action, value: Double = .nan) throws {
        let bar = try XCTUnwrap(bars(screen).first)
        screen.perform(bar, action, value: value, text: "")
        for _ in 0..<4 {
            time += 1
            screen.frame(size, scale: 1, time: time)
        }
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
        let value = bars(screen).first?.range?.value, moved = offset(screen)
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
        let short = try open("""
        ScrollView { Rect().frame(width: 100, height: 40) }.frame(width: 200, height: 100)
        """)
        XCTAssertTrue(bars(short).isEmpty)
        let plain = try open("Text(\"Only\")")
        XCTAssertTrue(bars(plain).isEmpty)
        let grouped = try open("""
        ScrollView { Rect().frame(width: 100, height: 600) }.accessibility(role: "group").frame(width: 200, height: 100)
        """)
        XCTAssertTrue(bars(grouped).isEmpty)
    }

    func testAPageActionTurnsOneVisiblePageLikeTheKeyboard() throws {
        let screen = try open(tall)
        try perform(screen, .increment)
        XCTAssertEqual(offset(screen), 76)
        XCTAssertEqual(bars(screen).first?.range?.value, 14)
        try perform(screen, .increment)
        XCTAssertEqual(offset(screen), 152)
        try perform(screen, .decrement)
        XCTAssertEqual(offset(screen), 76)
        try perform(screen, .decrement)
        try perform(screen, .decrement)
        XCTAssertEqual(offset(screen), 0)
    }

    func testOneDescriptionAcceptsTwoFastPageTurns() throws {
        let saved = LoomStandardLibrary.reduceMotionOverride
        defer { LoomStandardLibrary.reduceMotionOverride = saved }
        LoomStandardLibrary.reduceMotionOverride = true
        for edit in [false, true] {
            let screen = try open(tall)
            let bar = try XCTUnwrap(bars(screen).first)
            XCTAssertTrue(screen.reducesMotion)
            XCTAssertEqual(bar.owner is RustHostedPage, RustHostedPage.isOn)
            print("fast initial edit=\(edit) reduced=\(screen.reducesMotion) rust=\(bar.owner is RustHostedPage) hosted=\(screen.hostedPage != nil)")
            screen.perform(bar, .increment, value: .nan, text: "")
            let scroll = try XCTUnwrap(LoomFocusTraversal.firstScroll(in: screen.runtime.root))
            XCTAssertEqual(screen.scrollActions.destination(of: scroll), 76)
            time += 0.016
            screen.frame(size, scale: 1, time: time)
            print("fast second edit=\(edit) t=\(time) hosted=\(screen.hostedPage != nil) drawn=\(screen.isDrawn(with: screen)) position=\(scroll.scrollPosition) pending=\(String(describing: screen.scrollActions.destination(of: scroll)))")
            XCTAssertEqual(scroll.scrollPosition, 76)
            XCTAssertNil(screen.scrollActions.destination(of: scroll))
            XCTAssertTrue(screen.isDrawn(with: screen))
            screen.perform(bar, edit ? .edit : .increment, value: edit ? 50 : .nan, text: "")
            for _ in 0..<4 {
                time += 1
                screen.frame(size, scale: 1, time: time)
            }
            let value = bars(screen).first?.range?.value
            let moved = offset(screen)
            print("fast settled edit=\(edit) moved=\(moved) range=\(String(describing: value))")
            XCTAssertEqual(moved, edit ? 270 : 152)
            XCTAssertEqual(value, edit ? 50 : 28)
        }
    }

    func testTheLastPageStopsAtTheEnd() throws {
        let screen = try open(tall)
        for _ in 0..<10 { try perform(screen, .increment) }
        XCTAssertEqual(offset(screen), 540)
        XCTAssertEqual(bars(screen).first?.range?.value, 100)
    }

    func testASetValueScrollsToThatPartOfTheArea() throws {
        let screen = try open(tall)
        try perform(screen, .edit, value: 50)
        XCTAssertEqual(offset(screen), 270)
        try perform(screen, .edit, value: 250)
        XCTAssertEqual(offset(screen), 540)
        try perform(screen, .edit, value: -3)
        XCTAssertEqual(offset(screen), 0)
        try perform(screen, .edit, value: .nan)
        XCTAssertEqual(offset(screen), 0)
    }

    func testAStripTurnsSideways() throws {
        let screen = try open(wide)
        try perform(screen, .increment)
        XCTAssertEqual(offset(screen, horizontal: true), 176)
        try perform(screen, .decrement)
        XCTAssertEqual(offset(screen, horizontal: true), 0)
    }

    func testADisabledAreaDoesNotMove() throws {
        let screen = try open("""
        ScrollView { Rect().frame(width: 100, height: 600) }.disabled(true).frame(width: 200, height: 100)
        """)
        let bar = try XCTUnwrap(bars(screen).first)
        XCTAssertFalse(bar.enabled)
        try perform(screen, .increment)
        XCTAssertEqual(offset(screen), 0)
    }
}
