@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class ShaderInstanceTests: XCTestCase {
    private let blank = ##"Rect().frame(width: 96, height: 96).fill("#FFFFFF")"##

    private func shot(_ body: String, scale: Int = 1, state: [String: Value] = [:], changes: [LoomTrust] = []) throws -> Data {
        let screen = try Screen(document: LoomCompiler.compile(body), title: "", size: CGSize(width: 96, height: 96), state: state)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        let pause = Desktop.pause, ahead = Desktop.ahead
        defer { Desktop.pause = pause; Desktop.ahead = ahead }
        var pending = changes.makeIterator()
        Desktop.pause = { _ in
            if let trust = pending.next() { screen.runtime.trust = trust }
        }
        let steps = changes.flatMap { _ in ["--wait", "0"] }
        XCTAssertTrue(try Desktop.run(screen, Options(["instances.loom", "--scale", "\(scale)", "--shot", file.path] + steps)))
        XCTAssertNil(pending.next())
        return try Data(contentsOf: file)
    }

    func testQuadsDrawTintedBarsAroundTheirCenters() throws {
        let bars = try shot(##"""
        MetalView("quad", "#34C759", instances: [
            ["x": 26, "y": 56, "width": 16, "height": 32],
            ["x": 48, "y": 40, "width": 16, "height": 64],
            ["x": 70, "y": 48, "width": 16, "height": 48]
        ]).frame(width: 96, height: 96).background("#FFFFFF")
        """##)
        XCTAssertNotEqual(bars, try shot(blank))
        XCTAssertEqual(bars, try shot(##"""
        ZStack(alignment: .topLeading) {
            \##(blank)
            Rect().frame(width: 16, height: 32).fill("#34C759").offset(x: 18, y: 40)
            Rect().frame(width: 16, height: 64).fill("#34C759").offset(x: 40, y: 8)
            Rect().frame(width: 16, height: 48).fill("#34C759").offset(x: 62, y: 24)
        }
        """##))
    }

    func testEmptyPassesAndTexturesLeaveAQuadAlone() throws {
        func quad(_ options: String) throws -> Data {
            try shot(##"""
            MetalView("quad", "red", instances: [["x": 48, "y": 40, "width": 16, "height": 64]]\##(options))
                .frame(width: 96, height: 96).background("#FFFFFF")
            """##)
        }
        let plain = try quad("")
        let empty = try shot(blank)
        XCTAssertNotEqual(plain, empty)
        XCTAssertEqual(try quad(", passes: [], textures: []"), plain)
        XCTAssertEqual(try quad(", passes: [[\"blur\": 2]]"), empty)
    }

    func testQuadsStayInsideAnOffsetView() throws {
        let clipped = try shot(##"""
        ZStack(alignment: .topLeading) {
            \##(blank)
            MetalView("quad", "#34C759", instances: [
                ["x": 2, "y": 38, "width": 12, "height": 16],
                ["x": 24, "y": 16, "width": 10, "height": 12, "opacity": 0]
            ]).frame(width: 40, height: 40).offset(x: 24, y: 16)
        }
        """##)
        XCTAssertEqual(clipped, try shot(##"""
        ZStack(alignment: .topLeading) {
            \##(blank)
            Rect().frame(width: 8, height: 10).fill("#34C759").offset(x: 24, y: 46)
        }
        """##))
    }

    func testWalletSymbolUsesTheTextBaselineAndTint() throws {
        let atlas = ##"""
        MetalView("atlas", "#219949", instances: [["glyph": "$", "x": 32, "y": 64]],
            textures: [["glyphs": "$", "size": 34, "weight": "bold", "design": "rounded", "features": ["cv09"]]])
            .frame(width: 96, height: 96)
        """##
        for scale in [1, 2] {
            let symbol = try shot(atlas + ##".background("#FFFFFF")"##, scale: scale)
            XCTAssertNotEqual(symbol, try shot(blank, scale: scale))
            XCTAssertEqual(symbol, try shot(##"""
            ZStack(alignment: .topLeading) {
                \##(blank)
                ZStack(alignment: .topLeading) {
                    \##(atlas).offset(x: -32, y: -32)
                }.frame(width: 32, height: 32).offset(x: 32, y: 32)
            }
            """##, scale: scale))
            XCTAssertEqual(symbol, try shot(##"""
            ZStack(alignment: .topLeading) {
                \##(blank)
                HStack(spacing: 0, alignment: .firstBaseline) {
                    Rect().frame(width: 32, height: 64).fill("#FFFFFF")
                    Text("$").font(size: 34, weight: .bold, design: .rounded, features: ["cv09"]).color("#219949")
                }
            }
            """##, scale: scale))
        }
    }

    func testAnUnchangedBatchIsAdmittedAgainWhenTrustChanges() throws {
        let bar: Value = ["x": 48, "y": 40, "width": 16, "height": 64]
        let state: [String: Value] = ["bars": .list(Array(repeating: bar, count: LoomShaderCode.maxInstances + 1))]
        let empty = try shot(blank)
        for body in [
            #"MetalView("quad", "red", instances: bars)"#,
            #"MetalView("atlas", "red", instances: [["glyph": "$", "x": 32, "y": 64]], textures: [["glyphs": "$", "size": 34]])"#,
        ] {
            let source = "state bars = []\n" + body + ##".frame(width: 96, height: 96).background("#FFFFFF")"##
            let painted = try shot(source, state: state)
            XCTAssertNotEqual(painted, empty)
            XCTAssertEqual(try shot(source, state: state, changes: [.untrusted]), empty)
            XCTAssertEqual(try shot(source, state: state, changes: [.untrusted, .app]), painted)
        }
    }

    func testUnsupportedGlyphGeometryAndSamplersAreSkipped() throws {
        let source = ##"""
        state factor = 1
        state sampler = "linear"
        MetalView("atlas", "#219949", instances: [["glyph": "$", "x": 32, "y": 64, "scale": factor]],
            textures: [["glyphs": "$", "size": 34, "filter": sampler]])
            .frame(width: 96, height: 96).background("#FFFFFF")
        """##
        let empty = try shot(blank)
        XCTAssertNotEqual(try shot(source), empty)
        XCTAssertEqual(try shot(source, state: ["factor": 2]), empty)
        XCTAssertEqual(try shot(source, state: ["sampler": "trilinear"]), empty)
    }

    private func animated(_ parameters: String, speed: Double = 1) throws -> (LoomRuntime, Painter, (Double) -> Double?) {
        let source = """
        state position = 12
        MetalView("quad", "red", instances: [["x": position, "y": 30, "width": 10, "height": 10]])
            .frame(width: 96, height: 96).animation(\(parameters)).speed(\(speed))
        """
        let images = try Images(icons: nil, media: nil)
        let type = Typesetter(palette: try Palette(file: nil, name: "Day"), images: images)
        let session = LoomLayoutSession(document: try LoomCompiler.compile(source), measurer: type)
        let painter = Painter(type: type, images: images, document: session.runtime.document)
        func frame(_ time: Double) -> Double? {
            let size = CGSize(width: 96, height: 96)
            painter.time = time
            return painter.paint(session.layout(in: size), size: size, background: .clear)
        }
        return (session.runtime, painter, frame)
    }

    func testNewPositionsAnimateUntilSettledOrMotionIsReduced() throws {
        let (runtime, painter, frame) = try animated(#"duration: 1, curve: "linear""#)
        XCTAssertNil(frame(0))
        runtime.set("position", 48)
        XCTAssertNotNil(frame(1))
        XCTAssertNotNil(frame(1.5))
        XCTAssertNil(frame(2.1))
        runtime.set("position", 80)
        XCTAssertNotNil(frame(3))
        painter.reducesMotion = true
        XCTAssertNil(frame(3.1))
    }

    func testInstancesFollowTheClockOfTheirView() throws {
        let parameters = #"duration: 1, curve: "linear""#
        let (stopped, _, still) = try animated(parameters, speed: 0)
        XCTAssertNil(still(0))
        stopped.set("position", 48)
        XCTAssertNil(still(1))
        XCTAssertNil(still(1.5))

        let (fast, _, tick) = try animated(parameters, speed: 2)
        XCTAssertNil(tick(0))
        fast.set("position", 48)
        XCTAssertNotNil(tick(1))
        XCTAssertNotNil(tick(1.25))
        XCTAssertNil(tick(1.6))
    }

    func testSpringsDoNotIntegrateTheirDelayOrKeepRedrawingForever() throws {
        for damping in [0, 40] {
            let (runtime, _, frame) = try animated("mass: 1, stiffness: 400, damping: \(damping), delay: 1")
            XCTAssertNil(frame(0))
            runtime.set("position", 48)
            XCTAssertNotNil(frame(1))
            XCTAssertNotNil(frame(2))
            XCTAssertNil(frame(4.1))
        }
    }

    func testInvalidOrOversizedBatchesDoNotDrawAPrefix() throws {
        let source = ##"""
        state bars = []
        MetalView("quad", "#34C759", instances: bars).frame(width: 96, height: 96).background("#FFFFFF")
        """##
        let bar: Value = ["x": 48, "y": 40, "width": 16, "height": 64]
        let empty = try shot(blank)
        XCTAssertNotEqual(try shot(source, state: ["bars": .list([bar])]), empty)
        XCTAssertEqual(try shot(source, state: ["bars": .list([bar, ["x": "bad"]])]), empty)
        XCTAssertEqual(try shot(source, state: ["bars": [["x": 48, "y": 48, "width": 1000000, "height": 1, "scale": 1000000]]]), empty)
        XCTAssertEqual(try shot(source, state: ["bars": .list(Array(repeating: bar, count: LoomShaderCode.maxAppInstances + 1))]), empty)
    }
}
