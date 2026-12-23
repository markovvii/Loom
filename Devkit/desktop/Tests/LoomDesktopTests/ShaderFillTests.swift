@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class ShaderFillTests: XCTestCase {
    private struct Stage {
        private let session: LoomLayoutSession
        private let painter: Painter

        init(_ source: String, media: URL? = nil) throws {
            let images = try Images(icons: nil, media: media), type = Typesetter(palette: try Palette(file: nil, name: "Day"), images: images)
            session = LoomLayoutSession(document: try LoomCompiler.compile(source), measurer: type)
            painter = Painter(type: type, images: images, document: session.runtime.document)
        }

        func set(_ slot: String, _ value: Value) { session.runtime.set(slot, value) }

        func reduceMotion() { painter.reducesMotion = true }

        func nextFrame(at time: Double, media: Double = 0) -> Double? {
            let size = CGSize(width: 200, height: 200)
            painter.time = time
            painter.media = media
            return painter.paint(session.layout(in: size), size: size, background: .clear)
        }

        func seconds(_ id: String) throws -> Double {
            let root = try XCTUnwrap(session.runtime.root)
            var found = root.style.id == id ? root : nil
            root.forEachDescendant { if $0.style.id == id { found = $0 } }
            return ShaderTime.of(try XCTUnwrap(found)).seconds
        }
    }

    private func shot(_ body: String) throws -> Data {
        let screen = try Screen(document: LoomCompiler.compile(body), title: "", size: CGSize(width: 100, height: 100), state: [:])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(try Desktop.run(screen, Options(["shader.loom", "--shot", file.path])))
        return try Data(contentsOf: file)
    }

    private func reach(_ points: [CGPoint], _ side: Double) -> [Double] { points.map { hypot(Double($0.x) - side / 2, Double($0.y) - side / 2) } }

    private func blob(_ list: [Value]) throws -> ShaderBlob { ShaderBlob(ShaderArguments(list, try Palette(file: nil, name: "Day"))) }

    func testOnlyBuiltInMetalViewsAreFills() {
        func fill(_ fields: [String: Value]) -> ShaderFill? { ShaderFill(.record(LoomRecord(fields))) }
        XCTAssertEqual(fill(["value": .string("blob"), "fill": .bool(true)]), .blob)
        XCTAssertEqual(fill(["value": .string("aurora"), "fill": .bool(true)]), .aurora)
        XCTAssertNil(fill(["value": .string("blob")]))
        XCTAssertNil(fill(["value": .string("glowPulse"), "fill": .bool(true)]))
        XCTAssertNil(fill(["value": .string("blob"), "fill": .bool(true), "instances": .list([])]))
        XCTAssertNil(ShaderFill(.null))
    }

    func testOnlyAMovingGridAsksForFrames() throws {
        for (name, moves) in [("gradient", false), ("aurora", true), ("meshGradient", true)] {
            func view(_ animated: Bool) throws -> Stage {
                try Stage("MetalView(\"\(name)\", \"red\", \"blue\", animated: \(animated)).frame(width: 60, height: 60)")
            }
            XCTAssertNil(try view(false).nextFrame(at: 0), name)
            XCTAssertEqual(try view(true).nextFrame(at: 0) != nil, moves, name)
        }
    }

    func testAnimatedFillsStandStillWhenMotionIsReduced() throws {
        for name in ["aurora", "meshGradient", "blob"] {
            let stage = try Stage("MetalView(\"\(name)\", animated: true).frame(width: 60, height: 60).id(\"fill\")")
            XCTAssertNotNil(stage.nextFrame(at: 0), name)
            XCTAssertNotNil(stage.nextFrame(at: 0.5), name)
            stage.reduceMotion()
            XCTAssertNil(stage.nextFrame(at: 2), name)
            XCTAssertEqual(try stage.seconds("fill"), 0.5, accuracy: 1e-9, name)
        }
    }

    func testArgumentsArePackedLikeUniforms() throws {
        let palette = try Palette(file: nil, name: "Day"), accent = try XCTUnwrap(palette.colors["accent"])
        let packed = ShaderArguments([.double(0.5), .list([.int(1), .int(2)]), .string("accent"), .string("#FF000080"), .double(.nan), .double(1e300)], palette).values
        XCTAssertEqual(packed[0], [0.5, 0, 0, 0])
        XCTAssertEqual(packed[1], [1, 2, 0, 0])
        XCTAssertEqual(packed[2], [Float(accent.r), Float(accent.g), Float(accent.b), 1])
        XCTAssertEqual(packed[3], [1, 0, 0, Float(128.0 / 255)])
        XCTAssertEqual(packed[4], .zero)
        XCTAssertEqual(packed[5], [1e6, 0, 0, 0])
        XCTAssertEqual(ShaderArguments(Array(repeating: .int(1), count: 20), palette).values.count, 8)
    }

    func testOnlyAnAnimatedFillAsksForFrames() throws {
        let stage = try Stage("""
        state moving = true
        MetalView("blob", "red", [7], animated: moving).frame(width: 60, height: 60).id("fill")
        """)
        XCTAssertNotNil(stage.nextFrame(at: 5))
        XCTAssertEqual(try stage.seconds("fill"), 0)
        XCTAssertNotNil(stage.nextFrame(at: 5.5))
        XCTAssertEqual(try stage.seconds("fill"), 0.5, accuracy: 1e-9)
        stage.set("moving", .bool(false))
        XCTAssertNil(stage.nextFrame(at: 9))
        XCTAssertEqual(try stage.seconds("fill"), 0.5, accuracy: 1e-9)
        stage.set("moving", .bool(true))
        XCTAssertNotNil(stage.nextFrame(at: 20))
        XCTAssertNotNil(stage.nextFrame(at: 20.25))
        XCTAssertEqual(try stage.seconds("fill"), 0.75, accuracy: 1e-9)
    }

    func testShaderFillClockFreezesAndResumesAtItsCurrentPhase() throws {
        let stage = try Stage("""
        state moving = true
        state speed = 0.0
        MetalView("blob", "red", [7], animated: moving, clock: ["speed": speed])
            .frame(width: 60, height: 60).id("fill")
        """)

        func frame(_ time: Double, _ phase: Double, moving: Bool, line: UInt = #line) throws {
            XCTAssertEqual(stage.nextFrame(at: time) != nil, moving, line: line)
            XCTAssertEqual(try stage.seconds("fill"), phase, accuracy: 1e-9, line: line)
        }

        try frame(10, 0, moving: false)
        try frame(12, 0, moving: false)
        stage.set("speed", .double(2))
        try frame(20, 0, moving: true)
        try frame(20.0625, 0.125, moving: true)
        stage.set("speed", .double(0.5))
        try frame(20.125, 0.25, moving: true)
        try frame(20.1875, 0.28125, moving: true)
        stage.set("moving", .bool(false))
        try frame(21, 0.28125, moving: false)
        stage.set("moving", .bool(true))
        try frame(30, 0.28125, moving: true)
        try frame(30.0625, 0.3125, moving: true)
        stage.set("speed", .double(0))
        try frame(30.125, 0.34375, moving: false)
        try frame(40, 0.34375, moving: false)
    }

    func testShaderFillAnchorsToMediaTime() throws {
        let stage = try Stage("""
        MetalView("blob", animated: true, clock: ["since": 100, "from": 3, "speed": 0])
            .frame(width: 60, height: 60).id("fill")
        """)
        XCTAssertNotNil(stage.nextFrame(at: 1, media: 99))
        XCTAssertEqual(try stage.seconds("fill"), 3, accuracy: 1e-9)
        XCTAssertNotNil(stage.nextFrame(at: 2, media: 101.5))
        XCTAssertEqual(try stage.seconds("fill"), 4.5, accuracy: 1e-9)
    }

    func testAShaderWithoutADrawingStaysIdle() throws {
        XCTAssertNil(try Stage("MetalView(\"packaged\", animated: true).frame(width: 60, height: 60)").nextFrame(at: 0))
    }

    func testAFillNobodySeesAsksForNoFrames() throws {
        func frame(_ modifiers: String) throws -> Double? {
            try Stage("ZStack { MetalView(\"blob\", \"red\", [7], animated: true).frame(width: 60, height: 60)\(modifiers) }.frame(width: 200, height: 200)").nextFrame(at: 0)
        }
        XCTAssertNotNil(try frame(""))
        XCTAssertNotNil(try frame(".offset(x: 120)"))
        XCTAssertNil(try frame(".offset(x: 135)"))
        XCTAssertNil(try frame(".scale(0)"))
    }

    func testAFillBehindAnImageMaskMoves() throws {
        let media = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try "{\"star\": \"star.png\"}".write(to: media, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: media) }
        for background in ["", ".background(\"red\")"] {
            let source = "MetalView(\"blob\", \"red\", [7], animated: true).frame(width: 60, height: 60)\(background)"
            XCTAssertNotNil(try Stage(source, media: media).nextFrame(at: 0))
            XCTAssertNotNil(try Stage(source + ".mask(image: \"star\")", media: media).nextFrame(at: 0))
        }
    }

    func testABlobIsDrawnInPlaceOfAGradient() throws {
        let source = "MetalView(\"blob\", \"red\", [7]).frame(width: 100, height: 100)", blob = try shot(source)
        XCTAssertNotEqual(blob, try shot("Rect().frame(width: 100, height: 100)"))
        XCTAssertEqual(blob, try shot(source + ".gradient(colors: [\"blue\", \"blue\"])"))
    }

    func testABlobStaysInsideRoundedCorners() throws {
        let source = "MetalView(\"blob\", \"red\", [7, 12, 0.7, 0.05]).frame(width: 100, height: 100)"
        XCTAssertNotEqual(try shot(source), try shot(source + ".cornerRadius(50)"))
        let blob = try blob([.null, .list([.int(7), .int(12), .double(0.7), .double(0.05)]), .list([.int(1)])]), size = CGSize(width: 100, height: 100)
        for length in reach(try XCTUnwrap(blob.outlines(in: size, Radii(50), at: 0).first), 100) { XCTAssertEqual(length, 50, accuracy: 1e-6) }
        for (corner, right, down) in [(\.tl, false, false), (\.tr, true, false), (\.br, true, true), (\.bl, false, true)] as [(WritableKeyPath<Radii, Double>, Bool, Bool)] {
            var radii = Radii()
            radii[keyPath: corner] = 20
            let points = try XCTUnwrap(blob.outlines(in: size, radii, at: 0).first).map { (x: right ? Double($0.x) : 100 - Double($0.x), y: down ? Double($0.y) : 100 - Double($0.y)) }
            let cut = points.filter { $0.x > 80 && $0.y > 80 }
            XCTAssertGreaterThan(cut.count, 8)
            for point in cut { XCTAssertEqual(hypot(point.x - 80, point.y - 80), 20, accuracy: 1e-6) }
            XCTAssertLessThan(try XCTUnwrap(points.filter { $0.x < 50 && $0.y < 50 }.map { $0.x + $0.y }.min()), 5)
        }
    }

    func testAWaveOutsideTheFirstLayerIsCovered() throws {
        let shape = Value.list([.int(0), .int(12), .double(0.25), .double(0.8)]), size = CGSize(width: 200, height: 200)
        func outlines(_ layers: Int) throws -> [[Double]] {
            try blob([.null, shape, .list([.int(layers), .double(0.01), .int(1)])]).outlines(in: size, at: 0.35).map { reach($0, 200) }
        }
        let first = try XCTUnwrap(try outlines(1).first), both = try outlines(2)
        XCTAssertEqual(both.count, 2)
        XCTAssertGreaterThan(try XCTUnwrap(zip(both[0], first).map { $0 - $1 }.max()), 9)
        XCTAssertTrue(zip(both[0], first).allSatisfy { $0 >= $1 - 1e-6 })
        XCTAssertTrue(zip(both[0], both[1]).allSatisfy { $0 >= $1 })
    }

    func testANegativeRadiusCoversNothing() throws {
        let blob = try blob([.null, .list([.int(0), .int(3), .double(0.01), .int(2)]), .list([.int(1)])]), size = CGSize(width: 200, height: 200)
        XCTAssertTrue(blob.outlines(in: size, at: 0.8).isEmpty)
        XCTAssertEqual(try XCTUnwrap(blob.outlines(in: size, at: 0.7).first).filter { $0 == CGPoint(x: 100, y: 100) }.isEmpty, false)
    }

    func testABlobPassesThroughItsKnots() throws {
        let points = try blob([.null, .list([.int(7), .int(3), .double(0.4), .double(1e-9)])]).outlines(in: CGSize(width: 200, height: 100), at: 0)[0]
        XCTAssertEqual(points.count % 3, 0)
        for knot in 0..<3 {
            let point = points[points.count / 3 * knot], angle = 2 * Double.pi * Double(knot) / 3
            XCTAssertEqual(Double(point.x), 100 + 80 * cos(angle), accuracy: 0.001)
            XCTAssertEqual(Double(point.y), 50 - 40 * sin(angle), accuracy: 0.001)
        }
    }

    func testABlobWavesWithinItsReach() throws {
        let blob = try blob([.null, .list([.int(7)])]), size = CGSize(width: 100, height: 100)
        let radii = reach(blob.outlines(in: size, at: 1.3)[0], 100)
        XCTAssertGreaterThan(try XCTUnwrap(radii.max()) - (try XCTUnwrap(radii.min())), 0.1)
        XCTAssertTrue(radii.allSatisfy { abs($0 - 45) < 1.5 })
        XCTAssertEqual(blob.outlines(in: size, at: 1.3), blob.outlines(in: size, at: 1.3))
        XCTAssertNotEqual(blob.outlines(in: size, at: 1.3), blob.outlines(in: size, at: 2.6))
    }

    func testBlobLayersAddUpToTheShadersCoverage() throws {
        let blob = try blob([.string("#FF000080"), .null, .list([.int(3), .double(0.1), .double(0.5)])])
        let whole = 0.8 * 128.0 / 255
        var shown = 0.0, uncovered = 1.0
        for layer in 0..<blob.layers {
            shown += blob.opacity(layer, 0.8) * (1 - shown)
            uncovered /= 2
            XCTAssertEqual(shown, whole * (1 - uncovered), accuracy: 1e-6)
        }
    }

    func testBlobLimits() throws {
        let hostile = try blob([.null, .list([.double(1e300), .double(1e9), .double(1e300), .double(1e300)]), .list([.double(1e9), .double(0.4), .double(1e9)])])
        XCTAssertEqual(hostile.layers, 4)
        XCTAssertEqual(hostile.outlines(in: CGSize(width: 1e9, height: 1e9), Radii(50), at: 0).map(\.count), [512, 512, 512])
        XCTAssertTrue(hostile.outlines(in: CGSize(width: 100, height: 100), at: .infinity).isEmpty)
        XCTAssertEqual(hostile.opacity(1, 1), 0)
        XCTAssertEqual(try blob([.null, .list([.int(0), .int(-5)])]).outlines(in: .zero, at: 0)[0].count, 48)
    }

    private func render(_ source: String, width: Int, height: Int) throws -> TestPNG.Picture {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appendingPathComponent("shader.loom"), picture = folder.appendingPathComponent("shader.png")
        try Data(source.utf8).write(to: page)
        let options = try Options([page.path, "--size", "\(width)x\(height)", "--scale", "1", "--wait", "0", "--shot", picture.path])
        XCTAssertTrue(try Desktop.run(Screen(options), options))
        return try XCTUnwrap(TestPNG.decode(try Data(contentsOf: picture)))
    }

    func testGradientRotatesAndMirrorsWithItsView() throws {
        let rotated = try render("""
        ZStack {
            MetalView("gradient", "#ff3b30", "#007aff", 90).frame(width: 100, height: 100).rotation(45)
        }.frame(width: 150, height: 150).background("#FFFFFF")
        """, width: 150, height: 150)
        let outer = rotated.rgb(20, 20), topTip = rotated.rgb(75, 15)
        XCTAssertEqual(outer.r, 255)
        XCTAssertEqual(outer.g, 255)
        XCTAssertEqual(outer.b, 255)
        XCTAssertGreaterThan(topTip.r, 180)
        XCTAssertLessThan(topTip.g, 120)

        let mirrored = try render("""
        ZStack {
            MetalView("gradient", "#ff3b30", "#007aff", 90).frame(width: 130, height: 90).cornerRadius(topLeading: 40).scaleX(-1)
        }.frame(width: 150, height: 150).background("#FFFFFF")
        """, width: 150, height: 150)
        let left = mirrored.rgb(20, 75), right = mirrored.rgb(130, 75), topRight = mirrored.rgb(135, 35)
        XCTAssertGreaterThan(left.b, left.r + 100)
        XCTAssertGreaterThan(right.r, right.b + 100)
        XCTAssertEqual(topRight.r, 255)
        XCTAssertEqual(topRight.g, 255)
        XCTAssertEqual(topRight.b, 255)
    }

    func testShaderFillsClipToARoundedParent() throws {
        let reference = try render("""
        ZStack {
            ZStack {
                Rect().fill("#000000").frame(width: 150, height: 90)
            }.frame(width: 150, height: 110).background("#d8dce3").cornerRadius(40).clip()
        }.frame(width: 200, height: 200).background("#FFFFFF")
        """, width: 200, height: 200)
        for fill in [
            ##"MetalView("gradient", "#ff3b30", "#007aff", 90).frame(width: 150, height: 90).cornerRadius(10)"##,
            ##"MetalView("aurora").frame(width: 150, height: 90).cornerRadius(10)"##,
            ##"MetalView("meshGradient").frame(width: 150, height: 90).cornerRadius(10)"##,
        ] {
            let rendered = try render("""
            ZStack {
                ZStack {
                    \(fill)
                }.frame(width: 150, height: 110).background("#d8dce3").cornerRadius(40).clip()
            }.frame(width: 200, height: 200).background("#FFFFFF")
            """, width: 200, height: 200)
            var leaked = 0
            for y in 0..<200 {
                for x in 0..<200 {
                    let ref = reference.rgb(x, y), got = rendered.rgb(x, y)
                    if ref == (255, 255, 255), got != (255, 255, 255) { leaked += 1 }
                }
            }
            XCTAssertEqual(leaked, 0, fill)
            XCTAssertFalse(rendered.rgb(40, 58) == (216, 220, 227), fill)
        }
    }
}
