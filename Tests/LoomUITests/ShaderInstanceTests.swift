import AppKit
import Metal
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomDesktop) @testable import LoomUI

final class ShaderInstanceTests: XCTestCase {
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int, scale: Int = 1) -> [UInt8] {
        let start = (y * image.width + x) * scale * 4
        return Array(bytes(image)[start ..< start + 4])
    }

    static let placed = ##"""
    shader dots """
    LOOM_INSTANCE(dots) {
        float2 d = instance.uv - 0.5;
        return dot(d, d) < 0.25 ? half4(half3(instance.args.rgb), 1) * half(instance.opacity) : half4(0);
    }
    """
    shader dotsPlace """
    LOOM_PLACE(dotsPlace) {
        float i = instance.index;
        float x = 4.0 + i * 8.0 + u.args[0].x;
        float4 look = i < 1.0 ? float4(1, 0, 0, 1) : float4(0, 0, 1, 1);
        return float4x4(float4(x, 4, 4, 0), look, float4(0), float4(i < 2.0 ? 1.0 : 0.0, 0, 0, 0));
    }
    """
    state shift = 0
    MetalView("dots", shift, instances: 3, place: "dotsPlace").frame(width: 24, height: 8).id("target")
    """##

    @MainActor func testPlacedInstancesAreComputedOnTheGPUFromTheirIndex() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let document = try LoomCompiler.compile(Self.placed, trust: .untrusted)
        let view = openPage(document: document, frame: CGRect(x: 0, y: 0, width: 24, height: 8), trust: .untrusted)
        let window = makeWindow(view)
        defer { window.close() }
        view.updateNow()
        var tries = 0
        while view.mountedLayer("target")?.shader == nil, tries < 100 {
            settle()
            view.updateNow()
            tries += 1
        }
        let state = try XCTUnwrap(view.mountedLayer("target")?.shader), scale = Int(view.renderer.scale)
        XCTAssertEqual(state.instances, [])
        XCTAssertEqual(state.place, "dotsPlace")
        var picture = try state.picture()
        XCTAssertEqual(pixel(picture, 4, 4, scale: scale), [255, 0, 0, 255])
        XCTAssertEqual(pixel(picture, 12, 4, scale: scale), [0, 0, 255, 255])
        XCTAssertEqual(pixel(picture, 20, 4, scale: scale), [0, 0, 0, 0], "an instance placed with no opacity is not drawn")
        XCTAssertEqual(pixel(picture, 8, 4, scale: scale), [0, 0, 0, 0])
        set(view, "shift", .int(2))
        settle()
        picture = try state.picture()
        XCTAssertEqual(pixel(picture, 3, 4, scale: scale), [0, 0, 0, 0])
        XCTAssertEqual(pixel(picture, 6, 4, scale: scale), [255, 0, 0, 255])
        XCTAssertEqual(pixel(picture, 14, 4, scale: scale), [0, 0, 255, 255])
    }

    @MainActor func testPlacedInstancesDrawWithATexture() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let source = Self.placed.replacingOccurrences(of: #"place: "dotsPlace")"#, with: #"place: "dotsPlace", textures: [["glyphs": "8", "size": 28]])"#)
        var document = try LoomCompiler.compile(source, trust: .app)
        try LoomShaderBuild.embedLibrary(&document, file: "placed.loom")
        let state = try ShadedPage(document, width: 24, height: 8).state
        XCTAssertNotNil(state.inputs?.bindings.first ?? nil)
        XCTAssertEqual(pixel(try state.picture(), 4, 4), [255, 0, 0, 255])
    }

    @MainActor func testEveryOneOfManyInstancesIsDrawn() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let state = try ShadedPage(##"MetalView("quad", "#FF0000", instances: map(range(100), i => ["x": i * 2 + 0.5, "y": 0.5, "width": 1, "height": 1]))"##, width: 200, height: 1).state
        let picture = try state.picture()
        for x in 0 ..< 200 { XCTAssertEqual(pixel(picture, x, 0)[3], x % 2 == 0 ? 255 : 0, "\(x)") }
    }

    @MainActor func testInstancesDrawInOneCallAndUpdateWithoutLayout() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let document = try LoomCompiler.compile(##"""
        state x = 4
        state spin = 0
        MetalView("quad", "#FF0000", instances: [
            ["x": x, "y": 4, "width": 4, "height": 4],
            ["x": 12, "y": 4, "width": 4, "height": 4, "opacity": 0.5],
            ["x": 8, "y": 12, "width": 6, "height": 2, "rotation": spin]
        ]).frame(width: 16, height: 16).id("target")
        """##, trust: .user)
        let page = try ShadedPage(document, width: 16, height: 16), state = page.state
        XCTAssertEqual(state.instances, [])
        XCTAssertGreaterThan(state.draws, 0)
        var p = try state.picture()
        XCTAssertEqual(pixel(p, 4, 4), [255, 0, 0, 255])
        XCTAssertEqual(pixel(p, 7, 4), [0, 0, 0, 0])
        let half = pixel(p, 12, 4)
        XCTAssertEqual(Int(half[0]), 128, accuracy: 1)
        XCTAssertEqual(Int(half[3]), 128, accuracy: 1)
        XCTAssertEqual(pixel(p, 6, 12), [255, 0, 0, 255])
        XCTAssertEqual(pixel(p, 8, 9), [0, 0, 0, 0])
        let measures = page.host.layoutEngine.measureCount
        let draws = state.draws, first = state.list
        page.host.runtime.set("x", .int(8))
        page.host.runtime.set("spin", .int(90))
        page.host.updateNow()
        XCTAssertEqual(page.host.layoutEngine.measureCount, measures)
        XCTAssertGreaterThan(state.draws, draws)
        let list = state.list
        XCTAssertNotEqual(list, first, "changed instances are packed again")
        state.tick()
        XCTAssertTrue(state.list === list, "a redraw with the same instances reuses their list")
        p = try state.picture()
        XCTAssertEqual(pixel(p, 4, 4), [0, 0, 0, 0])
        XCTAssertEqual(pixel(p, 8, 4), [255, 0, 0, 255])
        XCTAssertEqual(pixel(p, 8, 9), [255, 0, 0, 255])
        XCTAssertEqual(pixel(p, 5, 12), [0, 0, 0, 0])
    }

    @MainActor func testGridCellsSampleTheirOwnRegion() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("atlas", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let ctx = try XCTUnwrap(LoomShaderState.context(2, 1))
        ctx.setFillColor(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        ctx.setFillColor(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        let image = try XCTUnwrap(ctx.makeImage())
        var theme = LoomTheme.light
        theme.images = { $0 == "pair" ? image : nil }
        let document = try LoomCompiler.compile(#"""
        MetalView("atlas", instances: [["x": 2, "y": 2, "width": 4, "height": 4, "cell": 1], ["x": 6, "y": 2, "width": 4, "height": 4]],
            textures: [["asset": "pair", "grid": [2, 1], "filter": "nearest"]]).frame(width: 8, height: 4).id("target")
        """#, trust: .app)
        let view = LoomView(document: document, theme: theme, frame: CGRect(x: 0, y: 0, width: 8, height: 4), trust: .app, rendersInitially: false)
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: view, framesPerSecond: 60))
        clock.advance()
        let state = try XCTUnwrap(view.mountedLayer("target")?.shader)
        XCTAssertNotNil(state.inputs?.bindings.first ?? nil)
        XCTAssertEqual(state.instances, [])
        let picture = try state.picture(), scale = picture.width / 8
        XCTAssertEqual(pixel(picture, 1, 1, scale: scale), [0, 0, 255, 255])
        XCTAssertEqual(pixel(picture, 6, 1, scale: scale), [255, 0, 0, 255])
        XCTAssertNil(LoomShaderTextureSpec(.record(["asset": .string("pair"), "grid": .list([.int(0), .int(1)])])))
    }

    #if DEBUG || LOOM_TEST_CLOCK
    @MainActor func testInstancesAnimateOnTheViewClock() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let document = try LoomCompiler.compile(#"""
        state x = 0
        MetalView("quad", instances: [["key": "a", "x": x, "y": 4, "width": 2, "height": 2]]).frame(width: 64, height: 8).animation(duration: 1, curve: "linear").id("target")
        """#, trust: .user)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 64, height: 8), trust: .user, rendersInitially: false)
        let window = makeWindow(frame: view.frame)
        view.adoptBacking(of: window)
        window.contentView = view
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: view, framesPerSecond: 60))
        clock.advance()
        settle()
        let state = try XCTUnwrap(view.mountedLayer("target")?.shader)
        XCTAssertGreaterThan(state.draws, 0)
        view.runtime.set("x", .int(60))
        func centre() throws -> Double {
            let picture = try state.picture(), row = bytes(picture)[(4 * picture.width / 64 * picture.width * 4)...].prefix(picture.width * 4)
            let ink = (0 ..< picture.width).filter { row[row.startIndex + $0 * 4 + 3] > 127 }
            return Double(try XCTUnwrap(ink.first) + XCTUnwrap(ink.last) + 1) / 2 * 64 / Double(picture.width)
        }
        for _ in 0..<30 { clock.advance() }
        XCTAssertEqual(try centre(), 30, accuracy: 2.5)
        for _ in 0..<40 { clock.advance() }
        XCTAssertEqual(try centre(), 60)
    }
    #endif
}
