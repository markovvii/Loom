@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class TransitionTests: XCTestCase {
    private struct Drawn: Equatable {
        let name: String
        let alpha: Double
        let rect: CGRect
    }

    private final class Stage {
        let painter: Painter
        let session: LoomLayoutSession
        var size = CGSize(width: 200, height: 200)
        private var drawn: [Drawn] = []
        private(set) var wake: Double?

        init(_ source: String) throws {
            let document = try LoomCompiler.compile(source)
            let palette = try Palette(file: nil, name: "Day"), images = try Images(icons: nil, media: nil)
            let type = Typesetter(palette: palette, images: images)
            painter = Painter(type: type, images: images, document: document)
            session = LoomLayoutSession(document: document, measurer: type, visibleRowsOnly: true)
            session.flushed = { [transitions = painter.transitions] in transitions.flushed($0, animation: $1) }
            painter.follow(session)
            painter.art = { [unowned self] name, canvas, rect in
                drawn.append(Drawn(name: name, alpha: (canvas.alpha * 1000).rounded() / 1000, rect: canvas.t.bounds(rect)))
                return true
            }
        }

        @discardableResult
        func draw(_ time: Double, on: Bool? = nil, animated: Double = 0) -> [Drawn] {
            if animated > 0 { session.runtime.animateNextFlush(animated) }
            if let on { session.runtime.set("on", .bool(on)) }
            let root = session.layout(in: size)
            painter.time = time
            drawn = []
            wake = painter.paint(root, size: size, background: Ink(1, 1, 1))
            return drawn
        }
    }

    private func box(_ modifiers: String, on: Bool = false) throws -> Stage {
        try Stage("state on = \(on)\nZStack(alignment: .topLeading) { if on { Image(\"a\").frame(width: 40, height: 40)\(modifiers) } }.fillWidth().fillHeight()")
    }

    private let fades = ".transition(\"fade/1/linear|fade/1/linear\")"
    private let full = CGRect(x: 0, y: 0, width: 40, height: 40)

    func testAViewFadesInAndOutAndThenAsksForNoFrame() throws {
        let stage = try box(fades)
        stage.draw(0)
        XCTAssertNil(stage.wake)
        stage.draw(1, on: true)
        XCTAssertNotNil(stage.wake)
        XCTAssertEqual(stage.draw(1.5).map(\.alpha), [0.5])
        XCTAssertEqual(stage.draw(2.1).map(\.alpha), [1])
        XCTAssertNil(stage.wake)
        XCTAssertEqual(stage.draw(3, on: false).map(\.alpha), [1])
        XCTAssertNotNil(stage.wake)
        XCTAssertEqual(stage.draw(3.25), [Drawn(name: "a", alpha: 0.75, rect: full)])
        XCTAssertEqual(stage.draw(4), [])
        XCTAssertNil(stage.wake)
    }

    func testGrowAndShrinkScaleAroundTheMiddle() throws {
        let stage = try box(".transition(\"grow@0.5/1/linear|shrink@0.5/1/linear\")")
        stage.draw(0)
        stage.draw(1, on: true)
        XCTAssertEqual(stage.draw(1.5), [Drawn(name: "a", alpha: 0.5, rect: CGRect(x: 5, y: 5, width: 30, height: 30))])
        XCTAssertEqual(stage.draw(2), [Drawn(name: "a", alpha: 1, rect: full)])
        stage.draw(3, on: false)
        XCTAssertEqual(stage.draw(3.5), [Drawn(name: "a", alpha: 0.5, rect: CGRect(x: 5, y: 5, width: 30, height: 30))])
        XCTAssertEqual(stage.draw(4), [])
        XCTAssertNil(stage.wake)
    }

    func testTheFirstDocumentAndAResizeShowViewsAtOnce() throws {
        let shown = try box(fades, on: true)
        XCTAssertEqual(shown.draw(0).map(\.alpha), [1])
        XCTAssertNil(shown.wake)
        let resized = try box(fades)
        resized.draw(0)
        resized.size = CGSize(width: 300, height: 200)
        XCTAssertEqual(resized.draw(1, on: true).map(\.alpha), [1])
        XCTAssertNil(resized.wake)
    }

    func testAViewRemovedWhileItEntersLeavesFromWhereItIs() throws {
        let stage = try box(fades)
        stage.draw(0)
        stage.draw(1, on: true)
        XCTAssertEqual(stage.draw(1.5, on: false).map(\.alpha), [0.5])
        XCTAssertEqual(stage.draw(2).map(\.alpha), [0.25])
        XCTAssertEqual(stage.draw(2.5), [])
        XCTAssertNil(stage.wake)
    }

    func testAViewThatReturnsEntersWhileTheOldOneLeaves() throws {
        let stage = try box(fades, on: true)
        stage.draw(0)
        stage.draw(1, on: false)
        XCTAssertEqual(stage.draw(1.5, on: true).map(\.alpha), [0.5])
        XCTAssertEqual(stage.draw(1.75).map(\.alpha), [0.25, 0.25])
        XCTAssertEqual(stage.draw(2.6).map(\.alpha), [1])
        XCTAssertNil(stage.wake)
    }

    func testALeavingViewKeepsItsPlaceAndOrderOutsideTheLayout() throws {
        let stage = try Stage("""
        state on = true
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                Image("a").frame(width: 40, height: 40)
                if on { Image("b").frame(width: 40, height: 40).transition("|fade/1/linear") }
                Image("c").frame(width: 40, height: 40)
            }
        }.fillWidth().fillHeight()
        """)
        let before = stage.draw(0)
        stage.draw(1, on: false)
        let during = stage.draw(1.5)
        XCTAssertEqual(during.map(\.name), ["a", "b", "c"])
        XCTAssertEqual(during.map(\.rect), [before[0].rect, before[1].rect, before[1].rect])
        XCTAssertEqual(stage.draw(2).map(\.name), ["a", "c"])
    }

    func testOnlyTheRootOfARemovedBranchPlaysItsExit() throws {
        let branch = """
        VStack(spacing: 0) {
            Image("a").frame(width: 40, height: 40)
            Image("b").frame(width: 40, height: 40).transition("|fade/1/linear")
        }
        """
        for (exit, names) in [(".transition(\"|fade/1/linear\")", ["a", "b"]), ("", [])] {
            let stage = try Stage("state on = true\nZStack { if on { \(branch)\(exit) } }.fillWidth().fillHeight()")
            stage.draw(0)
            stage.draw(1, on: false)
            XCTAssertEqual(stage.draw(1.5).map(\.name), names, exit)
        }
    }

    func testReduceMotionPlaysTransitionsAsTheMacDoes() throws {
        let stage = try box(fades)
        stage.painter.reducesMotion = true
        stage.draw(0)
        stage.draw(1, on: true)
        XCTAssertEqual(stage.draw(1.5).map(\.alpha), [0.5])
    }

    func testOtherKindsAndOffsetsAppearAndGoAtOnce() throws {
        for transition in ["springGrow|springShrink", "slideLeft|slideLeft", "grow+x10|fade+y5", "bounce|shrink+blur6", "fade/1/spring|fade/1/spring", "fade+below|fade+below", "slide"] {
            let stage = try box(".transition(\"\(transition)\")")
            stage.draw(0)
            XCTAssertEqual(stage.draw(1, on: true, animated: 1), [Drawn(name: "a", alpha: 1, rect: full)], transition)
            XCTAssertNil(stage.wake, transition)
            XCTAssertEqual(stage.draw(2, on: false, animated: 1), [], transition)
            XCTAssertNil(stage.wake, transition)
        }
    }

    func testAFadeWithoutSidesLeavesOnlyWithAnAnimatedUpdate() throws {
        let stage = try box(".transition(\"fade\")")
        stage.draw(0)
        stage.draw(1, on: true)
        XCTAssertEqual(stage.draw(1.1).map(\.alpha), [0.5])
        stage.draw(2)
        XCTAssertEqual(stage.draw(3, on: false), [])
        stage.draw(4, on: true)
        stage.draw(5)
        XCTAssertEqual(stage.draw(6, on: false, animated: 1).map(\.alpha), [1])
        XCTAssertEqual(stage.draw(6.5).map(\.alpha), [0.5])
        XCTAssertEqual(stage.draw(7), [])
    }

    func testAFadeWithItsOwnAnimationLeavesWithoutAnAnimatedUpdate() throws {
        let stage = try box(".transition(\"fade\").animation(duration: 1, curve: \"linear\")")
        stage.draw(0)
        stage.draw(1, on: true)
        XCTAssertEqual(stage.draw(1.5).map(\.alpha), [0.5])
        stage.draw(3)
        XCTAssertEqual(stage.draw(4, on: false).map(\.alpha), [1])
        XCTAssertEqual(stage.draw(4.5).map(\.alpha), [0.5])
        XCTAssertEqual(stage.draw(5), [])
    }

    func testAContentTransitionContainerAndAMatchedViewTakeNoExit() throws {
        for (view, container) in [("", ".contentTransition(\"fade\")"), (".matchedGeometry(\"a\")", "")] {
            let stage = try Stage("state on = true\nZStack { if on { Image(\"a\").frame(width: 40, height: 40).transition(\"|fade/1/linear\")\(view) } }\(container).fillWidth().fillHeight()")
            stage.draw(0)
            XCTAssertEqual(stage.draw(1, on: false), [], view + container)
            XCTAssertNil(stage.wake, view + container)
        }
    }

    private let column = """
    state on = true
    state level = 0
    VStack(alignment: .leading, spacing: 0) {
        Image("a").frame(width: 40, height: 40).zIndex(level)
        if on { Image("b").frame(width: 40, height: 40).transition("|fade/1/linear") }
        Image("c").frame(width: 40, height: 40)
    }.fillWidth().fillHeight()
    """

    func testALeavingViewStaysInPlaceWhileItsSiblingsSlide() throws {
        let stage = try Stage(column), before = stage.draw(0)
        stage.draw(1, on: false, animated: 1)
        let during = stage.draw(1.5), end = stage.draw(3)
        XCTAssertEqual(end.map(\.name), ["a", "c"])
        guard during.map(\.name) == ["a", "b", "c"], end.count == 2 else { return XCTFail("\(during)") }
        XCTAssertEqual(during[1], Drawn(name: "b", alpha: 0.5, rect: before[1].rect))
        XCTAssertGreaterThan(during[2].rect.minY, end[1].rect.minY)
        XCTAssertLessThan(during[2].rect.minY, before[2].rect.minY)
    }

    func testALeavingViewKeepsItsOrderAmongRaisedSiblings() throws {
        let stage = try Stage(column.replacingOccurrences(of: "level = 0", with: "level = 2"))
        XCTAssertEqual(stage.draw(0).map(\.name), ["b", "c", "a"])
        stage.draw(1, on: false)
        XCTAssertEqual(stage.draw(1.5).map(\.name), ["b", "c", "a"])
    }

    func testNothingIsArrangedWhileNothingLeaves() throws {
        let stage = try Stage(column), transitions = stage.painter.transitions
        func arranged() -> Int {
            var count = 0
            stage.session.runtime.root.forEachDescendant { count += transitions.leaving(before: $0).count }
            return count
        }
        stage.draw(0)
        XCTAssertTrue(transitions.isEmpty)
        XCTAssertEqual(arranged(), 0)
        stage.draw(1, on: false)
        XCTAssertFalse(transitions.isEmpty)
        XCTAssertEqual(arranged(), 1)
        stage.draw(3)
        XCTAssertTrue(transitions.isEmpty)
        XCTAssertEqual(arranged(), 0)
    }

    func testAnUpdateWithStructuralAnimationFadesAViewOut() throws {
        let stage = try box(".transition(\"fade\")", on: true)
        stage.session.structuralAnimation = 1
        stage.draw(0)
        XCTAssertEqual(stage.draw(1, on: false).map(\.alpha), [1])
        XCTAssertEqual(stage.draw(1.5).map(\.alpha), [0.5])
        XCTAssertEqual(stage.draw(2), [])
    }

    func testAFixtureShowsItsLastStateAtOnce() throws {
        let stage = try box(fades)
        stage.painter.isFixture = true
        stage.draw(0)
        XCTAssertEqual(stage.draw(1, on: true).map(\.alpha), [1])
        XCTAssertEqual(stage.draw(2, on: false), [])
        XCTAssertNil(stage.wake)
    }

    func testAClickGoesThroughALeavingView() throws {
        let screen = try Screen(document: LoomCompiler.compile("""
        state on = true
        ZStack {
            Rect().frame(width: 200, height: 100).onTap { emit("under") }
            if on { Rect().frame(width: 200, height: 100).onTap { emit("over") }.transition("|fade/1/linear") }
        }
        """), title: "", size: CGSize(width: 200, height: 100), state: [:])
        var events: [String] = []
        screen.emitted = { name, _ in
            events.append(name)
            return true
        }
        screen.clock.uptime = { 0 }
        func click(_ time: Double) {
            screen.frame(CGSize(width: 200, height: 100), scale: 1, time: time)
            screen.down(CGPoint(x: 100, y: 50), button: 0, clicks: 1, modifiers: 0)
            screen.up(CGPoint(x: 100, y: 50), button: 0, clicks: 1, modifiers: 0)
        }
        click(0)
        screen.change(0) { $0.set("on", .bool(false)) }
        click(1)
        XCTAssertEqual(events, ["over", "under"])
    }
}
