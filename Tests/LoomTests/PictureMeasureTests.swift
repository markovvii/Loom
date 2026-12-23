import LoomGeometry
import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class PictureMeasureTests: XCTestCase {
    private final class Album: TextMeasurer {
        var sizes: [String: CGSize]
        private(set) var asked: [String] = []
        private(set) var placed: [String] = []
        private(set) var texts: [String] = []

        init(_ sizes: [String: CGSize] = [:]) { self.sizes = sizes }

        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize {
            texts.append(element.style.text)
            let width = CGFloat(element.style.text.count) * 7
            return width <= maxWidth ? CGSize(width: width, height: 16) : CGSize(width: maxWidth, height: 16 * (width / max(1, maxWidth)).rounded(.up))
        }

        func imageSize(_ element: Element) -> CGSize {
            asked.append(element.style.image)
            return sizes[element.style.image] ?? CGSize(width: 20, height: 20)
        }

        func imagePlaced(_ element: Element) { placed.append(element.style.image) }

        func firstBaseline(_ element: Element) -> CGFloat? { element.kind == .text ? 12 : nil }
    }

    private let naturalSizes = [CGSize(width: 0.5, height: 0.5), CGSize(width: 30, height: 90), CGSize(width: 900, height: 700)]
    private let screen = CGSize(width: 300, height: 400)

    private func frames(_ element: Element) -> [CGRect] {
        element.style.hidden ? [] : [element.frame] + element.children.flatMap(frames)
    }

    private func frame(_ id: String, in root: Element) throws -> CGRect {
        try XCTUnwrap(LayoutEngine.descendant(of: root, id: id)).frame
    }

    private func layout(_ source: String, _ album: Album, state: [String: Value] = [:]) throws -> LoomLayoutSession {
        let session = LoomLayoutSession(document: try LoomCompiler.compile(source), state: state, measurer: album)
        _ = session.layout(in: screen)
        return session
    }

    func testPicturesInABoxOfKnownSizeAreNotAskedForTheirSize() throws {
        let photo = "Image(\"photo\").fillWidth().fillHeight().id(\"photo\")"
        let tile = "ZStack { Rect().fillWidth().fillHeight(); \(photo) }.clip().fillWidth().fillHeight()"
        let sources: [(String, CGRect)] = [
            ("ZStack { \(photo); Text(\"0:42\") }.frame(width: 120, height: 80).padding(4)", CGRect(x: 4, y: 4, width: 112, height: 72)),
            ("ZStack { \(photo) }.frame(width: \"infinity\", height: 80)", CGRect(x: 0, y: 0, width: 300, height: 80)),
            ("ZStack { \(photo) }.frame(width: \"50%\", height: 60)", CGRect(x: 0, y: 0, width: 150, height: 60)),
            ("ZStack { \(photo) }.frame(height: 60).aspect(2)", CGRect(x: 0, y: 0, width: 120, height: 60)),
            ("ZStack { \(tile); Text(\"0:42\") }.frame(width: 120, height: 80)", CGRect(x: 0, y: 0, width: 120, height: 80)),
            ("LazyGrid(columns: 3, spacing: 0) { for i in range(1) key i { ZStack { \(tile); Text(\"0:42\") }.frame(width: \"100%\").aspect(1) } }", CGRect(x: 0, y: 0, width: 100, height: 100)),
        ]
        for (source, expected) in sources {
            var layouts: [[CGRect]] = []
            for size in naturalSizes {
                let album = Album(["photo": size])
                let session = try layout("VStack(alignment: .leading) { \(source) }", album)
                XCTAssertEqual(try frame("photo", in: session.runtime.root), expected, source)
                XCTAssertEqual(album.asked, [], source)
                XCTAssertEqual(album.placed, ["photo"], source)
                layouts.append(frames(session.runtime.root))
            }
            XCTAssertEqual(layouts[1], layouts[0], source)
            XCTAssertEqual(layouts[2], layouts[0], source)
        }
    }

    func testAspectGridTileMeasuresItsDurationBadgeDuringPlacement() throws {
        let document = try LoomCompiler.compile("""
        state duration = "0:42"
        LazyGrid(columns: 3, spacing: 0) {
            for i in range(1) key i {
                ZStack(alignment: .bottomTrailing) {
                    ZStack {
                        Rect().fillWidth().fillHeight()
                        Image("photo").fillWidth().fillHeight().id("photo")
                    }.clip().fillWidth().fillHeight()
                    HStack(spacing: 3) {
                        Image("play.fill").frame(width: 7, height: 8)
                        Text(duration).id("duration")
                    }.padding(h: 6, v: 2).margin(5).id("badge")
                }.frame(width: "100%").aspect(1)
            }
        }
        """)
        let runtime = LoomRuntime(document: document)
        let rows = try XCTUnwrap(runtime.lazyForEaches.first)
        let row = try XCTUnwrap(runtime.realize(rows, row: 0))
        _ = runtime.flush()
        let tile = try XCTUnwrap(row.layoutChildren.first)
        let album = Album()
        let engine = LayoutEngine(measurer: album)
        let cellWidth: CGFloat = 301.0 / 3
        let proposal = CGSize(width: cellWidth, height: .infinity)

        XCTAssertEqual(engine.size(tile, proposal), CGSize(width: 100, height: 100))
        XCTAssertTrue(album.texts.isEmpty)
        XCTAssertTrue(album.asked.isEmpty)

        let viewport = CGSize(width: 301, height: 200)
        engine.layout(runtime.root, in: viewport)
        XCTAssertEqual(Set(album.texts), ["0:42"])
        XCTAssertFalse(album.asked.contains("photo"))
        XCTAssertEqual(album.placed, ["photo"])
        XCTAssertEqual(tile.frame, CGRect(x: 0, y: 0, width: cellWidth, height: 100))
        XCTAssertEqual(try frame("photo", in: tile), CGRect(x: 0, y: 0, width: cellWidth, height: 100))
        XCTAssertEqual(try frame("badge", in: tile), CGRect(x: cellWidth - 60 + 5, y: 75, width: 50, height: 20))
        XCTAssertEqual(try frame("duration", in: tile), CGRect(x: 16, y: 2, width: 28, height: 16))

        let count = album.texts.count
        engine.layout(runtime.root, in: viewport)
        XCTAssertEqual(album.texts.count, count)

        runtime.set("duration", .string("12:04"))
        _ = runtime.flush()
        engine.layout(runtime.root, in: viewport)
        XCTAssertTrue(album.texts.contains("12:04"))
        XCTAssertEqual(tile.frame.size, CGSize(width: cellWidth, height: 100))
        XCTAssertEqual(try frame("badge", in: tile), CGRect(x: cellWidth - 67 + 5, y: 75, width: 57, height: 20))
        XCTAssertEqual(try frame("duration", in: tile), CGRect(x: 16, y: 2, width: 35, height: 16))
    }

    func testPercentAspectOverlayKeepsItsFrameLimitsAndMargins() throws {
        let document = try LoomCompiler.compile("""
        VStack {
            ZStack {
                Image("photo").fillWidth().fillHeight().id("photo")
                Text("0:42")
            }.frame(width: "100%", minWidth: 100, maxWidth: 120, minHeight: 52, maxHeight: 56)
                .aspect(2).padding(3).margin(2).id("tile")
        }
        """)
        let runtime = LoomRuntime(document: document)
        let tile = try XCTUnwrap(LayoutEngine.descendant(of: runtime.root, id: "tile"))
        let album = Album()
        let engine = LayoutEngine(measurer: album)
        let sizes: [(CGFloat, CGSize)] = [
            (91.75, CGSize(width: 104, height: 56)),
            (109.75, CGSize(width: 113, height: 58.5)),
            (151.25, CGSize(width: 124, height: 60)),
        ]
        for (width, expected) in sizes {
            XCTAssertEqual(engine.size(tile, CGSize(width: width, height: .infinity)), expected)
            XCTAssertEqual(tile.widthRange, .exact)
        }
        let measurements = engine.measureCount
        for (width, expected) in sizes.reversed() {
            XCTAssertEqual(engine.size(tile, CGSize(width: width, height: .infinity)), expected)
        }
        XCTAssertEqual(engine.measureCount, measurements)
        XCTAssertTrue(album.texts.isEmpty)

        let cell = CGRect(x: 0, y: 0, width: 109.75, height: 58.5)
        engine.place(tile, cell)
        XCTAssertEqual(tile.frame, CGRect(x: 2, y: 2, width: 105.75, height: 54.5))
        XCTAssertEqual(try frame("photo", in: tile), CGRect(x: 3, y: 3, width: 99.75, height: 48.5))
        let count = album.texts.count
        engine.place(tile, cell)
        XCTAssertEqual(album.texts.count, count)
    }

    func testPercentAspectOverlayWithUnspecifiedWidthMeasuresItsContent() throws {
        let document = try LoomCompiler.compile("""
        VStack {
            ZStack { Text("0:42") }.frame(width: "100%").aspect(2).id("tile")
        }
        """)
        let runtime = LoomRuntime(document: document)
        let tile = try XCTUnwrap(LayoutEngine.descendant(of: runtime.root, id: "tile"))
        let album = Album()
        let engine = LayoutEngine(measurer: album)

        XCTAssertEqual(engine.size(tile, CGSize(width: CGFloat.infinity, height: 120)), CGSize(width: 28, height: 16))
        XCTAssertEqual(album.texts, ["0:42"])
    }

    func testPicturesKeepTheirSizeWhereLayoutReadsIt() throws {
        let photo = "Image(\"photo\").fillWidth().fillHeight().id(\"photo\")"
        let sources: [(String, CGRect)] = [
            ("Image(\"photo\").id(\"photo\")", CGRect(x: 0, y: 0, width: 900, height: 700)),
            ("ZStack { \(photo) }", CGRect(x: 0, y: 0, width: 900, height: 700)),
            ("ZStack { \(photo) }.frame(width: 120)", CGRect(x: 0, y: 0, width: 120, height: 700)),
            ("ZStack { \(photo) }.frame(maxWidth: 120, maxHeight: 80)", CGRect(x: 0, y: 0, width: 120, height: 80)),
            ("ZStack { ZStack { Rect(); \(photo) }.fillWidth().fillHeight() }.frame(width: 120)", CGRect(x: 0, y: 0, width: 120, height: 700)),
            ("ZStack { ZStack { Rect(); Image(\"photo\").id(\"photo\") }.fillWidth().fillHeight() }.frame(width: 120, height: 80)", CGRect(x: 0, y: 0, width: 900, height: 700)),
            ("ZStack { ZStack { \(photo) }.fillWidth() }.frame(width: 120, height: 80)", CGRect(x: 0, y: 0, width: 120, height: 700)),
        ]
        for (source, expected) in sources {
            let album = Album(["photo": CGSize(width: 900, height: 700)])
            let session = try layout("VStack(alignment: .leading) { \(source) }", album)
            XCTAssertEqual(try frame("photo", in: session.runtime.root), expected, source)
            XCTAssertFalse(album.asked.isEmpty, source)
        }
    }

    func testAPhotoKeepsTheSizeThatArrivedWhenItsCaptionAndTheWindowChange() throws {
        let source = """
        state caption = "caption"
        VStack(alignment: .leading, justify: "start") {
            ZStack { Image("photo").fillWidth().fillHeight().id("photo"); Text(caption) }.frame(width: "100%")
        }
        """
        let album = Album(["photo": CGSize(width: 20, height: 20)])
        let session = try layout(source, album)
        XCTAssertEqual(try frame("photo", in: session.runtime.root), CGRect(x: 0, y: 0, width: 300, height: 20))
        album.sizes["photo"] = CGSize(width: 120, height: 90)
        _ = session.layout(in: CGSize(width: 150, height: 400))
        XCTAssertEqual(try frame("photo", in: session.runtime.root), CGRect(x: 0, y: 0, width: 150, height: 90))
        session.runtime.set("caption", .string("another caption"))
        _ = session.layout(in: CGSize(width: 150, height: 400))
        _ = session.layout(in: screen)
        XCTAssertEqual(try frame("photo", in: session.runtime.root), CGRect(x: 0, y: 0, width: 300, height: 90))
    }

    func testACaptionOverAPictureThatFillsATileIsRemeasuredAlone() throws {
        let source = """
        state caption = "one"
        VStack(alignment: .leading) {
            ZStack {
                ZStack { Image("photo").fillWidth().fillHeight().id("photo"); Text(caption).id("caption") }.fillWidth().fillHeight()
            }.frame(width: 200, height: 100)
        }
        """
        let session = try layout(source, Album(["photo": CGSize(width: 900, height: 700)]))
        XCTAssertEqual(try frame("photo", in: session.runtime.root), CGRect(x: 0, y: 0, width: 200, height: 100))
        let settled = session.engine.arrangeCount
        session.runtime.set("caption", .string("two"))
        _ = session.layout(in: screen)
        XCTAssertEqual(session.engine.arrangeCount, settled)
        XCTAssertEqual(try frame("caption", in: session.runtime.root), CGRect(x: 89, y: 42, width: 21, height: 16))
    }

    func testABoxThatLosesItsSizeAsksForThePicture() throws {
        let source = """
        state fixed = true
        state name = "small"
        VStack(alignment: .leading, justify: "start") {
            ZStack { Image(name).fillWidth().fillHeight().id("photo"); Text("caption") }.frame(width: fixed ? 300 : nil, height: fixed ? 60 : nil)
            Text("below").id("below")
        }
        """
        let sizes = ["small": CGSize(width: 40, height: 30), "large": CGSize(width: 500, height: 200)]
        let album = Album(sizes)
        let session = try layout(source, album)
        XCTAssertEqual(album.asked, [])
        XCTAssertEqual(try frame("below", in: session.runtime.root).minY, 68)

        session.runtime.set("name", .string("large"))
        _ = session.layout(in: screen)
        XCTAssertEqual(album.asked, [])
        XCTAssertEqual(try frame("photo", in: session.runtime.root), CGRect(x: 0, y: 0, width: 300, height: 60))

        session.runtime.set("fixed", .bool(false))
        _ = session.layout(in: screen)
        XCTAssertEqual(Set(album.asked), ["large"])
        XCTAssertEqual(try frame("photo", in: session.runtime.root), CGRect(x: 0, y: 0, width: 500, height: 200))
        XCTAssertEqual(try frame("below", in: session.runtime.root).minY, 208)

        session.runtime.set("fixed", .bool(true))
        _ = session.layout(in: screen)
        XCTAssertEqual(try frame("photo", in: session.runtime.root), CGRect(x: 0, y: 0, width: 300, height: 60))
        XCTAssertEqual(try frame("below", in: session.runtime.root).minY, 68)
    }

    private struct Generator {
        var state: UInt64

        mutating func next(_ upperBound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(upperBound))
        }

        mutating func pick<T>(_ list: [T]) -> T { list[next(list.count)] }
        mutating func length() -> String { pick(["40", "100", "160", "n0", "n1"]) }
        mutating func flag() -> String { pick(["b0", "b1", "b2"]) }

        mutating func fill() -> String {
            switch next(6) {
            case 0: return ".fillWidth()"
            case 1: return ".fillHeight()"
            case 2: return ".frame(maxWidth: \(flag()) ? .infinity : \(length())).fillHeight()"
            default: return ".fillWidth().fillHeight()"
            }
        }

        mutating func box() -> String {
            switch next(8) {
            case 0: return ""
            case 1: return fill()
            case 2: return ".frame(width: \(length()))"
            case 3: return ".frame(width: \"50%\").aspect(\(pick(["1", "2"])))"
            case 4: return ".frame(width: \"100%\", height: \(length()))"
            case 5: return ".frame(width: \(flag()) ? \(length()) : nil, height: \(length()))"
            default: return ".frame(width: \(length()), height: \(length()))"
            }
        }

        mutating func extra() -> String { pick(["", "", ".padding(5)", ".margin(3)", ".aspect(1.5)", ".alignSelf(.bottomTrailing)", ".frame(minWidth: 60)", ".hidden(\(flag()))"]) }
        mutating func picture() -> String { "Image(\(pick(["p0", "p1", "\"large\"", "\"unknown\""])))" + (next(5) == 0 ? box() : fill()) + extra() }

        mutating func view(_ depth: Int) -> String {
            guard depth < 5, next(4) > 0 else { return pick([picture(), picture(), "Text(s0)" + extra(), "Rect()" + fill(), "Circle()" + box()]) }
            let content = (0...next(3)).map { _ in view(depth + 1) }.joined(separator: "\n")
            switch next(8) {
            case 0: return "VStack(spacing: 4, alignment: .leading) {\n\(content)\n}" + box() + extra()
            case 1: return "HStack(spacing: 4, alignment: \(pick([".top", ".firstBaseline"]))) {\n\(content)\n}" + box() + extra()
            case 2: return "Grid(columns: 2, spacing: 4) {\n\(content)\n}" + box()
            case 3: return "if \(flag()) {\n\(content)\n} else {\n\(view(depth + 1))\n}"
            default: return "ZStack(alignment: \(pick([".center", ".topLeading"]))) {\n\(content)\n}" + box() + extra()
            }
        }
    }

    func testRandomPicturesLayOutLikeAFreshRuntime() throws {
        let sizes = ["small": CGSize(width: 12, height: 8), "large": CGSize(width: 500, height: 320), "wide": CGSize(width: 240, height: 33.5)]
        for seed in 0..<250 {
            var generator = Generator(state: 0x7a11_51ed_270b_0000 &+ UInt64(seed) &* 0x9e37_79b9_7f4a_7c15)
            let source = """
            state n0 = 70
            state n1 = 120
            state b0 = true
            state b1 = false
            state b2 = true
            state p0 = "small"
            state p1 = "large"
            state s0 = "caption"
            VStack(spacing: 4, alignment: .leading) {
            \(generator.view(0))
            \(generator.view(0))
            }
            """
            let document = try LoomCompiler.compile(source)
            var state: [String: Value] = [:]
            let session = LoomLayoutSession(document: document, measurer: Album(sizes))
            for step in 0..<20 {
                let name = generator.pick(["n0", "n1", "b0", "b1", "b2", "p0", "p1", "s0"])
                switch name.first {
                case "n": state[name] = .int(generator.pick([0, 30, 70, 120, 260]))
                case "b": state[name] = .bool(generator.next(2) == 0)
                case "p": state[name] = .string(generator.pick(["small", "large", "wide", "unknown"]))
                default: state[name] = .string(generator.pick(["", "caption", "a caption long enough to need more than one line"]))
                }
                session.runtime.set(name, try XCTUnwrap(state[name]))
                let updated = frames(session.layout(in: screen))
                let fresh = frames(LoomLayoutSession(document: document, state: state, measurer: Album(sizes)).layout(in: screen))
                guard updated == fresh else {
                    XCTFail("seed \(seed), step \(step), \(name)\n\(source)")
                    break
                }
            }
        }
    }
}
