#if LOOM_PORTABLE
import Foundation
import LoomApp; import LoomCompiler
import LoomCore
@testable import LoomNavigation
@testable import LoomUI
import XCTest

final class PortableScrollMembersTests: XCTestCase {
    private static let list = """
    state rows = []
    ScrollView { LazyVStack(spacing: 0) { for row in rows key row { Rect().frame(width: 100, height: 20).id("row.\\(row)") } } }.frame(width: 100, height: 100).id("list")
    """
    private static let pages = """
    state page = 0
    state turns = 0
    Pager(selection: $page) {
        Rect().frame(width: 100, height: 100)
        Rect().frame(width: 100, height: 100)
        Rect().frame(width: 100, height: 100)
    }.onPage { turns = turns + 1 }.frame(width: 100, height: 100).id("pager")
    """
    private static let players = "HStack(spacing: 0) { for name in [\"a\", \"b\"] { Media(name).frame(width: 50, height: 20) } }"

    private let window = LoomViewWindow(size: CGSize(width: 100, height: 100))

    override func tearDown() {
        LoomPortableInput.shared.isActive = true
        super.tearDown()
    }

    private func show(_ source: String, state: [String: Value] = [:], layers: LoomHostedLayerFactory? = nil) throws -> LoomView {
        let view = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), initialState: state,
                            frame: CGRect(x: 0, y: 0, width: 100, height: 100), layers: layers, trust: .app)
        window.root.addSubview(view)
        return view
    }

    private func rows(_ range: Range<Int>) -> Value { .list(range.map { .int($0) }) }
    private func list(_ range: Range<Int> = 0..<200) throws -> LoomView { try show(Self.list, state: ["rows": rows(range)]) }

    func testTheMarginSetsHowManyRowsAreBuiltAhead() throws {
        func built(_ margin: CGFloat?) throws -> Int {
            let view = try list(0..<0)
            if let margin { view.lazyMargin = margin }
            view.runtime.set("rows", rows(0..<200))
            view.updateNow()
            return view.elements(where: { $0.style.id.hasPrefix("row.") }, limit: .max).count
        }
        XCTAssertEqual(try list().lazyMargin, 0.5)
        XCTAssertLessThan(try built(0), try built(nil))
        XCTAssertLessThan(try built(nil), try built(2))
    }

    func testARowOfALongListIsRenderedUntilItLeaves() throws {
        let view = try list(0..<1000), scroll = try XCTUnwrap(view.firstScroll()), first = try XCTUnwrap(view.element(id: "row.0"))
        XCTAssertTrue(view.isRendered(first))
        view.scroll(scroll, toOffset: 10000, animated: false)
        view.updateNow()
        XCTAssertNil(view.element(id: "row.0"))
        XCTAssertFalse(first.style.id == "row.0" && view.isRendered(first))
        XCTAssertTrue(view.isRendered(try XCTUnwrap(view.element(id: "row.500"))))
    }

    private func wheel(_ dx: CGFloat, _ phase: LoomEventPhase, at time: Double) -> InputEventStub {
        InputEventStub(dx: dx, phase: phase, at: time, in: window, over: CGPoint(x: 50, y: 50))
    }

    func testAWheelTurnsThePage() throws {
        let view = try show(Self.pages), pager = try XCTUnwrap(view.element(id: "pager"))
        XCTAssertFalse(view.pagerWheel(wheel(0, .began, at: 0)))
        let toNext: CGFloat = LoomView.isScrollInverted ? -1 : 1
        XCTAssertTrue(view.pagerWheel(wheel(30 * toNext, .changed, at: 0.01)))
        XCTAssertTrue(view.pagerWheel(wheel(40 * toNext, .changed, at: 0.02)))
        XCTAssertNotEqual(pager.pagerOffset, 0)
        XCTAssertNotEqual(pager.scrollOffset.x, pager.pagerRest, "the page follows the wheel")
        XCTAssertFalse(view.pagerBlocksSwipeBack)
        XCTAssertFalse(view.pagerWheel(wheel(0, .ended, at: 0.03)))
        XCTAssertEqual(view.runtime.value(of: "page"), .int(1))
        XCTAssertEqual(pager.pagerOffset, 0)
        XCTAssertEqual(pager.scrollOffset.x, pager.pagerRest)
        XCTAssertNotEqual(view.runtime.value(of: "turns"), .int(0))
        XCTAssertTrue(view.pagerBlocksSwipeBack, "a swipe on the second page goes back to the first one, not out of the screen")
    }

    private final class OpenRowSurface: TestSurface, LoomViewSurface {
        var holdsSwipedRow = true
        weak var row: Element?
        var swipedRow: LoomSurfaceSwipe? { LoomSurfaceSwipe("row", element: row, isOpen: true, isTracked: false) }
    }

    private func swipe(_ view: LoomView, _ travel: [CGFloat], from time: Double = 0, lifts: Bool = true) {
        let toNext: CGFloat = LoomView.isScrollInverted ? -1 : 1
        _ = view.pagerWheel(wheel(0, .began, at: time))
        for (index, dx) in travel.enumerated() { _ = view.pagerWheel(wheel(dx * toNext, .changed, at: time + 0.01 * Double(index + 1))) }
        if lifts { _ = view.pagerWheel(wheel(0, .ended, at: time + 1)) }
    }

    func testAWheelSeesPendingPagesAndReportsADirectChange() throws {
        let view = try show("""
        state count = 1
        state page = 0
        Pager(selection: page) { for i in range(count) key i { Rect() } }.onChange { page = newValue }.frame(width: 100, height: 100)
        """)
        view.runtime.set("count", .int(2))
        swipe(view, [30, 40])
        XCTAssertEqual(view.runtime.value(of: "page"), .int(1))
        XCTAssertEqual(view.runtime.userActions, 1)
    }

    func testASecondSwipeTakesThePageWhereItIsShown() throws {
        let view = try show(Self.pages), pager = try XCTUnwrap(view.element(id: "pager"))
        swipe(view, [30, 40])
        XCTAssertEqual(view.runtime.value(of: "page"), .int(1))
        XCTAssertEqual(pager.revealAnimationFrom, 70, "the page glides from where the finger left it")
        swipe(view, [-20], from: 2, lifts: false)
        XCTAssertEqual(pager.scrollOffset.x, 50)
        XCTAssertTrue(pager.revealAnimationFrom.isNaN)
    }

    func testThePositionIsToldBeforeTheOneUpdateThatShowsThePage() throws {
        let view = try show("""
        state page = 0
        state place = 0.0
        Pager(selection: $page) { Rect(); Rect() }.onPage { place = position; emit("page", position, animated) }.frame(width: 100, height: 100).id("pager")
        """)
        var log: [String] = []
        swipe(view, [30, 40], lifts: false)
        view.onEmit = { name, values in log.append(([name] + values.map(\.text)).joined(separator: " ")) }
        view.onUpdate = { _ in log.append("update") }
        _ = view.pagerWheel(wheel(0, .ended, at: 1))
        XCTAssertEqual(log, ["page 1 true", "update"])
        XCTAssertEqual(view.runtime.value(of: "page"), .int(1))
    }

    func testOnlyAnOpenRowWithAnEdgeKeepsThePager() throws {
        LoomView.makeSurface = { OpenRowSurface(plain: $0) }
        defer { LoomView.makeSurface = nil }
        for (edge, page) in [("", 1), (", edge: 10", 0)] {
            let view = try show("""
            state page = 0
            Pager(selection: $page) {
                VStack(spacing: 0) {
                    Rect().frame(width: 100, height: 20).reveal(trailing: [["id": "pin", "title": "Pin"]]\(edge)) {}.id("row")
                    Rect().frame(width: 100, height: 80)
                }
                Rect()
            }.frame(width: 100, height: 100)
            """)
            (view.surface as? OpenRowSurface)?.row = try XCTUnwrap(view.element(id: "row"))
            swipe(view, [30, 40])
            XCTAssertEqual(view.runtime.value(of: "page"), .int(page), edge)
        }
    }

    func testAnOpenRowKeepsTheSwipe() throws {
        LoomView.makeSurface = { OpenRowSurface(plain: $0) }
        defer { LoomView.makeSurface = nil }
        let view = try show("Rect().frame(width: 100, height: 100)")
        func owns() -> Bool { view.ownsHorizontalSwipe(atWindowPoint: view.convert(CGPoint(x: 50, y: 50), to: nil)) { _ in 0 } }
        XCTAssertTrue(owns())
        (view.surface as? OpenRowSurface)?.holdsSwipedRow = false
        XCTAssertFalse(owns())
    }

    func testOnlyTheShownPageIsRenderedAndHoldsTheSwipeBack() throws {
        func pager(_ frame: String) -> String {
            """
            Pager(selection: $page) {
                Rect().frame(width: 100, height: 100).id("first")
                Pager(selection: 1) { Rect(); Rect().id("inner") }.frame(width: 100, height: 100)
            }\(frame).id("pager")
            """
        }
        for body in [pager(".frame(width: 100, height: 100)"), "ScrollView { \(pager(".frame(width: 100)")) }.frame(width: 100, height: 100)"] {
            let view = try show("state page = 0\n" + body)
            let first = try XCTUnwrap(view.element(id: "first"), body), inner = try XCTUnwrap(view.element(id: "inner"), body)
            XCTAssertTrue(view.isRendered(first), body)
            XCTAssertFalse(view.isRendered(inner), body)
            XCTAssertFalse(view.pagerBlocksSwipeBack, body)
            view.runtime.set("page", 1)
            view.updateNow()
            XCTAssertTrue(view.isRendered(inner), body)
            XCTAssertTrue(view.pagerBlocksSwipeBack, body)
            XCTAssertTrue(view.isRendered(first), "the page that leaves is kept while it slides out")
            view.releasePages(of: try XCTUnwrap(view.element(id: "pager"), body))
            XCTAssertFalse(view.isRendered(first), body)
        }
    }

    func testAWheelDoesNotTurnPastTheFirstPageOrWithoutPages() throws {
        let view = try show(Self.pages), toPrevious: CGFloat = LoomView.isScrollInverted ? 1 : -1
        _ = view.pagerWheel(wheel(0, .began, at: 0))
        XCTAssertFalse(view.pagerWheel(wheel(40 * toPrevious, .changed, at: 0.01)))
        XCTAssertFalse(try list().pagerWheel(wheel(-40, .changed, at: 0)))
    }

    func testAnUnfinishedTurnRestsWhenTheViewLeaves() throws {
        let view = try show(Self.pages), pager = try XCTUnwrap(view.element(id: "pager"))
        _ = view.pagerWheel(wheel(0, .began, at: 0))
        _ = view.pagerWheel(wheel(LoomView.isScrollInverted ? -40 : 40, .changed, at: 0.01))
        view.removeFromSuperview()
        XCTAssertEqual(pager.pagerOffset, 0)
        XCTAssertEqual(pager.scrollOffset.x, pager.pagerRest)
    }

    func testTheFirstPressOnlyWakesTheWindowWhenTheHostSaysSo() throws {
        let view = try list()
        var presses: [LoomEventKind] = []
        view.onHostPrimaryPointer = { event, _ in presses.append(event.eventKind); return true }
        view.firstMouse = { _ in false }
        LoomPortableInput.shared.isActive = false
        XCTAssertTrue(window.send(HostEvent(.primaryDown, in: window, at: CGPoint(x: 5, y: 5))))
        LoomPortableInput.shared.isActive = true
        XCTAssertTrue(window.send(HostEvent(.primaryUp, in: window, at: CGPoint(x: 5, y: 5))))
        XCTAssertEqual(presses, [])
        XCTAssertTrue(window.send(HostEvent(.primaryDown, in: window, at: CGPoint(x: 5, y: 5))))
        XCTAssertEqual(presses, [.primaryDown])
        view.firstMouse = nil
        LoomPortableInput.shared.isActive = false
        XCTAssertTrue(window.send(HostEvent(.primaryDown, in: window, at: CGPoint(x: 5, y: 5))))
        XCTAssertEqual(presses, [.primaryDown, .primaryDown])
    }

    private final class Player: LoomHostedLayer {
        let mountLayer: LoomHostLayer = SimpleLayer()
        let playsMedia = true
        var isPlaying = false
        func mount(in host: LoomHost?) {}
        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomColorSpace, theme: LoomTheme) {}
        func setPlayable(_ playable: Bool) { isPlaying = playable }
    }

    private func players(scrolledBy distance: CGFloat, at time: Double) throws -> (view: LoomView, playing: () -> [Bool]) {
        var players: [Player] = []
        let view = try show(Self.players) { _ in
            players.append(Player())
            return players.last
        }
        XCTAssertEqual(players.map(\.isPlaying), [true, true])
        view.pacesHostedStartsWhileScrolling = true
        XCTAssertTrue(view.pacesHostedStartsWhileScrolling)
        view.playsHostedLayers = false
        view.hostedPace.note(.zero, at: time)
        view.hostedPace.note(CGPoint(x: 0, y: distance), at: time + 0.01)
        view.playsHostedLayers = true
        XCTAssertEqual(players.map(\.isPlaying), [false, false])
        return (view, { players.map(\.isPlaying) })
    }

    func testPlayersWaitForAFastScrollToEnd() throws {
        let fast = try players(scrolledBy: 5000, at: LoomHostMotion.now())
        awaitMain(after: 0.6)
        XCTAssertEqual(fast.playing(), [true, true])
    }

    func testPlayersStartDuringASlowScrollOnly() throws {
        let later = LoomHostMotion.now() + 60
        let slow = try players(scrolledBy: 0.5, at: later), fast = try players(scrolledBy: 5000, at: later)
        awaitMain(after: 0.6)
        XCTAssertEqual([slow.playing(), fast.playing()], [[true, true], [false, false]])
    }
}

final class PortableMenuPanelTests: XCTestCase {
    private func panel(_ backdrop: LoomMenuPanel.Backdrop = .blur) -> LoomMenuPanel {
        LoomMenuPanel(content: LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 100)), backdrop: backdrop, fill: .white, cornerRadius: 12)
    }

    func testTheBodyAndTheBackdropArePlacedApart() {
        let menu = panel(), body = CGRect(x: 10, y: 10, width: 180, height: 80), bar = CGRect(x: 20, y: 20, width: 100, height: 30)
        XCTAssertEqual(menu.content.frame, menu.bounds)
        XCTAssertEqual(menu.materialView?.frame, menu.bounds)
        menu.bodyRect = body
        XCTAssertEqual(menu.content.frame, body)
        XCTAssertEqual(menu.materialView?.frame, body)
        menu.backdropRect = bar
        XCTAssertEqual(menu.content.frame, body)
        XCTAssertEqual(menu.materialView?.frame, bar)
        XCTAssertNil(panel(.veil).materialView)
    }

    private func part(_ menu: LoomMenuPanel, _ index: Int) throws -> SimpleLayer { try XCTUnwrap(menu.paintedOverlays.dropFirst(index).first) }

    func testAPanelHasTheShadowAndTheRimOfTheMac() throws {
        let content = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let menu = LoomMenuPanel(content: content, backdrop: .veil, dark: false, fill: .white, cornerRadius: 12)
        XCTAssertEqual(menu.paintedOverlays.count, 3)
        XCTAssertFalse(menu.masksToBounds)
        XCTAssertEqual([content.cornerRadius, content.masksToBounds ? 1 : 0], [12, 1])
        let shadow = try XCTUnwrap(part(menu, 0) as? LoomMenuShadowLayer), rim = try part(menu, 1), hairline = try part(menu, 2)
        XCTAssertEqual(shadow.look, .menu)
        XCTAssertEqual(shadow.hole, LoomShownMask(frame: CGRect(x: 40, y: 40, width: 200, height: 100), radius: 12, isInverted: true), "the shadow leaves out the panel")
        XCTAssertEqual([rim.frame, hairline.frame], [menu.bounds, menu.bounds.insetBy(dx: -0.5, dy: -0.5)])
        XCTAssertEqual([rim.borderWidth, hairline.borderWidth], [1, 0.5])
        XCTAssertEqual([rim.cornerRadius, hairline.cornerRadius], [12, 12.5])
        XCTAssertEqual([rim.borderColor, hairline.borderColor], [LoomColor.loomSRGB(red: 1, green: 1, blue: 1, alpha: 0.5), LoomColor.loomSRGB(red: 0, green: 0, blue: 0, alpha: 0.2)])
        XCTAssertTrue([rim, hairline].allSatisfy { $0.paintedBorder != nil })
        menu.bodyRect = CGRect(x: 40, y: 0, width: 160, height: 100)
        menu.backdropRect = CGRect(x: 60, y: 10, width: 100, height: 40)
        XCTAssertEqual(shadow.frame, CGRect(x: 20, y: -30, width: 180, height: 120))
        XCTAssertEqual(rim.frame, CGRect(x: 60, y: 10, width: 100, height: 40))
    }

    func testAPanelTakesItsLookFromItsOptions() throws {
        func menu(_ backdrop: LoomMenuPanel.Backdrop, dark: Bool = true, rim: Bool = true, shadow: LoomMenuPanel.Shadow? = nil) -> LoomMenuPanel {
            LoomMenuPanel(content: LoomHostView(frame: CGRect(x: 0, y: 0, width: 60, height: 60)), backdrop: backdrop, dark: dark, fill: .white, glassTint: .white, scale: 2, cornerRadius: 8,
                          rim: rim, shadow: shadow, glassHostsContent: false, rasterizesVeil: false)
        }
        XCTAssertEqual(menu(.glass).backdrop, .blur, "without system glass the panel blurs, as on the Mac")
        XCTAssertEqual([true, false].map { (menu(.glass, dark: $0).materialView as? LoomMenuMaterial)?.dark }, [true, false])
        XCTAssertNil(menu(.veil).materialView)
        XCTAssertTrue(menu(.veil, rim: false).paintedOverlays.isEmpty)
        XCTAssertEqual(menu(.veil).paintedOverlays.compactMap { $0.borderColor?.alpha }, [0.1, 0.85])
        for shadow in [LoomMenuPanel.Shadow.menu, .glassMenu] { XCTAssertEqual(try (part(menu(.veil, rim: false, shadow: shadow), 0) as? LoomMenuShadowLayer)?.look, shadow) }
    }

    func testAMenuSurfaceHandsItsStyleToThePanel() {
        func edges(dark: Bool, rim: Bool) -> [CGFloat] {
            let content = LoomHostView(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
            return LoomMenuSurface(content: content, style: (.veil, dark, .white, 8, rim), size: content.frame.size, scale: 2).panel.paintedOverlays.dropFirst().compactMap { $0.borderColor?.alpha }
        }
        XCTAssertEqual([edges(dark: false, rim: true), edges(dark: true, rim: true), edges(dark: true, rim: false)], [[0.5, 0.2], [0.1, 0.85], []])
    }

    func testHitsStopAtTheRevealedPart() {
        let menu = panel()
        menu.bodyRect = CGRect(x: 10, y: 10, width: 180, height: 80)
        menu.backdropRect = CGRect(x: 20, y: 20, width: 100, height: 30)
        XCTAssertIdentical(menu.hitTest(CGPoint(x: 150, y: 60)), menu.content)
        menu.clipsContentHitsToReveal = true
        XCTAssertIdentical(menu.hitTest(CGPoint(x: 150, y: 60)), menu)
        XCTAssertIdentical(menu.hitTest(CGPoint(x: 50, y: 30)), menu.content)
        menu.backdropRect = menu.bodyRect
        XCTAssertIdentical(menu.hitTest(CGPoint(x: 150, y: 60)), menu.content)
        XCTAssertNil(menu.hitTest(CGPoint(x: 300, y: 60)))
    }
}
#endif
