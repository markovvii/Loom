import LoomCompiler
@testable import LoomCore
import LoomGeometry
import XCTest

final class FocusTraversalTests: XCTestCase {
    private let size = CGSize(width: 300, height: 200)

    private func session(_ source: String) throws -> LoomLayoutSession {
        let session = LoomLayoutSession(document: try LoomCompiler.compile(source), measurer: FixedMeasurer())
        _ = session.layout(in: size)
        return session
    }

    private func order(_ runtime: LoomRuntime, keeping element: Element? = nil) -> [Element] {
        LoomFocusTraversal.order(in: runtime, keeping: element) { $0.kind == .button || $0.style.onTap != nil }
    }

    func testPagerUsesTheSelectedPageEvenThroughARepeatingGroup() throws {
        let session = try session("""
        state page = 0
        VStack {
            TextField("Before").id("before")
            Pager(selection: $page) {
                for i in range(2) { VStack { TextField("Edit").id("field\\(i)") } }
            }.frame(height: 80)
            Button("After") {}.id("after")
        }
        """)
        let runtime = session.runtime
        let first = order(runtime)
        XCTAssertEqual(first.map { $0.style.id }, ["before", "field0", "after"])
        let field = try XCTUnwrap(first.first { $0.style.id == "field0" })
        XCTAssertTrue(LoomFocusTraversal.isVisible(field, in: runtime, forTab: true))
        runtime.set("page", .int(1))
        _ = session.layout(in: size)
        XCTAssertFalse(LoomFocusTraversal.isSelected(field))
        XCTAssertFalse(LoomFocusTraversal.isVisible(field, in: runtime, forTab: false))
        let second = order(runtime, keeping: field)
        XCTAssertEqual(second.map { $0.style.id }, ["before", "field1", "after"])
        XCTAssertTrue(LoomFocusTraversal.next(in: second, after: field, forward: false) === second.last)
        XCTAssertTrue(LoomFocusTraversal.next(in: second, after: second.last, forward: true) === second.first)
        XCTAssertTrue(LoomFocusTraversal.next(in: second, after: second.first, forward: false) === second.last)
        XCTAssertNil(LoomFocusTraversal.next(in: [], after: nil, forward: true))
    }

    func testFocusedFieldUsesItsOwnIdOrTheNearestNamedAncestor() throws {
        let session = try session("""
        VStack {
            VStack {
                TextField("First")
                TextField("Second").id("input")
            }.id("group")
        }.id("outer")
        """)
        let fields = order(session.runtime)
        XCTAssertEqual(fields.map { LoomFocusTraversal.fieldId($0) }, ["group", "input"])
    }

    func testAlternativeSelectionAndTabOptOutAreIndependent() throws {
        let session = try session("""
        state include = true
        ViewThatFits {
            VStack { TextField("Wide").id("wide") }.frame(minWidth: 500)
            VStack { TextField("Narrow").id("narrow") }.focusable(include)
        }
        """)
        let runtime = session.runtime
        let narrow = try XCTUnwrap(order(runtime).first)
        XCTAssertEqual(narrow.style.id, "narrow")
        runtime.set("include", .bool(false))
        _ = session.layout(in: size)
        XCTAssertTrue(order(runtime, keeping: narrow).isEmpty)
        XCTAssertFalse(LoomFocusTraversal.isVisible(narrow, in: runtime, forTab: true))
        XCTAssertTrue(LoomFocusTraversal.isVisible(narrow, in: runtime, forTab: false))
        _ = session.layout(in: CGSize(width: 600, height: 200))
        XCTAssertFalse(LoomFocusTraversal.isSelected(narrow))
        XCTAssertFalse(LoomFocusTraversal.isVisible(narrow, in: runtime, forTab: false))
        XCTAssertEqual(order(runtime).map { $0.style.id }, ["wide"])
    }

    func testControlsInsideATappableRowFollowTheRow() throws {
        let session = try session("""
        state on = false
        List(spacing: 0) {
            for i in range(2) key i {
                HStack {
                    Button("Accept") {}.id("accept\\(i)")
                    Text("Decline").onTap {}.id("decline\\(i)")
                    Toggle(isOn: $on).onTap {}.id("toggle\\(i)")
                    TextField("Name").id("field\\(i)")
                    Button("Off") {}.disabled(true).id("off\\(i)")
                    Button("Mouse") {}.focusable(false).id("mouse\\(i)")
                }.onTap {}.id("row\\(i)")
            }
        }
        """)
        XCTAssertEqual(order(session.runtime).map { $0.style.id }, [
            "row0", "accept0", "decline0", "toggle0", "field0",
            "row1", "accept1", "decline1", "toggle1", "field1",
        ])
    }

    func testShiftTabVisitsTheRowsAndTheirControlsInReverse() throws {
        let session = try session("""
        VStack {
            for i in range(2) key i {
                HStack {
                    Text("Name")
                    Button("Accept") {}.id("accept\\(i)")
                    Button("Dismiss") {}.id("dismiss\\(i)")
                }.onTap {}.id("row\\(i)")
            }
            HStack { Text("Plain") }.onTap {}.id("plain")
        }
        """)
        let items = order(session.runtime)
        XCTAssertEqual(items.map { $0.style.id }, ["row0", "accept0", "dismiss0", "row1", "accept1", "dismiss1", "plain"])
        var backward: [String] = []
        var current: Element? = nil
        for _ in items {
            current = LoomFocusTraversal.next(in: items, after: current, forward: false)
            backward.append(current?.style.id ?? "")
        }
        XCTAssertEqual(backward, items.reversed().map { $0.style.id })
        XCTAssertEqual(Set(items.map { ObjectIdentifier($0) }).count, items.count)
    }

    func testViewsHiddenFromScreenReadersAreNotTabStops() throws {
        let session = try session("""
        ZStack {
            Rect().onTap {}.accessibility(role: "none").id("dim")
            VStack {
                HStack {
                    Button("Inner") {}.id("inner")
                    TextField("Search").id("search")
                }.accessibility(role: "none").id("decor")
                Button("Close") {}.id("close")
            }
        }
        """)
        XCTAssertEqual(order(session.runtime).map { $0.style.id }, ["search", "close"])
    }

    func testRevealUsesTheUpdatedInnerOffsetBeforeScrollingTheParent() throws {
        let session = try session("""
        ScrollView {
            VStack(spacing: 0) {
                Rect().frame(height: 220)
                ScrollView {
                    VStack(spacing: 0) {
                        Rect().frame(height: 160)
                        Button("Nested") {}.frame(height: 32)
                        Rect().frame(height: 160)
                    }.fillWidth()
                }.frame(height: 96).id("inner")
                Rect().frame(height: 400)
            }.fillWidth()
        }.id("outer")
        """)
        let runtime = session.runtime
        let button = try XCTUnwrap(order(runtime).first)
        XCTAssertNil(LoomFocusTraversal.ring(around: button, in: runtime))
        var moved: [String] = []
        LoomFocusTraversal.reveal(button) { parent, delta in
            moved.append(parent.style.id)
            parent.scrollOffset.y += delta
        }
        XCTAssertEqual(moved, ["inner", "outer"])
        let ring = try XCTUnwrap(LoomFocusTraversal.ring(around: button, in: runtime))
        XCTAssertEqual(ring.frame.maxY, LoomFocusTraversal.absoluteFrame(runtime.root).maxY - 5)
        XCTAssertEqual(ring.frame.height, 38)
        XCTAssertGreaterThanOrEqual(ring.radius, 4)
    }

    func testAButtonInAPinnedHeaderHasItsRingWhereTheHeaderIsDrawnAndNeedsNoScrolling() throws {
        let session = LoomLayoutSession(document: try LoomCompiler.compile("""
        state rows = map(range(100), i => ["id": i, "header": i % 50 == 0])
        ScrollView { List(spacing: 0) { for r in rows key r.id {
            if r.header { HStack { Button("Clear") { }.id("clear-\\(r.id)") }.frame(height: 30).fillWidth().sticky() }
            else { Text("Row \\(r.id)").frame(height: 30).fillWidth() }
        } } }
        """, trust: .app), measurer: FixedMeasurer(), trust: .app, visibleRowsOnly: true)
        _ = session.layout(in: size)
        let runtime = session.runtime, scroll: Element = runtime.root, rows = runtime.lazyForEaches[0]
        scroll.scrollOffset.y = 600
        _ = session.layout(in: size)
        let (header, top) = try XCTUnwrap(rows.stickyHeader(top: 600))
        XCTAssertEqual(header, 0)
        rows.pinnedRow = (try XCTUnwrap(runtime.realize(rows, row: header)), top - rows.rowOffsets[header])
        session.engine.layout(scroll, in: size)
        var found: Element?
        scroll.forEachDescendant { if $0.style.id == "clear-0" { found = $0 } }
        let clear = try XCTUnwrap(found)
        let layoutFrame = LoomFocusTraversal.absoluteFrame(clear)
        let frame = layoutFrame.offsetBy(dx: 0, dy: 600)
        XCTAssertGreaterThanOrEqual(frame.minY, 0)
        XCTAssertLessThanOrEqual(frame.maxY, 30)
        let ring = try XCTUnwrap(LoomFocusTraversal.ring(around: clear, in: runtime))
        XCTAssertEqual(ring.frame, frame.insetBy(dx: -3, dy: -3))
        var moved: [CGFloat] = []
        LoomFocusTraversal.reveal(clear) { _, delta in moved.append(delta) }
        XCTAssertEqual(moved, [])
        rows.pinnedRow = nil
        XCTAssertEqual(LoomFocusTraversal.absoluteFrame(clear), layoutFrame)
        XCTAssertNil(LoomFocusTraversal.ring(around: clear, in: runtime))
    }

    func testRowsOfAListAreVisitedInDocumentOrderHoweverTheyWereCreated() throws {
        let source = """
        state rows = map(range(100), i => ["id": i, "title": "Row \\(i)"])
        on rename(i) { rows[i].title = "Renamed" }
        ScrollView { List(spacing: 0) { for r in rows key r.id { Button(r.title) { emit("open", r.id) }.frame(height: 40).id("r\\(r.id)") } } }
        """
        func view(_ rows: [Int]) throws -> (LoomRuntime, () -> Void) {
            let runtime = LoomRuntime(document: try LoomCompiler.compile(source, trust: .app), trust: .app), engine = LayoutEngine(measurer: FixedMeasurer())
            let layout = { [size] in
                _ = runtime.flush()
                engine.layout(runtime.root, in: size)
            }
            layout()
            for row in rows { runtime.realize(runtime.lazyForEaches[0], row: row) }
            layout()
            return (runtime, layout)
        }
        func ids(_ runtime: LoomRuntime) -> [String] { order(runtime).map { $0.style.id } }
        XCTAssertEqual(ids(try view([5, 6, 7, 4, 3, 2]).0), ["r2", "r3", "r4", "r5", "r6", "r7"])
        var (runtime, layout) = try view(Array(0...4))
        var rows = try XCTUnwrap(runtime.value(of: "rows")?.asList)
        rows[1] = ["id": 1, "title": "Renamed"]
        runtime.set("rows", .list(rows))
        layout()
        XCTAssertEqual(ids(runtime), ["r0", "r1", "r2", "r3", "r4"])
        (runtime, layout) = try view(Array(0...4))
        _ = runtime.handle("rename", [.int(1)])
        layout()
        XCTAssertEqual(ids(runtime), ["r0", "r1", "r2", "r3", "r4"])
        (runtime, layout) = try view(Array(0...4))
        rows = try XCTUnwrap(runtime.value(of: "rows")?.asList)
        rows.insert(["id": 100, "title": "New"], at: 0)
        runtime.set("rows", .list(rows))
        layout()
        runtime.realize(runtime.lazyForEaches[0], row: 0)
        layout()
        XCTAssertEqual(ids(runtime), ["r100", "r0", "r1", "r2", "r3", "r4"])
    }
}
