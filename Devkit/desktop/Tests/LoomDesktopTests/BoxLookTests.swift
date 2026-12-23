@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class BoxLookTests: XCTestCase {
    private let size = CGSize(width: 140, height: 90)
    private let boxes = [
        ("VStack { }.background(.card)", ".shadow(5)"),
        ("VStack { }.background(.card)", ".shadow(color: \"#ff0000\", radius: 4, x: 3, y: -2, opacity: 0.7)"),
        ("VStack { }.background(.card)", ".shadow(color: .accent, path: false)"),
        ("VStack { }.background(.card).border(.accent, 2)", ".shadow(2).blend(\"multiply\")"),
        ("Circle().fill(.green)", ".shadow(color: .accent, radius: 7)"),
        ("Rect().fill(.green)", ".gradient(colors: [\"accent\", \"#ff000080\", \"purple\"], angle: 30, stops: [0, 0.2, 1])"),
        ("VStack { }", ".gradient(colors: [\"accent\", \"purple\"], type: \"radial\").shadow(3)"),
        ("VStack { }", ".gradient(colors: [\"accent\", \"purple\"], type: \"conic\").border(.green, 2)"),
        ("VStack { }.background(.card)", ".border(.accent, top: 2, bottom: 40, leading: 3, trailing: 200)"),
        ("VStack { }.background(.card).clip()", ".border(\"#ff000080\", top: 6, leading: 9)"),
        ("VStack { }.background(.card)", ".border(.accent, 3, dash: [6, 4])"),
        ("VStack { }.background(.card)", ".border(.accent, 3, dash: [6, 0, 2, 4]).gradient(colors: [])"),
    ]

    private func screen(_ source: String, _ state: [String: Value] = [:]) throws -> Screen {
        try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: state)
    }

    private func picture(_ screen: Screen, _ steps: [String] = []) throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(try Desktop.run(screen, Options(["box.loom", "--scale", "2"] + steps + ["--shot", file.path])))
        return try Data(contentsOf: file)
    }

    private func box(_ screen: Screen, in size: CGSize? = nil) throws -> BoxLook? {
        screen.frame(size ?? self.size, scale: 1, time: 0)
        var found: Element?
        screen.runtime.root.forEachDescendant { if $0.style.id == "box" { found = $0 } }
        guard case let .custom(box) = try screen.painter.look(XCTUnwrap(found)).surface else { return nil }
        return box
    }

    private func page(_ view: String, _ style: String = "") throws -> Screen {
        try screen("""
        state text = ""
        ZStack { \(view)\(style).frame(width: 80, height: 50).cornerRadius(9).id("box") }.fillWidth().fillHeight().background("#d0d0d0")
        """)
    }

    func testAResolvedBoxLooksLikeOneResolvedOnEveryFrame() throws {
        for (view, style) in boxes {
            let resolved = try page(view, style), other = try page(view, style + ".ripple(.red)")
            XCTAssertNotNil(try box(resolved), style)
            XCTAssertNil(try box(other), style)
            let shown = try picture(resolved)
            XCTAssertEqual(shown, try picture(other), style)
            XCTAssertNotEqual(shown, try picture(page(view)), style)
        }
    }

    func testEveryValueOfABoxIsDrawn() throws {
        let styles = ["", ".shadow(6)", ".shadow(radius: 9)", ".shadow(x: 5)", ".shadow(y: 9)", ".shadow(color: \"#ff0000\")", ".shadow(opacity: 0.6)",
                      ".border(.accent, 3)", ".border(.accent, 3, dash: [6, 4])", ".border(.accent, 3, dash: [\"pattern\": [9, 3]])", ".border(.accent, 3, dash: [\"value\": [3, 9]])",
                      ".border(\"#ff000080\", top: 6, leading: 9)", ".border(\"#ff000080\", top: 6, leading: 9).clip()", ".border(\"#ff000080\", bottom: 6, trailing: 9)"]
        func shot(_ style: String) throws -> Data { try picture(page("VStack { }.background(.card)", style)) }
        let pictures = try styles.map(shot)
        XCTAssertEqual(Set(pictures).count, styles.count)
        XCTAssertEqual(try shot(".shadow(color: .black, radius: 6, x: 0, y: 2, opacity: 0.18)"), pictures[1])
        XCTAssertEqual(try shot(".shadow(opacity: 0.18)"), pictures[1])
        XCTAssertEqual(try shot(".shadow(radius: 9, opacity: 0.18)"), pictures[2])
        for style in [".border(\"#ff000080\", top: -5, bottom: 6, trailing: 9)", ".border(\"#ff000080\", 0, bottom: 6, trailing: 9)"] { XCTAssertEqual(try shot(style), pictures[13], style) }
    }

    func testTheSidesOfABoxCoverItsEdgesOnce() throws {
        let view = "VStack { }.background(.card)"
        func sides(_ widths: String) throws -> Data { try picture(page(view, ".border(\"#ff000080\", \(widths))")) }
        func covered(_ edges: [(width: Double, height: Double, x: Double, y: Double)]) throws -> Data {
            let rects = edges.map { "Rect().fill(\"#ff000080\").frame(width: \($0.width), height: \($0.height)).offset(x: \($0.x), y: \($0.y))" }
            return try picture(page("ZStack { \(view).frame(width: 80, height: 50).cornerRadius(9) \(rects.joined(separator: " ")) }"))
        }
        XCTAssertEqual(try sides("top: 6, bottom: 4, leading: 10, trailing: 6"), try covered([(80, 6, 0, -22), (80, 4, 0, 23), (10, 40, -35, 1), (6, 40, 37, 1)]))
        let whole = try covered([(80, 50, 0, 0)])
        for widths in ["top: 60, bottom: 9", "top: 30, bottom: 30", "leading: 90, trailing: 9", "leading: 60, trailing: 60"] { XCTAssertEqual(try sides(widths), whole, widths) }
    }

    func testABoxWithAnotherSurfaceIsNotKept() throws {
        for view in ["TextField(\"\", text: $text)", "SearchField(\"\", text: $text)", "Segments(titles: [\"A\", \"B\"], selected: 0)", "Path(\"M0 0H20V20Z\")", "Rect().glass()", "Rect().mask(\"circle\")",
                     "Rect().alphaMorphology(radius: 2, color: \"#0000ff\")"] {
            XCTAssertNil(try box(page(view, ".shadow(3)")), view)
        }
        let segments = "Segments(titles: [\"A\", \"B\"], selected: 0).border(.accent, 3)"
        XCTAssertEqual(try picture(page(segments, ".shadow(color: \"#00000000\")")), try picture(page(segments)))
    }

    func testAStateColorIsDrawnOnlyInItsState() throws {
        let over = ["--hover", "70,45"], held = ["--mouse-down", "70,45"], away = ["--hover", "2,2"], hover = ".hoverColor(\"#ff0000\")", press = ".pressColor(\"#ff0000\").onTap { }"
        for (content, fill, style) in [("VStack { }", "", ""), ("VStack { }", ".background(.card)", ".border(.accent, 2)"), ("VStack { }", ".background(.card)", ".shadow(4)"), ("Text(\"Loom\")", "", ".opacity(0.5)")] {
            let view = content + fill, plain = try picture(page(view, style)), red = try picture(page(content + ".background(\"#ff0000\")", style))
            XCTAssertNotEqual(plain, red)
            for (color, steps) in [(hover, over), (press, held)] {
                XCTAssertEqual(try picture(page(view, style + color)), plain, style + color)
                XCTAssertEqual(try picture(page(view, style + color), steps), red, style + color)
            }
            XCTAssertEqual(try picture(page(view, style + hover), over + away), plain, style)
            XCTAssertEqual(try picture(page(view, style + hover), ["--mouse-down", "2,2"]), plain, style)
        }
        for color in [hover, press] { XCTAssertNotNil(try box(page("VStack { }.background(.card)", ".shadow(4)" + color)), color) }
    }

    func testABoxInMotionIsDrawnWithItsValuesOfTheMoment() throws {
        func glow(_ style: String) throws -> Data { try picture(page("VStack { }.background(.card)", ".shadow(color: .red, radius: 4, path: false\(style)")) }
        XCTAssertEqual(try glow(").keyframes(shadowOpacity: [0, 1], duration: 1, curve: \"linear\").scrub(by: 0.5)"), try glow(", opacity: 0.5)"))
        XCTAssertEqual(try Set([")", ", x: 6)", ", y: 9)"].map(glow)).count, 3)
        for border in [".border(.red, wide ? 8 : 2, dash: [5, 3])", ".border(wide ? .red : .blue, 4, dash: [5, 3])"] {
            let source = "state wide = false\nZStack { VStack { }.frame(width: 80, height: 50)\(border).animation(.linear(duration: 2)) }.fillWidth().fillHeight().onTap { wide = true }.id(\"box\")"
            let pictures = try [[], ["--tap", "box", "--wait", "1"], ["--tap", "box", "--wait", "3"]].map { try picture(screen(source), $0) }
            XCTAssertEqual(Set(pictures).count, 3, border)
        }
    }

    func testTheGradientOfAResolvedBoxFollowsItsSize() throws {
        let source = "ZStack { VStack { }.fillWidth().fillHeight().gradient(colors: [\"accent\", \"card\"], angle: 30).id(\"box\") }.fillWidth().fillHeight()"
        let shown = try screen(source), kept = try XCTUnwrap(box(shown, in: CGSize(width: 70, height: 60)))
        XCTAssertEqual(try picture(shown), try picture(screen(source)))
        XCTAssertTrue(try box(shown) === kept)
    }

    func testAResolvedBoxFollowsItsStyleAndTheTheme() throws {
        let changes: [(state: [String: Value], dark: Bool)] = [(["tone": .string("red")], false), (["edge": .int(5)], false), ([:], true)]
        for line in ["edge, dash: [4, 2]", "top: edge, leading: edge"] {
            let source = """
            state tone = "accent"
            state edge = 2
            ZStack {
                VStack { }.frame(width: 60, height: 40).cornerRadius(8).id("box")
                    .gradient(colors: [tone, "card"], angle: 30).shadow(color: tone, radius: edge * 2, opacity: 0.6).border(tone, \(line))
            }.fillWidth().fillHeight()
            """
            let before = try picture(screen(source))
            for (state, dark) in changes {
                let shown = try screen(source), fresh = try screen(source, state), kept = try XCTUnwrap(box(shown))
                XCTAssertTrue(try box(shown) === kept)
                shown.show(state)
                if dark { [shown, fresh].forEach { $0.repaint(dark: true) } }
                let after = try picture(shown)
                XCTAssertEqual(after, try picture(fresh), "\(line) \(state)")
                XCTAssertNotEqual(after, before, "\(line) \(state)")
            }
        }
    }
}
