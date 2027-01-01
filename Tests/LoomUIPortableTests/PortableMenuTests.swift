#if LOOM_PORTABLE
import CLoomBridge
import Foundation
import LoomApp; import LoomCompiler
import LoomCore
import LoomGeometry
@testable import LoomNavigation
@testable import LoomUI
import XCTest

final class PortableMenuTests: HeldMotionTestCase {
    private static let source = """
    state items = []
    state selected = -1
    state hovered = -1
    state scrolls = false
    VStack(spacing: 0) { for item, i in items { Rect().frame(width: 160, height: 28).onTap { emit("menuPick", i) }.id("menu.\\(i)") } }.frame(width: 160)
    """
    private var window = LoomViewWindow(size: CGSize(width: 600, height: 400))
    private let owner = LoomHostView(frame: CGRect(x: 20, y: 20, width: 100, height: 40))
    private var picked: [[Int]] = [], closed = 0, held: [LoomMenuPresenter] = []

    override func setUp() {
        super.setUp()
        window.root.addSubview(owner)
    }

    override func tearDown() {
        LoomMenuPanel.motion = nil
        LoomMenuPresenter.closeAll()
        super.tearDown()
    }

    private func open(_ entries: [LoomMenuEntry], at point: CGPoint = CGPoint(x: 40, y: 50), _ backdrop: LoomMenuPanel.Backdrop = .veil, by mode: LoomMenuPresenter.AppearMode = .click,
                      under top: LoomHostView? = nil, of source: String = PortableMenuTests.source, width: Int = 160, _ prepare: (LoomMenuPresenter) -> Void = { _ in }) throws -> LoomMenuPresenter {
        let document = try LoomCompiler.compile(source.replacingOccurrences(of: "160", with: "\(width)"))
        let menu = LoomMenuPresenter(entries: entries, style: .init(backdrop: backdrop, dark: false, fill: .white), appearMode: mode) { items in
            LoomView(document: document, context: LoomUIContext(theme: .light, localize: { $0 }), initialState: ["items": items], trust: .app, rendersInitially: false)
        }
        menu.onPick = { [weak self] in self?.picked.append($0) }
        menu.onClose = { [weak self] in self?.closed += 1 }
        menu.topPanel = top.map { LoomMenuPresenter.TopPanel(view: $0) }
        prepare(menu)
        _ = window.send(HostEvent(.moved, in: window, at: point))
        menu.show(event: HostEvent(.secondaryDown, in: window, at: point), from: owner)
        held.append(menu)
        return menu
    }

    private func key(_ code: UInt16) -> Bool { window.send(HostEvent(.keyDown, in: window, key: code)) }
    private func shown(_ menu: LoomMenuPresenter, _ level: Int = 0) -> CGRect { menu.levels[level].surface.panel.convert(menu.levels[level].surface.panel.bounds, to: nil) }
    private var three: [LoomMenuEntry] { ["Reply", "Copy", "Delete"].map { LoomMenuEntry(title: $0) } }

    func testTheMenuOpensUnderThePointerInsideTheWindow() throws {
        let menu = try open(three)
        let rect = shown(menu)
        XCTAssertEqual(rect.size, CGSize(width: max(160, LoomMenuLayout.minWidth), height: 84))
        XCTAssertEqual(rect.minY, 50, accuracy: 0.5)
        XCTAssertEqual(rect.minX, 42, accuracy: 0.5)
        let low = try open(three, at: CGPoint(x: 590, y: 395))
        XCTAssertTrue(window.root.bounds.contains(shown(low)), "\(shown(low))")
    }

    func testArrowsAndReturnPickARow() throws {
        let menu = try open(three)
        XCTAssertTrue(key(125))
        XCTAssertTrue(key(125))
        XCTAssertEqual(menu.levels[0].selected, 1)
        XCTAssertEqual(menu.levels[0].content.runtime.value(of: "selected"), .int(1))
        XCTAssertTrue(key(36))
        XCTAssertEqual(picked, [[1]])
        XCTAssertEqual(closed, 1)
        XCTAssertFalse(key(125), "a closed menu takes no keys")
    }

    func testUnderATitleBarAMenuOpensAndHearsThePointerWhereItIs() throws {
        window.root.frame.origin.y = 30
        let menu = try open(three, at: CGPoint(x: 40, y: 80)), panel = menu.levels[0].surface.panel
        XCTAssertEqual(panel.convert(CGPoint.zero, to: window.root).y, 50, accuracy: 0.5)
        _ = window.send(HostEvent(.moved, in: window, at: CGPoint(x: 100, y: 80 + 14)))
        XCTAssertEqual(menu.levels[0].hovered, 0)
        _ = window.send(HostEvent(.moved, in: window, at: CGPoint(x: 100, y: 80 + 70)))
        XCTAssertEqual(menu.levels[0].hovered, 2)
    }

    func testTheSelectionFollowsItsRowThroughAnUpdate() throws {
        let source = NSObject()
        func rows(_ ids: String...) -> [LoomMenuEntry] {
            ids.map {
                var row = LoomMenuEntry(title: $0)
                row.id = .string($0)
                return row
            }
        }
        let menu = try open(rows("a", "b")) { $0.rootSource = source; $0.firstRow = 1 }
        XCTAssertEqual(menu.levels[0].selected, 1)
        menu.update(source: source, entries: rows("new", "a", "b"))
        XCTAssertEqual(menu.levels[0].selected, 2)
        XCTAssertEqual(menu.levels[0].content.runtime.value(of: "selected"), .int(2))
        menu.update(source: source, entries: rows("new", "a"))
        XCTAssertNil(menu.levels[0].selected)
    }

    func testAMenuThatStaysAtItsTriggerIsOnlyPushedInsideTheWindow() throws {
        let menu = try open(three, at: CGPoint(x: 590, y: 395)) { $0.staysAtTrigger = true }
        XCTAssertEqual(shown(menu).maxX, 600 - LoomMenuPlacement.margin, accuracy: 0.5)
        XCTAssertEqual(shown(menu).maxY, 400 - LoomMenuPlacement.margin, accuracy: 0.5)
    }

    func testALongMenuUsesTheHeightOfTheWindow() throws {
        let menu = try open((0 ..< 40).map { LoomMenuEntry(title: "\($0)") })
        XCTAssertEqual(shown(menu).height, 400 - 2 * LoomMenuPlacement.inset, accuracy: 0.5)
    }

    func testEscapeAndAClickOutsideClose() throws {
        _ = try open(three)
        XCTAssertTrue(key(53))
        XCTAssertEqual(closed, 1)
        _ = try open(three)
        for kind in [LoomEventKind.primaryDown, .primaryUp] { _ = window.send(HostEvent(kind, in: window, at: CGPoint(x: 500, y: 300))) }
        XCTAssertEqual(closed, 2)
        let other = LoomViewWindow(size: window.frame.size), moved = try open(three)
        other.root.addSubview(owner)
        window.root.addSubview(owner)
        XCTAssertTrue(owner.window === window && moved.isClosed)
        XCTAssertEqual(closed, 3)
        XCTAssertTrue(picked.isEmpty)
    }

    func testThePointerHighlightsARowAndAClickPicksIt() throws {
        let menu = try open(three)
        let point = CGPoint(x: shown(menu).midX, y: shown(menu).minY + 70)
        _ = window.send(HostEvent(.moved, in: window, at: point))
        XCTAssertEqual(menu.levels[0].hovered, 2)
        XCTAssertFalse(window.send(HostEvent(.primaryDown, in: window, at: point)), "the row's document gets the press")
        XCTAssertFalse(menu.isClosed)
        menu.levels[0].content.click(at: menu.levels[0].content.convert(point, from: nil))
        XCTAssertEqual(picked, [[2]])
    }

    func testTheRowUnderThePointerIsNotTheChosenOne() throws {
        let menu = try open(three), row = CGPoint(x: shown(menu).midX, y: shown(menu).minY + 40)
        _ = window.send(HostEvent(.moved, in: window, at: row))
        XCTAssertEqual(menu.levels[0].content.runtime.value(of: "hovered"), .int(1))
        XCTAssertTrue(key(36))
        XCTAssertEqual([menu.levels[0].selected, menu.levels[0].hovered], [nil, 1])
        XCTAssertFalse(menu.isClosed)
        XCTAssertTrue(key(125))
        _ = window.send(HostEvent(.moved, in: window, at: CGPoint(x: 500, y: 300)))
        XCTAssertEqual([menu.levels[0].selected, menu.levels[0].hovered], [0, nil])
        XCTAssertEqual(menu.levels[0].content.runtime.value(of: "hovered"), .int(-1))
        XCTAssertTrue(key(36))
        XCTAssertEqual(picked, [[0]])
    }

    func testARowUnderAStillPointerOpensTheSubmenuItGets() throws {
        let menu = try open(three), source = NSObject(), entries = [LoomMenuEntry(title: "Reply"), LoomMenuEntry(title: "Copy", submenu: three), LoomMenuEntry(title: "Delete")]
        menu.levels[0].source = source
        _ = window.send(HostEvent(.moved, in: window, at: CGPoint(x: shown(menu).midX, y: shown(menu).minY + 40)))
        menu.update(source: source, entries: entries)
        XCTAssertEqual(menu.levels.count, 1)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertEqual(menu.levels.map(\.parentRow), [nil, 1])
        menu.update(source: source, entries: three)
        XCTAssertEqual(menu.levels.count, 1)
        XCTAssertNil(menu.levels[0].selected)
    }

    func testATimerThatFoundNoSubmenuDoesNotStopTheNextOne() throws {
        let source = NSObject(), entries = [LoomMenuEntry(title: "Reply"), LoomMenuEntry(title: "Copy", submenu: three), LoomMenuEntry(title: "Delete")], menu = try open(entries)
        menu.levels[0].source = source
        _ = window.send(HostEvent(.moved, in: window, at: CGPoint(x: shown(menu).midX, y: shown(menu).minY + 40)))
        for (rows, levels) in [(three, [nil]), (entries, [nil, 1])] {
            menu.update(source: source, entries: rows)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
            XCTAssertEqual(menu.levels.map(\.parentRow), levels)
        }
    }

    func testAnUpdateClosesASubmenuWhoseRowIsSwitchedOffOrThatHasNoRows() throws {
        let source = NSObject(), child = NSObject(), on = LoomMenuEntry(title: "Mute", submenu: three, source: child)
        let menu = try open([on]), off = LoomMenuEntry(title: "Mute", enabled: false, submenu: three, source: child)
        menu.levels[0].source = source
        for (updated, entries) in [(source, [off]), (child, [])] {
            menu.update(source: source, entries: [on])
            menu.presentSubmenu(from: menu.levels[0], row: 0)
            XCTAssertEqual(menu.levels.count, 2)
            menu.update(source: updated, entries: entries)
            XCTAssertEqual(menu.levels.count, 1)
            XCTAssertNil(menu.levels[0].selected)
        }
    }

    func testASubmenuOpensBesideItsRowAndClosesWithTheMenu() throws {
        let menu = try open([LoomMenuEntry(title: "Mute", submenu: three), LoomMenuEntry(title: "Pin")])
        menu.presentSubmenu(from: menu.levels[0], row: 0)
        XCTAssertEqual(menu.levels.count, 2)
        let parent = shown(menu), child = shown(menu, 1)
        XCTAssertGreaterThan(child.minX, parent.midX)
        XCTAssertEqual(child.minY, parent.minY, accuracy: 30)
        menu.activate(menu.levels[1], row: 2, byMouse: true)
        XCTAssertEqual(picked, [[0, 2]])
        XCTAssertTrue(menu.isClosed)
    }

    private func use(windowOf size: CGSize) {
        window = LoomViewWindow(size: size)
        window.root.addSubview(owner)
    }

    func testAMenuStaysInsideANarrowWindow() throws {
        use(windowOf: CGSize(width: 380, height: 500))
        for x in stride(from: CGFloat(5), through: 375, by: 10) {
            let menu = try open(three, at: CGPoint(x: x, y: 100), width: 240)
            XCTAssertTrue(window.root.bounds.contains(shown(menu)), "a press at \(x): \(shown(menu))")
            menu.close()
        }
    }

    func testASubmenuStaysInsideANarrowWindow() throws {
        use(windowOf: CGSize(width: 380, height: 500))
        for x in stride(from: CGFloat(5), through: 375, by: 10) {
            let menu = try open([LoomMenuEntry(title: "Mute", submenu: three), LoomMenuEntry(title: "Pin")], at: CGPoint(x: x, y: 100))
            menu.presentSubmenu(from: menu.levels[0], row: 0)
            XCTAssertEqual(menu.levels.count, 2)
            XCTAssertTrue(window.root.bounds.contains(shown(menu, 1)), "a press at \(x): \(shown(menu, 1))")
            menu.close()
        }
    }

    func testAResizedWindowClosesTheMenu() throws {
        let menu = try open(three, at: CGPoint(x: 500, y: 300))
        window.root.frame = CGRect(x: 0, y: 0, width: 380, height: 500)
        XCTAssertTrue(menu.isClosed)
        XCTAssertEqual(closed, 1)
    }

    private func check(_ view: LoomHostView, grewTo scale: CGFloat, from point: CGPoint, line: UInt = #line) {
        let rest = view.convert(view.bounds, to: nil), shown = view.shownFrame.offsetBy(dx: rest.minX - view.frame.minX, dy: rest.minY - view.frame.minY)
        let origin = CGPoint(x: min(max(point.x, rest.minX), rest.maxX), y: min(max(point.y, rest.minY), rest.maxY))
        let expected = [origin.x + (rest.minX - origin.x) * scale, origin.y + (rest.minY - origin.y) * scale, rest.width * scale, rest.height * scale]
        for (number, wanted) in zip([shown.minX, shown.minY, shown.width, shown.height], expected) { XCTAssertEqual(number, wanted, accuracy: 1e-4, "\(shown)", line: line) }
    }

    func testAMenuGrowsOutOfThePointerAsOnTheMac() throws {
        for (point, backdrop) in [(CGPoint(x: 40, y: 50), LoomMenuPanel.Backdrop.veil), (CGPoint(x: 300, y: 350), .blur), (CGPoint(x: 590, y: 395), .veil)] {
            let panel = try open(three, at: point, backdrop).levels[0].surface.panel, start = now
            var growth = LoomMenuGrowth(from: point, in: panel.bounds, flipped: true)
            (growth.scale, growth.radius) = (0.42, 12)
            let (grown, frames) = growth.frames()
            XCTAssertEqual([frames.first?.scale, frames.last?.scale, frames.first?.radius, frames.last?.radius], [0.42, 1, Double(panel.bounds.height / 2), 12])
            for shape in frames {
                pass(start + shape.fraction * grown.seconds - now)
                check(panel, grewTo: shape.scale, from: point)
                XCTAssertEqual(panel.shownOpacity, Double(shape.opacity), accuracy: 1e-6)
                let corners = panel.subviews.map(\.shownCornerRadius) + panel.paintedOverlays.dropFirst().map(\.shownCornerRadius)
                XCTAssertEqual(corners.count, backdrop == .blur ? 5 : 4)
                for corner in corners.dropLast() { XCTAssertEqual(corner, shape.radius, accuracy: 1e-6) }
                XCTAssertEqual(try XCTUnwrap(corners.last), shape.radius + 0.5, accuracy: 1e-6)
            }
            pass(0.01)
            XCTAssertEqual(panel.shownFrame, panel.frame)
            XCTAssertEqual(panel.shownOpacity, 1)
            XCTAssertEqual(panel.subviews.map(\.shownCornerRadius), panel.subviews.map { _ in 12 })
        }
    }

    func testASubmenuGrowsOutOfItsRow() throws {
        let menu = try open([LoomMenuEntry(title: "Pin"), LoomMenuEntry(title: "Mute", submenu: three)]), content = menu.levels[0].content
        menu.presentSubmenu(from: menu.levels[0], row: 1)
        let panel = menu.levels[1].surface.panel, row = content.convert(content.rect(of: try XCTUnwrap(content.element(id: "menu.1"))), to: nil)
        check(panel, grewTo: 0.55, from: CGPoint(x: 0, y: row.midY))
        pass(0.1)
        let shape = try XCTUnwrap(LoomMenuBubble.pose(opened: 0, closed: nil, at: 0.1, still: false, restingRadius: 12, size: panel.bounds.size))
        check(panel, grewTo: 0.55 + 0.45 * (shape.scale - 0.42) / 0.58, from: CGPoint(x: 0, y: row.midY))
        pass(0.3)
        check(panel, grewTo: 1, from: .zero)
    }

    func testThePanelAboveAMenuSpringsOutOfThePointer() throws {
        let strip = LoomHostView(frame: CGRect(x: 0, y: 0, width: 260, height: 40)), point = CGPoint(x: 80, y: 150), spring = LoomSpringCurve(mass: 5, stiffness: 900, damping: 88, settlingIn: 0.28)
        _ = try open(three, at: point, under: strip)
        let panel = try XCTUnwrap(strip.superview), start = now
        for step in 0..<34 {
            pass(start + 0.28 * Double(step) / 34 - now)
            let time = now - start, fade = LoomTimingCurve(.named("easeOut")).value(at: min(1, time / 0.2))
            check(panel, grewTo: 1 - 0.8 * spring.remaining(at: time), from: CGPoint(x: point.x, y: 1000))
            XCTAssertEqual(panel.shownOpacity, 0.1 + 0.9 * fade, accuracy: 1e-4)
        }
        pass(0.01)
        check(panel, grewTo: 1, from: .zero)
    }

    func testAGrowingMenuTakesThePointerWhereItsRowsRestAndClosesFromWhatIsShown() throws {
        let menu = try open(three), panel = menu.levels[0].surface.panel, rest = shown(menu)
        func opacity() -> Double { sequence(first: panel as LoomHostView) { $0.superview }.reduce(1) { $0 * $1.shownOpacity } }
        pass(0.03)
        let frame = panel.shownFrame, seen = opacity()
        XCTAssertLessThan(frame.height, 70)
        _ = window.send(HostEvent(.moved, in: window, at: CGPoint(x: rest.midX, y: rest.minY + 70)))
        XCTAssertEqual(menu.levels[0].hovered, 2)
        menu.close()
        XCTAssertEqual(panel.shownFrame, frame)
        XCTAssertEqual(opacity(), seen, accuracy: 1e-6)
        pass(0.1)
        XCTAssertGreaterThan(panel.shownFrame.height, frame.height)
        XCTAssertEqual(opacity(), 0.5, accuracy: 1e-6)
        pass(0.11)
        XCTAssertNil(panel.window)
    }

    func testAMenuOfAButtonAndAMenuOfASkinOnlyFade() throws {
        let menus: [(LoomMenuPresenter.AppearMode, LoomMenuMotion?, Double, Double)] = [(.hover, nil, 0.1, 0.2), (.click, LoomMenuMotion(show: 0.4, hide: nil), 0, 0.4)]
        for (mode, motion, start, seconds) in menus {
            LoomMenuPanel.motion = motion
            let panel = try open(three, by: mode).levels[0].surface.panel
            XCTAssertEqual(panel.shownOpacity, start, accuracy: 1e-6)
            pass(seconds / 2)
            XCTAssertEqual(panel.shownOpacity, start + (1 - start) * LoomTimingCurve(.named("easeOut")).value(at: 0.5), accuracy: 1e-4)
            XCTAssertEqual(panel.shownFrame, panel.frame)
            pass(seconds / 2 + 0.01)
            XCTAssertEqual(panel.shownOpacity, 1)
        }
    }

    func testInARightToLeftInterfaceAMenuAndItsSubmenuOpenToTheLeft() throws {
        LoomView.setInterfaceRightToLeft(true)
        defer { LoomView.setInterfaceRightToLeft(false) }
        let menu = try open([LoomMenuEntry(title: "Mute", submenu: three), LoomMenuEntry(title: "Pin")], at: CGPoint(x: 500, y: 50))
        menu.presentSubmenu(from: menu.levels[0], row: 0)
        XCTAssertLessThan(shown(menu).midX, 500)
        XCTAssertLessThan(shown(menu, 1).maxX, shown(menu).midX)
        XCTAssertEqual(menu.levels.map(\.content.userInterfaceLayoutDirection), [.rightToLeft, .rightToLeft])
    }

    func testLosingTheWindowClosesTheMenu() throws {
        _ = try open(three)
        window.isKeyWindow = false
        XCTAssertEqual(closed, 1)
        window.isKeyWindow = true
        _ = try open(three)
        LoomPortableInput.shared.isActive = false
        XCTAssertEqual(closed, 2)
        LoomPortableInput.shared.isActive = true
    }

    func testNarrowTopPanelIsCenteredHorizontallyInPortableWindow() throws {
        let strip = LoomHostView(frame: CGRect(x: 0, y: 0, width: 120, height: 40))
        _ = try open(three, at: CGPoint(x: 80, y: 200)) {
            $0.topPanel = LoomMenuPresenter.TopPanel(view: strip, size: CGSize(width: 200, height: 60), extra: 30)
        }
        XCTAssertEqual(strip.superview?.frame.size, CGSize(width: 200, height: 90))
        XCTAssertEqual(strip.frame, CGRect(x: 40, y: 20, width: 120, height: 40))
    }

    func testASurfaceKeepsItsInsetAroundThePanelAndNeverGoesNegative() {
        let surface = LoomMenuSurface(content: LoomHostView(frame: .zero), style: (.veil, false, .white, 12, true), size: CGSize(width: 120, height: 60), scale: 1)
        XCTAssertEqual(surface.frame.size, CGSize(width: 160, height: 100))
        XCTAssertEqual(surface.panel.frame, CGRect(x: 20, y: 20, width: 120, height: 60))
        surface.frame.size = CGSize(width: 30, height: 40)
        XCTAssertEqual(surface.panel.frame, CGRect(x: 20, y: 20, width: 0, height: 0))
        XCTAssertEqual(LoomMenuPlacement.panelFrame(in: CGSize(width: 30, height: 40)), CGRect(x: 20, y: 20, width: 0, height: 0))
    }

    func testTheCornerOfAShadowIsNeverMoreThanHalfOfTheShorterSide() {
        let shadow = LoomMenuShadowLayer(radius: 8, opacity: 0.2)
        for (corner, shown) in [(12, 5), (5, 5), (3, 3)] as [(CGFloat, CGFloat)] {
            shadow.update(roundedRect: CGRect(x: 0, y: 0, width: 200, height: 10), cornerRadius: corner)
            XCTAssertEqual(shadow.corner, shown)
        }
    }

    func testRevealMasksMaterialAndContentAndRejectsHitsOutsideTheStrip() throws {
        let content = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let panel = LoomMenuPanel(content: content, backdrop: .blur, fill: .clear, cornerRadius: 20, rim: false, shadow: nil)
        panel.clipsContentHitsToReveal = true
        panel.bodyRect = CGRect(x: 20, y: 10, width: 160, height: 80)
        panel.backdropRect = panel.bodyRect
        XCTAssertIdentical(panel.hitTest(CGPoint(x: 178, y: 12)), panel)
        let seconds = (0...36).map { Double($0) / 36 * 0.3 }
        func samples(_ delta: Double, _ swell: Double = 0, end: Double = 0) -> Value {
            .list(seconds.map { t in
                let anticipation = sin(min(1, t / 0.05) * .pi / 2)
                let remaining = pow(1 - min(1, max(0, (t - 0.03) / 0.25)), 3)
                return .double(end + (delta + swell * anticipation) * remaining)
            })
        }
        let track = try XCTUnwrap(LoomKeyframes.parse([
            "maskWidth": samples(-80, 4, end: 160), "maskHeight": samples(-40, 3, end: 80),
            "maskX": samples(-40), "maskY": samples(-20), "maskRadius": .list([.int(20), .int(20)]),
            "maskCurve": .string("continuous"), "duration": .double(0.3), "curve": .string("linear")
        ]))
        var completed = 0
        panel.animateReveal(track) { completed += 1 }
        let material = try XCTUnwrap(panel.materialView)
        XCTAssertEqual(content.shownMask?.frame, CGRect(x: 0, y: 0, width: 80, height: 40))
        XCTAssertEqual(material.shownMask, content.shownMask)
        XCTAssertIdentical(panel.hitTest(CGPoint(x: 30, y: 20)), content)
        for point in [CGPoint(x: 99, y: 11), CGPoint(x: 150, y: 70)] { XCTAssertIdentical(panel.hitTest(point), panel) }
        pass(0.15)
        XCTAssertEqual(completed, 0)
        let mask = try XCTUnwrap(content.shownMask), box = mask.frame
        let expected: [CGFloat] = [-0.281216, -0.210912, 149.313792, 74.797504]
        for (value, target) in zip([box.minX, box.minY, box.width, box.height], expected) { XCTAssertEqual(value, target, accuracy: 0.001) }
        XCTAssertEqual(mask.radius, 20)
        XCTAssertTrue(mask.isContinuous)
        XCTAssertEqual(material.shownMask, content.shownMask)
        pass(0.2)
        XCTAssertEqual(completed, 1)
        for view in [content, material] { XCTAssertNil(view.shownMask) }
        XCTAssertIdentical(panel.hitTest(CGPoint(x: 178, y: 12)), panel)
        XCTAssertIdentical(panel.hitTest(CGPoint(x: 150, y: 70)), content)
    }

    func testPortablePanelClipsContentHitsToCollapsedBackdrop() {
        let content = LoomHostView(frame: CGRect(x: 0, y: 0, width: 160, height: 80))
        let panel = LoomMenuPanel(content: content, backdrop: .veil, fill: .white)
        panel.clipsContentHitsToReveal = true
        panel.bodyRect = panel.bounds
        panel.backdropRect = CGRect(x: 40, y: 20, width: 80, height: 40)
        XCTAssertTrue(panel.hitTest(CGPoint(x: 10, y: 10)) === panel)
        XCTAssertTrue(panel.hitTest(CGPoint(x: 60, y: 30)) === content)
        for open in [panel.bodyRect, nil] {
            panel.backdropRect = open
            XCTAssertIdentical(panel.hitTest(CGPoint(x: 10, y: 10)), content)
        }
    }

    func testACollapsedBackdropBlocksHitsBeforeItAsksWhatTheContentShows() {
        let content = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 100)), behind = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let panel = LoomMenuPanel(content: content, backdrop: .veil, fill: .white), body = CGRect(x: 10, y: 5, width: 180, height: 90)
        panel.addSubview(behind, positioned: .below, relativeTo: content)
        panel.clipsContentHitsToReveal = true
        panel.bodyRect = body
        var asked = 0, revealed = true
        content.pose = {
            asked += 1
            return revealed ? nil : LoomHostViewPose(opacity: nil, offset: CGPoint(x: 150, y: 0), scale: CGSize(width: 1, height: 1))
        }
        func hit(_ x: CGFloat, _ y: CGFloat = 30) -> LoomHostView? { panel.hitTest(CGPoint(x: x, y: y)) }
        panel.backdropRect = CGRect(x: 30, y: 20, width: 80, height: 40)
        for (x, y) in [(29, 30), (110, 30), (50, 19), (50, 60)] as [(CGFloat, CGFloat)] { XCTAssertIdentical(hit(x, y), panel) }
        XCTAssertEqual(asked, 0)
        for (x, y) in [(30, 30), (109, 30), (50, 20), (50, 59)] as [(CGFloat, CGFloat)] { XCTAssertIdentical(hit(x, y), content) }
        XCTAssertEqual(asked, 4)
        revealed = false
        XCTAssertIdentical(hit(30), panel)
        for open in [body, nil] {
            panel.backdropRect = open
            XCTAssertIdentical(hit(29), behind)
            XCTAssertIdentical(hit(170), content)
        }
        XCTAssertEqual(asked, 9)
    }
}

final class PortableDocumentModalTests: HeldMotionTestCase {

    static let chrome = """
    state requested = nil
    state bw = 0
    state bh = 0
    state footer = nil
    state moves = nil
    state morphing = false
    state full = false
    state blur = false
    state dimAlpha = 0.3
    state blurShown = true
    state entrance = nil
    state done = "chrome"
    func frames(duration, curve, opacity, x, y, scale, scaleX, scaleY) = ["duration": duration, "curve": curve, "opacity": opacity, "x": x, "y": y, "scale": scale, "scaleX": scaleX, "scaleY": scaleY]
    func still() = frames(0.01, "linear", [], [], [], [], [], [])
    func fade(duration, from, to) = frames(duration, "linear", [from, to], [], [], [], [], [])
    func move(n, done, dim, box, chrome, content) = ["n": n, "done": done, "dim": dim, "box": box, "chrome": chrome, "content": content]
    func run() = moves == nil ? 0 : moves.n
    func openMotion(steps, layer, n) = layer != nil
        ? move(n, "box", still(), fade(0.8, 0, 1), fade(0.2, 0, 1), still())
        : move(n, done, still(), count(steps) == 0 ? still() : frames(0.8, "linear", [0, 1], [40, 0], [20, 0], [0.5, 1], [], []), fade(0.2, 0, 1), still())
    func closeMotion(kind, layer, n) = layer != nil
        ? move(n, "box", still(), fade(0.8, 1, 0), fade(0.2, 1, 0), still())
        : move(n, "box", still(), frames(0.8, "linear", [1, 0], [0, 20], [0, 10], [1, 0.75], [], []), fade(0.2, 1, 0), still())
    on present(steps, layer) { entrance = steps; moves = openMotion(steps, layer, run() + 1) }
    on dismiss(kind, layer) { moves = closeMotion(kind, layer, run() + 1) }
    ZStack {
        Spacer().fillWidth().fillHeight().onTap { emit("background", x, y) }.id("modal.dim")
        ZStack(alignment: .topLeading) {
            Spacer().frame(width: requested[0], height: requested[1]).id("modal.page")
            Media("modal:content").frame(width: requested[0], height: requested[1]).id("modal.content")
        }.id("modal.container")
        Spacer().frame(width: 0, height: 0)
            .keyframes(opacity: moves == nil ? [] : moves.box.opacity, x: moves == nil ? [] : moves.box.x, y: moves == nil ? [] : moves.box.y, scale: moves == nil ? [] : moves.box.scale, scaleX: moves == nil ? [] : moves.box.scaleX, scaleY: moves == nil ? [] : moves.box.scaleY, duration: moves == nil ? 0.01 : moves.box.duration, curve: moves == nil ? "linear" : moves.box.curve, restart: run())
            .accessibility(role: "none").id("modal.motion.box")
        Spacer().frame(width: 0, height: 0)
            .keyframes(opacity: moves == nil ? [] : moves.chrome.opacity, duration: moves == nil ? 0.01 : moves.chrome.duration, curve: moves == nil ? "linear" : moves.chrome.curve, restart: run())
            .accessibility(role: "none").id("modal.motion.chrome")
        Spacer().frame(width: 0, height: 0)
            .keyframes(opacity: moves == nil ? [] : moves.content.opacity, duration: moves == nil ? 0.01 : moves.content.duration, curve: moves == nil ? "linear" : moves.content.curve, restart: run())
            .accessibility(role: "none").id("modal.motion.content")
    }.frame(width: bw, height: bh)
    """

    private let window = LoomViewWindow(size: CGSize(width: 800, height: 600))
    private var content: TestModalContent!

    override func setUpWithError() throws {
        content = TestModalContent(try LoomCompiler.compile(Self.chrome))
    }

    override func tearDown() {
        for modal in LoomDocumentModal.presented { modal.dismiss(.noneDelayed(duration: 0)) }
        super.tearDown()
    }

    private func present(animated: Bool = true, isOverlay: Bool = false) -> LoomDocumentModal {
        let modal = LoomDocumentModal(content: content, window: window, animated: animated, isOverlay: isOverlay)
        modal.show()
        return modal
    }

    func testAModalOpensCentredFadesInAndTakesFocus() {
        let modal = present()
        XCTAssertTrue(LoomDocumentModal.presented.contains { $0 === modal })
        XCTAssertTrue(modal.isPresented(in: window))
        XCTAssertEqual(modal.rootView.containerFrame, CGRect(x: 250, y: 200, width: 300, height: 200))
        XCTAssertEqual(content.view.convert(content.view.bounds, to: nil), CGRect(x: 250, y: 200, width: 300, height: 200))
        XCTAssertTrue(window.focusTarget === content.view)
        XCTAssertLessThan(modal.rootView.shownOpacity, 0.1)
        XCTAssertFalse(content.events.contains("didAppear"))
        pass(1)
        XCTAssertEqual(modal.rootView.shownOpacity, 1)
        XCTAssertTrue(content.events.contains("didAppear"))
    }

    func testAModalOpensBelowAnOverlayOfItsWindow() {
        let overlay = present(animated: false, isOverlay: true), modal = present(animated: false)
        XCTAssertTrue(window.root.subviews.last === overlay.rootView && window.root.subviews.contains { $0 === modal.rootView })
    }

    private final class Flight: LoomDocumentModalMorphing {
        let isOpening = true, presentedOpeningFrame: CGRect? = nil
        func retarget(to modal: CGRect, contentSize: CGSize) {}
        func cancel() {}
    }

    func testASheetLeavesOutItsEntranceOnlyWhenItGrowsFromThePictureOfTheControl() throws {
        let host = LoomDocumentModal.host
        defer { LoomDocumentModal.host = host }
        func entrance(from picture: LoomPixelImage?) throws -> Value? {
            content = TestModalContent(try LoomCompiler.compile(Self.chrome))
            let snapshot = picture.map { ($0, CGRect(x: 40, y: 40, width: 100, height: 28)) }
            let modal = LoomDocumentModal(content: content, window: window, morphSnapshot: snapshot)
            modal.show()
            let steps = modal.rootView.loomView.runtime.value(of: "entrance")
            modal.dismiss(.noneDelayed(duration: 0))
            pass(5)
            return steps
        }
        let picture = try XCTUnwrap(LoomPixelImage(width: 1, height: 1, bytesPerRow: 4, pixels: [0, 0, 0, 255])), own = try entrance(from: nil)
        XCTAssertEqual(own?.asList?.isEmpty, false)
        LoomDocumentModal.host.morph = { _ in nil }
        XCTAssertEqual(try entrance(from: picture), own)
        LoomDocumentModal.host.morph = { _ in Flight() }
        XCTAssertEqual(try entrance(from: picture)?.asList, [])
        XCTAssertEqual(try entrance(from: nil), own)
    }

    private func assertShown(_ box: LoomPlatformView, _ rest: CGRect, scale: CGFloat, shift: CGPoint, file: StaticString = #filePath, line: UInt = #line) {
        let shown = box.shownFrame, size = box.shownScale
        for (value, expected) in [(size.width, scale), (size.height, scale), (shown.midX - rest.midX, shift.x), (shown.midY - rest.midY, shift.y), (shown.width, rest.width * scale), (shown.height, rest.height * scale)] {
            XCTAssertEqual(value, expected, accuracy: 0.0001, file: file, line: line)
        }
    }

    func testTheBoxFollowsTheDocumentKeyframesAtHalfTime() {
        let modal = present()
        let box = modal.rootView.containerHost
        let rest = modal.rootView.containerFrame
        XCTAssertEqual(rest, CGRect(x: 250, y: 200, width: 300, height: 200))
        XCTAssertEqual(box.shownOpacity, 0, accuracy: 0.0001)
        assertShown(box, rest, scale: 0.5, shift: CGPoint(x: 40, y: 20))
        pass(0.4)
        XCTAssertEqual(box.shownOpacity, 0.5, accuracy: 0.0001)
        assertShown(box, rest, scale: 0.75, shift: CGPoint(x: 20, y: 10))
    }

    func testOpeningCompletionFiresOnceAtTheEndOfTheDoneCarrier() {
        let modal = LoomDocumentModal(content: content, window: window)
        modal.rootView.set(["done": .string("box")])
        modal.show()
        let box = modal.rootView.containerHost
        func appeared() -> Int { content.events.filter { $0 == "didAppear" }.count }
        XCTAssertEqual(appeared(), 0)
        pass(0.4)
        XCTAssertEqual(appeared(), 0)
        XCTAssertEqual(box.shownScale.width, 0.75, accuracy: 0.0001)
        pass(0.39)
        XCTAssertEqual(appeared(), 0)
        pass(0.02)
        XCTAssertEqual(appeared(), 1)
        XCTAssertEqual(box.shownScale.width, 1, accuracy: 0.0001)
        XCTAssertEqual(box.shownFrame, modal.rootView.containerFrame)
        pass(1)
        XCTAssertEqual(appeared(), 1)
    }

    func testDismissHoldsTheLastFrameUntilTheViewIsRemoved() {
        let modal = present()
        modal.rootView.set(["blur": .bool(true)])
        let box = modal.rootView.containerHost
        let rest = modal.rootView.containerFrame
        pass(1)
        XCTAssertEqual(box.shownFrame, rest)
        XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 53)))
        XCTAssertTrue(modal.isClosing)
        XCTAssertEqual(modal.rootView.value("blurShown"), .bool(true))
        pass(0.4)
        XCTAssertNotNil(modal.rootView.view.superview)
        XCTAssertNotNil(modal.content)
        XCTAssertEqual(box.shownOpacity, 0.5, accuracy: 0.0001)
        assertShown(box, rest, scale: 0.875, shift: CGPoint(x: 10, y: 5))
        pass(0.39)
        XCTAssertNotNil(modal.rootView.view.superview)
        XCTAssertGreaterThan(box.shownOpacity, 0)
        pass(0.02)
        XCTAssertNil(modal.rootView.view.superview)
        XCTAssertNil(modal.content)
        XCTAssertEqual(content.events.suffix(3), ["willDisappear", "didDisappear", "detach"])
        XCTAssertEqual(box.shownOpacity, 0, accuracy: 0.0001)
        assertShown(box, rest, scale: 0.75, shift: CGPoint(x: 20, y: 10))
    }

    func testDismissDuringOpeningCutsTheOpeningAndCallsBackOnce() {
        let modal = present()
        let box = modal.rootView.containerHost
        let rest = modal.rootView.containerFrame
        pass(0.1)
        XCTAssertGreaterThan(box.shownOpacity, 0)
        XCTAssertLessThan(box.shownOpacity, 1)
        XCTAssertLessThan(box.shownScale.width, 1)
        XCTAssertEqual(content.events.filter { $0 == "didAppear" }.count, 0)
        modal.dismiss()
        XCTAssertTrue(modal.isClosing)
        XCTAssertEqual(box.shownOpacity, 1, accuracy: 0.0001)
        XCTAssertEqual(box.shownScale.width, 1, accuracy: 0.0001)
        XCTAssertEqual(box.shownFrame, rest)
        XCTAssertEqual(content.events.filter { $0 == "didAppear" }.count, 0)
        pass(0.4)
        XCTAssertEqual(content.events.filter { $0 == "didAppear" }.count, 0)
        XCTAssertEqual(modal.rootView.shownOpacity, 0, accuracy: 0.0001)
        XCTAssertEqual(box.shownOpacity, 0.5, accuracy: 0.0001)
        XCTAssertEqual(box.shownScale.width, 0.875, accuracy: 0.0001)
        XCTAssertEqual(box.shownFrame.midX - rest.midX, 10, accuracy: 0.0001)
        XCTAssertEqual(box.shownFrame.midY - rest.midY, 5, accuracy: 0.0001)
        XCTAssertNotNil(modal.rootView.view.superview)
        pass(0.39)
        XCTAssertNotNil(modal.rootView.view.superview)
        XCTAssertEqual(content.events.filter { $0 == "didAppear" }.count, 0)
        pass(0.02)
        XCTAssertNil(modal.rootView.view.superview)
        XCTAssertNil(modal.content)
        XCTAssertEqual(content.events.filter { $0 == "didAppear" }.count, 0)
        XCTAssertEqual(content.events.filter { $0 == "didDisappear" }.count, 1)
        XCTAssertEqual(content.events.filter { $0 == "detach" }.count, 1)
        XCTAssertEqual(box.shownOpacity, 0, accuracy: 0.0001)
        XCTAssertEqual(box.shownScale.width, 0.75, accuracy: 0.0001)
        XCTAssertEqual(box.shownFrame.midX - rest.midX, 20, accuracy: 0.0001)
        XCTAssertEqual(box.shownFrame.midY - rest.midY, 10, accuracy: 0.0001)
    }

    func testReducedMotionLeavesTheBoxStillAsTheDocumentAnswers() {
        let previous = LoomModalMorph.reduceMotion
        defer { LoomModalMorph.reduceMotion = previous }
        LoomModalMorph.reduceMotion = { true }
        let modal = present()
        let box = modal.rootView.containerHost
        let rest = modal.rootView.containerFrame
        XCTAssertNotNil((modal.rootView.backing as? LoomViewLayer)?.keyframes)
        XCTAssertNil((box.backing as? LoomViewLayer)?.keyframes)
        XCTAssertEqual(box.shownFrame, rest)
        XCTAssertEqual(box.shownScale, CGSize(width: 1, height: 1))
        XCTAssertEqual(box.shownOpacity, 1)
        XCTAssertEqual(modal.rootView.shownOpacity, 0, accuracy: 0.0001)
        pass(0.1)
        XCTAssertEqual(box.shownFrame, rest)
        XCTAssertEqual(box.shownScale, CGSize(width: 1, height: 1))
        XCTAssertEqual(box.shownOpacity, 1)
        XCTAssertEqual(modal.rootView.shownOpacity, 0.5, accuracy: 0.0001)
        pass(0.11)
        XCTAssertEqual(box.shownFrame, rest)
        XCTAssertEqual(box.shownScale, CGSize(width: 1, height: 1))
        XCTAssertEqual(box.shownOpacity, 1)
        XCTAssertEqual(modal.rootView.shownOpacity, 1)
        XCTAssertNil((modal.rootView.backing as? LoomViewLayer)?.keyframes)
        XCTAssertEqual(content.events.filter { $0 == "didAppear" }.count, 1)
    }

    func testActionOverrideAndConsumption() {
        let modal = present(animated: false)
        content.events = []
        content.escapeResult = .invokeNext
        XCTAssertEqual(modal.route("escape"), .invokeNext)
        content.escapeResult = nil
        XCTAssertEqual(modal.route("escape"), .invoked)
        XCTAssertEqual(modal.route("enter"), .rejected)
        modal.rootView.set(["footer": .record(["loading": .bool(true)])])
        XCTAssertEqual(modal.route("enter"), .invoked)
        XCTAssertEqual(content.events, ["askEscape", "askEscape", "askReturn"])
        modal.dismiss()
        XCTAssertEqual(modal.route("cancel"), .rejected)
    }

    func testNilDimAlphaOpens() throws {
        content = TestModalContent(try LoomCompiler.compile(Self.chrome.replacingOccurrences(of: "dimAlpha = 0.3", with: "dimAlpha = nil")))
        XCTAssertTrue(present(animated: false).rootView.window === window)
    }

    func testAccessibilityFollowsVisibleSiblings() {
        content.modalTraits.contentBelow = true
        let modal = present(animated: false)
        let bar = LoomHostView(frame: window.root.bounds)
        window.root.addSubview(bar)
        XCTAssertEqual(LoomDocumentModal.accessibilityChildren(of: window.root), [content.view, modal.rootView, bar])
        content.view.removeFromSuperview()
        XCTAssertEqual(LoomDocumentModal.accessibilityChildren(of: window.root), [modal.rootView, bar])
        window.root.addSubview(content.view)
        XCTAssertEqual(LoomDocumentModal.accessibilityChildren(of: window.root), [modal.rootView, bar, content.view])
        modal.rootView.isHidden = true
        XCTAssertNil(LoomDocumentModal.accessibilityChildren(of: window.root))
        modal.rootView.isHidden = false
        modal.rootView.removeFromSuperview()
        XCTAssertNil(LoomDocumentModal.accessibilityChildren(of: window.root))
    }

    func testReturnStaysWithTheClosingSheetWithoutPreviousFocus() {
        let modal = present()
        XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 53)))
        XCTAssertTrue(modal.isClosing)
        XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 36)))
        pass(1)
        XCTAssertFalse(window.send(HostEvent(.keyDown, in: window, key: 36)))
    }

    func testFocusInAMovedParentBelongsToTheNewWindow() {
        let other = LoomViewWindow(size: window.root.bounds.size)
        let parent = LoomHostView(frame: window.root.bounds)
        other.root.addSubview(parent)
        let moved = LoomDocumentModal(content: content, window: other, animated: false, parentView: parent)
        moved.show()
        window.root.addSubview(parent)
        let field = LoomHostView(frame: content.view.bounds)
        content.view.addSubview(field)
        window.makeFirstResponder(field)
        let top = LoomDocumentModal(content: TestModalContent(content.chrome), window: window, animated: false)
        top.show()
        XCTAssertTrue(window.focusTarget === top.content?.view)
        moved.dismiss()
    }

    func testNestedFocusReturnsOnlyWhileTheFieldBelongsToTheLowerSheet() {
        let lower = present(animated: false)
        let field = LoomHostView(frame: content.view.bounds)
        for round in 0..<12 {
            let moved = round.isMultiple(of: 2)
            content.view.addSubview(field)
            window.makeFirstResponder(field)
            let top = LoomDocumentModal(content: TestModalContent(content.chrome), window: window, parentView: content.view)
            top.show()
            if moved { window.root.addSubview(field) }
            XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 53)))
            XCTAssertEqual(window.focusTarget === field, !moved)
            pass(1)
        }
        lower.dismiss()
    }

    func testEscapeClosesTheTopModalOnly() throws {
        let below = present(animated: false)
        let first = content!
        content = TestModalContent(try LoomCompiler.compile(Self.chrome))
        let top = present(animated: false)
        XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 53)))
        XCTAssertTrue(top.isClosing)
        XCTAssertFalse(below.isClosing)
        XCTAssertTrue(window.focusTarget === first.view)
        _ = window.send(HostEvent(.keyDown, in: window, key: 36))
        XCTAssertEqual(first.events.last, "askReturn")
        pass(1)
        XCTAssertNil(content.view.window)
        XCTAssertEqual(content.events.suffix(3), ["willDisappear", "didDisappear", "detach"])
        XCTAssertNotNil(first.view.window)
        XCTAssertEqual(LoomDocumentModal.presented.count, 1)
    }

    func testEscapeReturnsToTheLowerModalThenToTheEditorAndItsSelection() throws {
        let view = LoomView(document: try LoomCompiler.compile("Rect().fillWidth().fillHeight()"), frame: window.root.bounds, trust: .app)
        window.root.addSubview(view)
        let editor = LoomTypesetEditor()
        editor.attach(to: view)
        let paste = LoomTypesetEditor.pastesText
        defer { editor.detach(); LoomTypesetEditor.pastesText = paste }
        window.makeFirstResponder(view)
        editor.paste("a draft")
        editor.select(NSRange(location: 2, length: 5))
        let below = present(animated: false)
        content = TestModalContent(content.chrome)
        let top = present(animated: false)
        XCTAssertTrue(window.focusTarget === content.view)
        XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 53)))
        pass(1)
        XCTAssertTrue(top.isClosing)
        XCTAssertTrue(window.focusTarget === below.content?.view)
        XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 53)))
        pass(1)
        XCTAssertTrue(below.isClosing)
        let input = try XCTUnwrap(window.focusedTextInput?.documentTextInput)
        LoomTypesetEditor.pastesText = { "message" }
        XCTAssertTrue(input.performCommand("paste:"))
        XCTAssertEqual(editor.string, "a message")
    }

    func testTwoEscapesBeforeTheAnimationsFinishReturnToTheOriginalField() {
        let field = LoomHostView(frame: window.root.bounds)
        window.root.addSubview(field)
        window.makeFirstResponder(field)
        let first = present(animated: false)
        content = TestModalContent(content.chrome)
        let second = present(animated: false)
        for _ in 1...2 { XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 53))) }
        XCTAssertTrue(second.isClosing && first.isClosing)
        XCTAssertTrue(window.focusTarget === field, "what is typed while they close goes to the field")
        XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 36)), "but not a Return")
        pass(1)
        XCTAssertTrue(window.focusTarget === field)
        XCTAssertFalse(window.send(HostEvent(.keyDown, in: window, key: 36)))
    }

    func testClearingFocusForAModalRestoresTheDocumentFieldOnlyWhileEnabled() throws {
        let document = try LoomCompiler.compile("""
        state name = ""
        state locked = false
        TextField(text: $name).disabled(locked).id("field")
        """)
        let view = LoomView(document: document, frame: window.root.bounds, trust: .app)
        window.root.addSubview(view)
        for locked in [false, true] {
            XCTAssertTrue(view.focusField(id: "field"))
            content = TestModalContent(content.chrome)
            content.modalTraits.focus = false
            let modal = present(animated: false)
            XCTAssertNil(window.focusTarget)
            modal.dismiss()
            view.runtime.set("locked", .bool(locked))
            view.updateNow()
            pass(1)
            XCTAssertEqual(view.focusedFieldId, locked ? nil : "field")
        }
    }

    func testDismissalDoesNotFocusAnotherEditorInTheSameView() throws {
        let view = LoomView(document: try LoomCompiler.compile("Rect().fillWidth().fillHeight()"), frame: window.root.bounds, trust: .app)
        window.root.addSubview(view)
        let first = LoomTypesetEditor(), replacement = LoomTypesetEditor()
        first.attach(to: view)
        window.makeFirstResponder(view)
        let modal = present(animated: false)
        modal.dismiss()
        first.detach()
        replacement.attach(to: view)
        defer { replacement.detach() }
        pass(1)
        XCTAssertNil(window.focusedTextInput)
    }

    func testDismissalRespectsFocusChosenDuringTheAnimation() {
        let field = LoomHostView(frame: window.root.bounds), next = LoomHostView(frame: window.root.bounds)
        [field, next].forEach(window.root.addSubview)
        window.makeFirstResponder(field)
        let modal = present(animated: false)
        modal.sheet.handBackKeyboard()
        XCTAssertTrue(window.focusTarget === content.view, "an open window keeps the keyboard")
        _ = window.send(HostEvent(.keyDown, in: window, key: 36))
        modal.dismiss(.noMorph)
        XCTAssertFalse(window.focusTarget === field)
        modal.sheet.handBackKeyboard()
        XCTAssertTrue(window.focusTarget === field, "what is typed after a send goes to the field")
        XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 36)), "but not a Return")
        XCTAssertEqual(content.events.filter { $0 == "askReturn" }.count, 1, "the window sends once")
        window.makeFirstResponder(next)
        pass(1)
        XCTAssertTrue(window.focusTarget === next)
    }

    func testDismissalSkipsHiddenDetachedAndInactiveFields() {
        let other = LoomViewWindow(size: window.root.bounds.size)
        let field = LoomHostView(frame: window.root.bounds)
        for change: () -> Void in [
            { field.isHidden = true },
            { field.removeFromSuperview() },
            { other.root.addSubview(field) },
            { self.window.isKeyWindow = false }
        ] {
            field.isHidden = false
            window.root.addSubview(field)
            window.makeFirstResponder(field)
            content = TestModalContent(content.chrome)
            let modal = present(animated: false)
            modal.dismiss()
            change()
            pass(1)
            XCTAssertNil(window.focusTarget)
            XCTAssertNil(other.focusTarget)
        }
    }

    func testPreservingFocusAndPassivePreviewsLeaveItAloneOnDismissal() {
        let field = LoomHostView(frame: window.root.bounds)
        window.root.addSubview(field)
        for all in [true, false] {
            window.makeFirstResponder(field)
            content = TestModalContent(content.chrome)
            (content.modalTraits.focus, content.modalTraits.handlesAllEvents) = (nil, all)
            let modal = present(animated: false)
            XCTAssertTrue(window.focusTarget === field)
            window.makeFirstResponder(nil)
            modal.dismiss()
            pass(1)
            XCTAssertNil(window.focusTarget)
        }
    }

    func testAClosingModalReturnsTheFocusUnderANoticeButNotUnderAReplacementModal() {
        let field = LoomHostView(frame: window.root.bounds)
        window.root.addSubview(field)
        for (isNotice, comesFirst) in [(true, false), (true, true), (false, false)] {
            window.makeFirstResponder(field)
            let closing = present(animated: false)
            if !comesFirst { closing.dismiss() }
            content = TestModalContent(content.chrome)
            (content.modalTraits.focus, content.modalTraits.redirectsMouse) = (isNotice ? nil : false, isNotice)
            let next = present(animated: false, isOverlay: isNotice)
            closing.dismiss()
            pass(1)
            XCTAssertTrue(!next.isClosing && window.focusTarget === (isNotice ? field : nil))
            content = TestModalContent(content.chrome)
        }
    }

    func testAModalResizesAndFollowsItsWindow() {
        let modal = present(animated: false)
        modal.resize(to: CGSize(width: 400, height: 300), animated: false)
        XCTAssertEqual(content.view.convert(content.view.bounds, to: nil), CGRect(x: 200, y: 150, width: 400, height: 300))
        window.root.frame.size = CGSize(width: 1000, height: 700)
        XCTAssertEqual(modal.rootView.containerFrame, CGRect(x: 300, y: 200, width: 400, height: 300))
    }

    func testTheContentIsInFrontOfTheBackdropAndTheRestReachesIt() {
        let modal = present(animated: false)
        XCTAssertTrue(window.root.hitTest(CGPoint(x: 400, y: 300)) === content.view)
        XCTAssertTrue(window.root.hitTest(CGPoint(x: 20, y: 20)) === modal.rootView.loomView)
        modal.rootView.loomView.click(at: CGPoint(x: 20, y: 20))
        XCTAssertTrue(content.events.contains { $0.lowercased().contains("background") }, "\(content.events)")
    }

    func testComposingTextKeepsDocumentModalOpenOnEscapeAndEnter() throws {
        let modal = present(animated: false)
        let editorView = try view("Rect().fillWidth().fillHeight()")
        let editor = LoomTypesetEditor()
        editor.attach(to: editorView)
        content.view.addSubview(editorView)
        window.makeFirstResponder(editorView)
        editor.mark("か", selecting: NSRange(location: 1, length: 0), replacing: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(window.isComposing)
        XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 53)))
        XCTAssertFalse(modal.isClosing)
        XCTAssertFalse(content.events.contains("askEscape"))
        XCTAssertEqual(editor.markedRange.location, NSNotFound)
        XCTAssertFalse(window.isComposing)

        editor.mark("か", selecting: NSRange(location: 1, length: 0), replacing: NSRange(location: NSNotFound, length: 0))
        _ = window.send(HostEvent(.keyDown, in: window, key: 36))
        XCTAssertFalse(content.events.contains("askReturn"))
        XCTAssertFalse(modal.isClosing)

        let system = TestWindowSystem()
        system.isComposingText = true
        window.system = system
        window.makeFirstResponder(content.view)
        XCTAssertTrue(window.isComposing)
        XCTAssertFalse(window.send(HostEvent(.keyDown, in: window, key: 36)))
        XCTAssertFalse(window.send(HostEvent(.keyDown, in: window, key: 53)))
        XCTAssertFalse(content.events.contains("askReturn"))
        XCTAssertFalse(modal.isClosing)
        system.isComposingText = false
        XCTAssertFalse(window.isComposing)
        _ = window.send(HostEvent(.keyDown, in: window, key: 36))
        XCTAssertTrue(content.events.contains("askReturn"))
        XCTAssertTrue(window.send(HostEvent(.keyDown, in: window, key: 53)))
        XCTAssertTrue(modal.isClosing)
        editor.detach()
    }

    func testDismissalFlightMovesLayerToTarget() throws {
        let flightChrome = try LoomCompiler.compile("""
        state requested = [200, 120]
        state bw = 0
        state bh = 0
        state moves = nil
        state flight = nil
        on dismiss(kind, layer) { moves = ["done": "chrome"] }
        on fly(steps) { flight = steps }
        ZStack(alignment: .topLeading) {
            VStack {
                Media("modal:content").fillWidth().fillHeight().id("modal.content")
            }.frame(width: requested[0], height: requested[1]).id("modal.container")
            Rect().frame(width: 1, height: 1).keyframes(opacity: moves == nil ? [] : [1, 0], duration: 0.05).id("modal.motion.chrome")
            Rect().frame(width: 1, height: 1).keyframes(x: flight == nil ? [] : [0, 5], duration: 0.05).id("modal.motion.flight")
        }.frame(width: bw, height: bh)
        """)
        content = TestModalContent(flightChrome)
        let layerModal = present(animated: false)
        let source = LoomHostView(frame: CGRect(x: 50, y: 60, width: 200, height: 100)), layer = SimpleLayer()
        window.root.addSubview(source)
        let place = CGRect(x: 10, y: 20, width: 60, height: 30), destination = CGRect(x: 5, y: 6, width: 20, height: 10)
        let layerStart = source.convert(place, to: layerModal.rootView.view)
        layerModal.dismiss(.scaleLayerToRect(destination, layer, source, place))
        XCTAssertTrue(layer.superlayer === layerModal.rootView.layer)
        XCTAssertEqual(layer.frame, layerStart)
        XCTAssertEqual(layer.anchorPoint, .zero)
        XCTAssertEqual(layerModal.rootView.value("flight"), LoomDocumentModal.flight(layerStart, destination)[0])
        XCTAssertNotNil(layer.keyframes)
        pass(0.025)
        XCTAssertGreaterThan(layer.shownFrame.minX, layerStart.minX)
        pass(1)
        XCTAssertNil(layerModal.content)

        content = TestModalContent(flightChrome)
        let emptyModal = present(animated: false), unplaced = SimpleLayer()
        emptyModal.dismiss(.scaleLayerToRect(destination, unplaced, source, .zero))
        XCTAssertNil(unplaced.superlayer)
        XCTAssertEqual(emptyModal.rootView.value("flight"), .null)
        pass(1)
        XCTAssertNil(emptyModal.content)
    }

    func testOpeningNonPassiveModalResetsArrowCursor() {
        let kept = LoomModalMorph.arrowCursor
        defer { LoomModalMorph.arrowCursor = kept }
        var resets = 0
        LoomModalMorph.arrowCursor = { resets += 1 }
        content.modalTraits.handlesAllEvents = false
        content.modalTraits.focus = nil
        let preview = present(animated: false)
        XCTAssertNil(LoomDocumentModal.accessibilityChildren(of: window.root))
        XCTAssertEqual(resets, 0)
        preview.dismiss(.noneDelayed(duration: 0))
        pass(1)
        content = TestModalContent(content.chrome)
        _ = present(animated: false)
        XCTAssertEqual(resets, 1)
    }
}
#endif
