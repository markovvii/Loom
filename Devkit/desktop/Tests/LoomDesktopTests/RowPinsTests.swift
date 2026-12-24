@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class RowPinsTests: XCTestCase {
    private static let size = CGSize(width: 200, height: 300)
    private static let rows = """
    state rows = range(40)
    ScrollView { List(spacing: 0) { for row in rows key row { Rect().frame(height: 50).fillWidth() }.rowHeight(50) } }.fillWidth().fillHeight()
    """
    private static let nested = """
    state rows = range(40)
    VStack(spacing: 0) {
        Rect().frame(height: 33).fillWidth()
        ScrollView { VStack(spacing: 0) {
            Rect().frame(height: 77).fillWidth()
            List(spacing: 5) { for row in rows key row { Rect().frame(height: 40 + row % 3 * 13.3).fillWidth() }.rowHeight(40 + row % 3 * 13.3) }.padding(top: 9)
        } }.fillWidth().fillHeight()
    }.fillWidth().fillHeight()
    """
    private static let fits = """
    state rows = range(40)
    ViewThatFits {
        HStack(spacing: 0) { Rect().frame(width: 500, height: 10); ScrollView { Rect().frame(height: 900) } }
        ScrollView { List(spacing: 0) { for row in rows key row { Rect().frame(height: 50).fillWidth() }.rowHeight(50) } }.fillWidth().fillHeight()
    }
    """
    private static let log = """
    state log = []
    on rowPinRows(first, last) { log = log + ["rows \\(first) \\(last)"] }
    on rowPinHeld(id, held, away) { log = log + ["\\(id) \\(held) \\(away)"] }
    on rowPinScroll(moving) { log = log + ["scroll \\(moving)"] }

    """
    private static let days = log + """
    ZStack(alignment: .topLeading) {
        for day in range(4) key day {
            Rect().frame(height: 20).fillWidth().onTap { emit("day", day) }.rowPin(id: "d\\(day)", from: day * 10, to: day * 10 + 9, line: 8).id("d\\(day)")
        }
    }.fillWidth().fillHeight()
    """
    private static let topics = log + """
    ZStack(alignment: .topLeading) {
        for topic in [0, 3, 14, 26] key topic {
            Rect().frame(height: 24).fillWidth().rowPin(id: "t\\(topic)", from: topic, until: topic == 0 ? 3 : topic == 3 ? 14 : topic == 14 ? 26 : nil, line: 8, level: 1).id("t\\(topic)")
        }
        for day in range(4) key day { Rect().frame(height: 20).fillWidth().rowPin(id: "d\\(day)", from: day * 10, until: day < 3 ? day * 10 + 10 : nil, line: 8).id("d\\(day)") }
    }.fillWidth().fillHeight()
    """
    private static let photos = log + """
    ZStack(alignment: .topLeading) { VStack(spacing: 0) { Rect().frame(height: 9).fillWidth(); ZStack(alignment: .topLeading) {
        for run in range(4) key run { Circle().frame(width: 36, height: 36).rowPin(id: "p\\(run)", from: run * 5, to: run * 5 + 3, line: 10, edge: .bottom, top: 3, bottom: 7).id("p\\(run)") }
    }.padding(left: 6, top: 11) } }.fillWidth().fillHeight()
    """
    private static let changing = log + """
    state split = false
    ZStack(alignment: .topLeading) {
        Rect().frame(height: 20).fillWidth().rowPin(id: "date", from: 4, to: 15, line: 8).id("date")
        Rect().frame(height: 20).fillWidth().rowPin(id: "next", from: 16, until: nil, line: 8).id("next")
        Rect().frame(width: 30, height: 30).rowPin(id: "whole", from: split ? 9 : 6, to: 10, line: 10, edge: .bottom).id("whole")
        if split { Rect().frame(width: 30, height: 30).rowPin(id: "part", from: 6, to: 7, line: 10, edge: .bottom).id("part") }
        if split { Rect().frame(width: 30, height: 30).rowPin(id: "late", from: 100, line: 10, edge: .bottom).id("late") }
    }.fillWidth().fillHeight()
    """

    private final class Pair {
        let page: Screen, list: Screen, pins: Screen, scale: Double
        private(set) var time = 0.0

        init(_ pins: String, over list: String = rows, scale: Double = 1, rightToLeft: Bool = false, pinsFirst: Bool = false) throws {
            func open(_ source: String) throws -> Screen {
                let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:], rightToLeft: rightToLeft)
                screen.clock.uptime = { 0 }
                return screen
            }
            let names = pinsFirst ? ["pins", "list"] : ["list", "pins"]
            page = try open("ZStack(alignment: .topLeading) { \(names.map { "Media(\"\($0)\").fillWidth().fillHeight()" }.joined(separator: "\n")) }.fillWidth().fillHeight()")
            (self.list, self.pins, self.scale) = try (open(list), open(pins), scale)
            let (list, pins) = (self.list, self.pins)
            page.embedded = { $0 == "list" ? list : pins }
            pins.pinRows(to: list)
            frame(after: 0)
        }

        func frame(after seconds: Double = 0.001) {
            time += seconds
            page.frame(size, scale: scale, time: time)
        }

        var scroll: Element { list.runtime.lazyForEaches[0].verticalListPlace!.scroll }

        func scroll(to offset: CGFloat) {
            scroll.scrollOffset.y = offset
            frame()
        }

        func set(rows: [Int]) { list.runtime.set("rows", .list(rows.map { .int($0) })) }

        func pin(_ id: String) -> Element? { pins.element(withId: id) }

        func tops(_ ids: [String]) -> [CGFloat] {
            ids.map { pin($0).map { pins.window($0).bounds(CGRect(origin: .zero, size: $0.frame.size)).minY } ?? .nan }
        }

        func path(_ id: String, over duration: Double) -> [CGFloat] {
            guard let e = pin(id), let rowPins = pins.painter.rowPins, let rest = rowPins.shift(of: e) else { return [] }
            return [0, 0.25, 0.5, 0.75, 1].map { ((rowPins.pose(of: e, at: time + duration * $0)?.shift ?? .nan) - rest) }
        }

        func log() -> [String] {
            defer { pins.runtime.set("log", .list([])) }
            return pins.runtime.value(of: "log")?.asList?.compactMap(\.asString) ?? []
        }
    }

    private func check(_ found: [CGFloat], _ expected: [CGFloat], _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(found.count, expected.count, message, line: line)
        for (a, b) in zip(found, expected) where !(abs(a - b) < 0.006) { XCTFail("\(message): \(found) is not \(expected)", line: line) }
    }

    func testThePinsStandWhereLoomUIPutsThem() throws {
        let days = ["d0", "d1", "d2", "d3"], topics = ["t0", "t3", "t14", "t26"], photos = ["p0", "p1", "p2", "p3"]
        let cases: [(name: String, pair: Pair, ids: [String], tops: [(CGFloat, [CGFloat])])] = try [
            ("days", Pair(Self.days), days, [(0, [8, 500, 1000, 1500]), (481, [-1, 19, 519, 1019]), (518, [-38, 8, 482, 982]), (999, [-519, -19, 8, 501]), (1699.5, [-1220, -720, -220, 8]), (640.3, [-160, 8, 360, 860])]),
            ("the alternative that fits", Pair(Self.days, over: Self.fits), days, [(481, [-1, 19, 519, 1019])]),
            ("levels", Pair(Self.topics), topics + days, [(0, [28, 150, 700, 1300, 8, 500, 1000, 1500]), (444, [-318, 28, 256, 856, 8, 56, 556, 1056]), (481, [-355, 39, 219, 819, -1, 19, 519, 1019]), (1699.5, [-1574, -1024, -424, 28, -1220, -720, -220, 8])]),
            ("bottom", Pair(Self.photos), photos, [(0, [157, 254, 503, 753]), (444, [-287, -37, 213, 309]), (518, [-361, -111, 139, 254]), (640.3, [-483, -233, 17, 254])]),
            ("nested", Pair(Self.topics, over: Self.nested), topics + days, [(37, [102, 257, 885, 1584, 82, 652, 1235, 1831]), (640.3, [-370, 68, 282, 981, 28, 49, 632, 1228]), (999, [-729, -101, 61, 622, -330, 41, 273, 869])]),
            ("half points", Pair(Self.photos, over: Self.nested, scale: 2), photos, [(37, [254, 363, 654.5, 959.5]), (444, [-153, 151.5, 254, 552.5]), (640.3, [-349.5, -44.5, 233.5, 356])]),
            ("right to left", Pair(Self.photos, over: Self.nested, rightToLeft: true), photos, [(37, [254, 363, 655, 959]), (444, [-153, 152, 254, 552]), (640.3, [-349, -45, 234, 356])]),
        ]
        for test in cases {
            for (offset, tops) in test.tops {
                test.pair.scroll(to: offset)
                check(test.pair.tops(test.ids), tops, "\(test.name) at \(offset)")
            }
        }
    }

    func testThePinsAreDrawnWhereTheyStand() throws {
        func shot(_ body: (URL) throws -> Bool) throws -> Data {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: file) }
            XCTAssertTrue(try body(file))
            return try Data(contentsOf: file)
        }
        let pins = "Rect().fill(\"#c00000\").frame(height: 20).fillWidth()"
        let pair = try Pair("ZStack(alignment: .topLeading) { \(pins).rowPin(from: 0, to: 9, line: 8); \(pins).rowPin(from: 10, to: 19, line: 8); \(pins).rowPin(from: 99) }.fillWidth().fillHeight()")
        let twin = try Screen(document: LoomCompiler.compile("ZStack(alignment: .topLeading) { \(Self.rows.split(separator: "\n")[1]); \(pins).offset(y: 8); \(pins).offset(y: 70) }.fillWidth().fillHeight()"
            .replacingOccurrences(of: "in rows", with: "in range(40)")), title: "", size: Self.size, state: [:])
        func run(_ screen: Screen, _ file: URL) throws -> Bool { try Desktop.run(screen, Options(["pins.loom", "--size", "200x300", "--scale", "2", "--shot", file.path])) }
        pair.scroll.scrollOffset.y = 430
        XCTAssertEqual(try shot { try run(pair.page, $0) }, try shot { try run(twin, $0) })
    }

    func testRowsArriveAndLeaveWhileAPinFloats() throws {
        let pair = try Pair(Self.changing), ids = ["date", "next", "whole"]
        XCTAssertEqual(pair.log(), ["rows 0 11"])
        pair.scroll(to: 330)
        check(pair.tops(ids), [8, 470, 190])
        XCTAssertEqual(pair.log(), ["rows 0 18", "date true true", "whole true true", "scroll true"])
        for (rows, offset, tops, log) in [
            (Array(-3..<40), 480, [8, 470, 190], ["rows 3 21"]),
            ((-3..<40).filter { $0 != 4 }, 430, [8, 470, 190], ["rows 2 20", "date false false"]),
            (Array(-3..<12), 450, [8, 470, 220], ["rows 3 14"]),
            (Array(-3..<48), 450, [8, 500, 220], ["rows 3 20", "date true true"]),
            (Array(-5..<46), 550, [8, 500, 220], []),
        ] as [([Int], CGFloat, [CGFloat], [String])] {
            pair.set(rows: rows)
            pair.frame()
            XCTAssertEqual(pair.scroll.scrollOffset.y, offset)
            check(pair.tops(ids), tops, "\(rows)")
            XCTAssertEqual(pair.log(), log, "\(rows)")
        }
        pair.pins.runtime.set("split", .bool(true))
        pair.frame()
        check(pair.tops(["whole", "part"]), [220, 70])
        XCTAssertLessThan(pair.tops(["late"])[0], -1000)
        pair.set(rows: [])
        pair.frame()
        XCTAssertEqual(pair.log().filter { $0.hasSuffix("false false") }, ["date false false", "part false false", "whole false false"])
    }

    func testRowsReplacedOrSwappedOneForOneAreFoundByTheirKeys() throws {
        let pair = try Pair("ZStack(alignment: .topLeading) { for row in [3, 4, 100] key row { Rect().frame(height: 20).fillWidth().rowPin(from: row).id(\"p\\(row)\") } }.fillWidth().fillHeight()")
        check(pair.tops(["p3", "p4"]), [150, 200])
        pair.set(rows: Array(0..<39) + [100])
        pair.frame()
        check(pair.tops(["p100"]), [1950])
        pair.set(rows: [0, 1, 2, 4, 3] + Array(5..<39) + [100])
        pair.frame()
        check(pair.tops(["p3", "p4"]), [200, 150])
        let generation = pair.list.runtime.childGeneration
        for offset in stride(from: 0, through: 1700, by: 20) { pair.scroll(to: CGFloat(offset)) }
        XCTAssertEqual(pair.list.runtime.childGeneration, generation)
    }

    func testTheDocumentHearsWhenTheListScrollsAndRests() throws {
        let pair = try Pair(Self.days)
        XCTAssertEqual(pair.log(), ["rows 0 11", "d0 true false"])
        pair.scroll(to: 14)
        XCTAssertEqual(pair.log(), ["d0 true true", "scroll true"])
        pair.frame(after: 0.15)
        pair.scroll(to: 505)
        XCTAssertEqual(pair.log(), ["rows 4 22", "d0 false false", "d1 true true"])
        pair.frame(after: 0.19)
        XCTAssertEqual(pair.log(), [])
        XCTAssertNotNil(pair.pins.clock.next)
        pair.frame(after: 0.02)
        XCTAssertEqual(pair.log(), ["scroll false"])
        pair.frame()
        pair.set(rows: Array(-2..<40))
        pair.frame()
        XCTAssertEqual(pair.scroll.scrollOffset.y, 605)
        pair.set(rows: Array(-2..<60))
        pair.frame()
        pair.set(rows: Array(-4..<58))
        pair.frame()
        XCTAssertEqual(pair.scroll.scrollOffset.y, 705)
        XCTAssertFalse(pair.log().contains { $0.hasPrefix("scroll") })
        pair.set(rows: Array(-6..<56))
        pair.scroll(to: 745)
        XCTAssertEqual(pair.scroll.scrollOffset.y, 845)
        XCTAssertEqual(pair.log().last, "scroll true")
        pair.scroll(to: pair.scroll.maxScrollOffset)
        pair.frame(after: 0.21)
        for (rows, end) in [(Array(-6..<50), 2500), ([], 0), (Array(0..<40), 0)] as [([Int], CGFloat)] {
            _ = pair.log()
            pair.set(rows: rows)
            pair.frame()
            XCTAssertEqual(pair.scroll.scrollOffset.y, end)
            XCTAssertFalse(pair.log().contains { $0.hasPrefix("scroll") }, "\(end)")
        }
        pair.frame()
        for screen in [pair.page, pair.list, pair.pins] { XCTAssertNil(screen.painter.wake ?? screen.clock.next) }
    }

    func testAnAnimatedJumpNamesEveryPinOnItsWayAtOnce() throws {
        let list = "import scroll\non jump(y) { scroll.toOffset(\"feed\", y, true) }\n" + Self.rows + ".id(\"feed\")"
        let pair = try Pair(Self.days, over: list)
        _ = pair.log()
        XCTAssertTrue(pair.list.runtime.handle("jump", [.double(1200)]))
        pair.frame()
        XCTAssertLessThan(pair.scroll.scrollOffset.y, 1000)
        XCTAssertEqual(pair.log(), ["rows 18 35", "d0 false false", "d1 true true", "d2 true true", "scroll true"])
        for _ in 0..<40 {
            pair.frame(after: 1.0 / 60)
            check(pair.tops(["d1"]), [min(8, (980 - pair.scroll.scrollOffset.y).rounded())])
        }
        XCTAssertEqual(pair.scroll.scrollOffset.y, 1200)
        XCTAssertEqual(pair.log(), ["d1 false false", "scroll false"])
    }

    func testAfterAHeldChangeThePinsTravelWithTheirRows() throws {
        let pair = try Pair(Self.changing)
        func change(from offset: CGFloat, by way: CGFloat? = nil, _ rows: [Int], to end: CGFloat? = nil, split: Bool = false) {
            pair.set(rows: Array(0..<40))
            pair.pins.runtime.set("split", .bool(false))
            pair.frame()
            pair.scroll(to: offset)
            pair.frame(after: 1)
            let before = pair.tops(["date", "next", "whole"])
            pair.pins.holdRowPins()
            if let way {
                pair.scroll(to: way)
                pair.pins.holdRowPins()
            }
            pair.set(rows: rows)
            if split { pair.pins.runtime.set("split", .bool(true)) }
            pair.frame()
            if let end { pair.scroll(to: end) }
            check(pair.tops(["date", "next", "whole"]), before)
            pair.pins.releaseRowPins(duration: 0.2)
            pair.frame()
        }
        change(from: 100, Array(-2..<40))
        check(pair.tops(["date", "next", "whole"]), [100, 700, 260])
        for id in ["date", "next", "whole"] { check(pair.path(id, over: 0.2), [0, 0, 0, 0, 0], id) }
        change(from: 700, (0..<40).filter { $0 < 12 || $0 > 13 })
        check(pair.path("next", over: 0.2), [0, 0, 0, 0, 0])
        check(pair.path("whole", over: 0.2), [-100, -62.19, -31.54, -9.35, 0])
        change(from: 0, (0..<40).filter { $0 != 8 } + [100], to: 30, split: true)
        check(pair.tops(["date", "next", "whole", "part", "late"]), [170, 720, 370, 270, 1920])
        check(pair.path("part", over: 0.2), [30, 18.66, 9.46, 2.80, 0])
        check(pair.path("late", over: 0.2), [0, 0, 0, 0, 0])
        change(from: 100, (0..<40).filter { $0 != 8 } + [100], to: 130, split: true)
        check(pair.tops(["date", "next", "whole", "part", "late"]), [70, 620, 270, 240, 1820])
        check(pair.path("whole", over: 0.2), [-10, -10, -10, -6.54, 0])
        check(pair.path("part", over: 0.2), [20, 18.66, 9.46, 2.80, 0])
        change(from: 150, by: 200, Array(0..<40), to: 250, split: true)
        check(pair.tops(["part"]), [120])
        check(pair.path("part", over: 0.2), [100, 62.19, 31.54, 9.35, 0])
        change(from: 150, Array(0..<40), to: 260)
        check(pair.path("date", over: 0.2), [42, 0.40, 0, 0, 0])
        check(pair.path("next", over: 0.2), [110, 68.40, 34.69, 10.28, 0])
        XCTAssertNotNil(pair.pins.painter.wake)
        pair.frame(after: 0.2)
        XCTAssertNil(pair.pins.painter.wake)
        let known = LoomStandardLibrary.reduceMotionOverride
        defer { LoomStandardLibrary.reduceMotionOverride = known }
        LoomStandardLibrary.reduceMotionOverride = true
        change(from: 150, Array(0..<40), to: 260)
        check(pair.path("next", over: 0.2), [0, 0, 0, 0, 0])
        XCTAssertNil(pair.pins.painter.wake)
    }

    func testASecondHoldBeforeTheNextFrameKeepsTheFirstPlaces() throws {
        let pair = try Pair(Self.changing)
        pair.scroll(to: 700)
        pair.frame(after: 1)
        let before = pair.tops(["next", "whole"])
        pair.pins.holdRowPins()
        pair.pins.releaseRowPins(duration: 0.2)
        pair.pins.holdRowPins()
        pair.set(rows: (0..<40).filter { $0 < 12 || $0 > 13 })
        pair.frame()
        check(pair.tops(["next", "whole"]), before)
        pair.pins.releaseRowPins(duration: 0.2)
        pair.frame()
        check(pair.path("whole", over: 0.2), [-100, -62.19, -31.54, -9.35, 0])
    }

    func testAPinMovesInStepWithTheAnimatedRowItBelongsTo() throws {
        let pair = try Pair(Self.changing)
        pair.scroll(to: 640)
        pair.frame(after: 1)
        pair.pins.holdRowPins()
        pair.list.change(0.2) { $0.set("rows", .list((0..<40).filter { $0 != 15 }.map { .int($0) })) }
        pair.pins.releaseRowPins(duration: 0.2)
        pair.frame()
        let rows = pair.list.runtime.lazyForEaches[0].children, next = try XCTUnwrap(pair.pin("next"))
        let row = try XCTUnwrap(rows.first { pair.list.runtime.rowKey(of: $0) == .int(16) }?.children.first)
        var seen: Set<Int> = []
        for _ in 0..<12 {
            let shown = try XCTUnwrap(pair.pins.painter.rowPins?.pose(of: next, at: pair.time)).shift
            let place = (pair.list.painter.animated(row)?.frame ?? row.frame).minY - pair.scroll.scrollOffset.y
            XCTAssertEqual(shown, place, accuracy: 0.51)
            seen.insert(Int(shown))
            pair.frame(after: 0.02)
        }
        XCTAssertGreaterThan(seen.count, 5)
    }

    func testAHeldPinTravelsFromItsOldLeaderToTheNew() throws {
        let pair = try Pair(Self.topics)
        for (from, to, tops, paths) in [
            (440, 460, [60, 8, 40], [[-32, -19.90, -10.09, -2.99, 0], [0, 0, 0, 0, 0], [20, 12.44, 6.31, 1.87, 0]]),
            (470, 520, [28, -40, 8], [[22, 13.68, 6.94, 2.06, 0], [48, 31.09, 15.77, 4.67, 0], [22, 3.09, 0, 0, 0]]),
        ] as [(CGFloat, CGFloat, [CGFloat], [[CGFloat]])] {
            pair.scroll(to: from)
            pair.frame(after: 1)
            pair.pins.holdRowPins()
            pair.scroll(to: to)
            pair.pins.releaseRowPins(duration: 0.2)
            pair.frame()
            check(pair.tops(["t3", "d0", "d1"]), tops)
            for (id, path) in zip(["t3", "d0", "d1"], paths) { check(pair.path(id, over: 0.2), path, "\(id) to \(to)") }
        }
    }

    func testAPinSlidesFromOneLeaderToTheNext() throws {
        let pair = try Pair(Self.topics)
        pair.scroll(to: 440)
        check(pair.tops(["t3"]), [28])
        check(pair.path("t3", over: 0.35), [0, 0, 0, 0, 0])
        pair.scroll(to: 460)
        check(pair.tops(["t3"]), [60])
        check(pair.path("t3", over: 0.35), [-32, -16.92, -7.00, -1.37, 0])
        XCTAssertNotNil(pair.pins.painter.wake)
        pair.frame(after: 0.36)
        XCTAssertNil(pair.pins.painter.wake)
        for (offset, top) in [(470, 50), (475, 45)] as [(CGFloat, CGFloat)] {
            pair.scroll(to: offset)
            check(pair.tops(["t3"]), [top])
            check(pair.path("t3", over: 0.35), [0, 0, 0, 0, 0])
        }
        let known = LoomStandardLibrary.reduceMotionOverride
        defer { LoomStandardLibrary.reduceMotionOverride = known }
        LoomStandardLibrary.reduceMotionOverride = true
        pair.scroll(to: 440)
        check(pair.tops(["t3"]), [28])
        check(pair.path("t3", over: 0.35), [0, 0, 0, 0, 0])
        XCTAssertNil(pair.pins.painter.wake)
    }

    func testAPinTakesClicksWhereItStands() throws {
        let pair = try Pair(Self.days)
        func hit(_ y: CGFloat) -> String? { pair.pins.hit(CGPoint(x: 50, y: y)) { $0.kind == .rect }?.element.style.id }
        pair.scroll(to: 700)
        XCTAssertEqual(hit(15), "d1")
        XCTAssertNil(hit(2))
        XCTAssertNil(hit(60))
        pair.pins.pinRows(to: nil)
        pair.frame()
        check(pair.tops(["d1"]), [0])
        XCTAssertEqual(hit(5), "d3")
        pair.pins.pinRows(to: pair.list)
        XCTAssertNil(hit(5))
        pair.frame()
        XCTAssertEqual(hit(15), "d1")
        let other = try Screen(document: LoomCompiler.compile(Self.rows), title: "", size: Self.size, state: ["rows": .list((20..<60).map { .int($0) })])
        other.frame(Self.size, scale: 1, time: 0)
        pair.pins.pinRows(to: other)
        pair.frame()
        check(pair.tops(["d2", "d3"]), [8, 500])
        XCTAssertLessThan(try XCTUnwrap(pair.tops(["d1"]).first), -1000)
    }

    func testAPinTakesClicksFarOutsideItsParent() throws {
        let pair = try Pair("VStack(spacing: 0) { ZStack { Rect().frame(height: 20).fillWidth().onTap { }.rowPin(id: \"day\", from: 10, to: 19).id(\"day\") }.frame(height: 20) }")
        pair.scroll(to: 300)
        check(pair.tops(["day"]), [200])
        XCTAssertEqual(pair.pins.hit(CGPoint(x: 50, y: 210), Screen.interactive)?.element.style.id, "day")
    }

    func testTheListUnderThePinsScrollsAndTakesClicks() throws {
        let pair = try Pair(Self.days, over: Self.rows.replacingOccurrences(of: ".fillWidth() }.rowHeight", with: ".fillWidth().onTap { emit(\"row\", row) } }.rowHeight"))
        pair.pins.passesThroughNonInteractive = true
        var events: [String] = []
        for screen in [pair.list, pair.pins] {
            screen.emitted = { name, arguments in
                events.append("\(name) \(arguments[0].text)")
                return true
            }
        }
        func click(_ y: CGFloat) {
            pair.page.down(CGPoint(x: 50, y: y), button: 0, clicks: 1, modifiers: 0)
            pair.page.up(CGPoint(x: 50, y: y), button: 0, clicks: 1, modifiers: 0)
        }
        XCTAssertTrue(pair.page.scroll(CGPoint(x: 50, y: 100), dx: 0, dy: -700, precise: true))
        pair.frame()
        XCTAssertEqual(pair.scroll.scrollOffset.y, 700)
        for y in [4, 15, 40] as [CGFloat] { click(y) }
        XCTAssertEqual(events, ["row 14", "day 1", "row 14"])
    }

    func testAPinThatMovesUnderTheRestingPointerIsHovered() throws {
        func hovers(_ name: String) -> String { ".onHover { emit(\"\(name)\", hovering) }" }
        let pair = try Pair(Self.days.replacingOccurrences(of: ".onTap { emit(\"day\", day) }", with: ".onTap { }" + hovers("day")),
                            over: Self.rows.replacingOccurrences(of: ".fillWidth() }.rowHeight", with: ".fillWidth()\(hovers("row")) }.rowHeight"))
        pair.pins.passesThroughNonInteractive = true
        var hovered: [String] = []
        for screen in [pair.list, pair.pins] {
            screen.emitted = { name, arguments in
                hovered = arguments[0].isTruthy ? hovered + [name] : hovered.filter { $0 != name }
                return true
            }
        }
        pair.scroll(to: 440)
        pair.page.move(CGPoint(x: 50, y: 40), held: false)
        XCTAssertEqual(hovered, ["row"])
        for (way, name) in [(-25, "day"), (-20, "row")] {
            XCTAssertTrue(pair.page.scroll(CGPoint(x: 50, y: 40), dx: 0, dy: Double(way), precise: true))
            pair.frame()
            XCTAssertEqual(hovered, [name])
        }
        XCTAssertEqual(pair.scroll.scrollOffset.y, 485)
        pair.frame()
        XCTAssertEqual(pair.pins.painter.rowPins?.moved, false)
    }

    func testTheDocumentBuildsOnlyThePinsNearTheViewport() throws {
        let pair = try Pair("""
        state near = [0, -1]
        on rowPinRows(first, last) { near = [first, last] }
        ZStack(alignment: .topLeading) {
            for run in filter(range(100), run => run * 4 + 3 >= near[0] && run * 4 <= near[1]) key run {
                Rect().frame(width: 30, height: 30).rowPin(from: run * 4, to: run * 4 + 3, edge: .bottom).id("p\\(run)")
            }
        }.fillWidth().fillHeight()
        """)
        pair.set(rows: Array(0..<400))
        pair.frame()
        pair.scroll(to: 10_000)
        check(pair.tops(["p51", "p50"]), [270, 170])
        XCTAssertNil(pair.pin("p0"))
        XCTAssertNil(pair.pin("p99"))
    }

    func testPinsUnderTheListGetOneMoreFrameAfterItMoved() throws {
        let pair = try Pair(Self.days, over: "state tall = 3\n" + Self.rows.replacingOccurrences(of: "50", with: "row == tall ? 90 : 50"), pinsFirst: true)
        func settles(_ line: UInt = #line) {
            XCTAssertEqual(pair.page.painter.wake, 0, line: line)
            pair.frame()
            XCTAssertNil(pair.page.painter.wake, line: line)
        }
        settles()
        check(pair.tops(["d0", "d1"]), [8, 540])
        for (tall, top) in [(12, 500), (15, 500), (39, 500), (-1, 500)] {
            pair.list.runtime.set("tall", .int(tall))
            pair.frame()
            settles()
            check(pair.tops(["d1"]), [CGFloat(top)])
        }
        for (rows, top) in [(Array(0..<39) + [100], 500), ([0, 10] + Array(2..<10) + [1] + Array(11..<39) + [100], 50), (Array(2..<40), 400)] {
            pair.set(rows: rows)
            pair.frame()
            settles()
            check(pair.tops(["d1"]), [CGFloat(top)])
        }
        XCTAssertNil(try Pair(Self.days).page.painter.wake)
    }
}
