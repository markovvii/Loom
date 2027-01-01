import AppKit
import Metal
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class ShaderTextureTests: XCTestCase {
    func testAdmissionAndTrust() throws {
        let source = #"MetalView("gradient", textures: [["noise": 7, "width": 4, "height": 4]])"#
        for trust in [LoomTrust.untrusted, .user] {
            XCTAssertThrowsError(try LoomCompiler.compile(source, trust: trust))
        }
        let view = try loomView(source, width: 8, height: 8, trust: .user)
        XCTAssertNil((view.runtime.root.renderObject as? LoomLayer)?.shader)
        XCTAssertThrowsError(try LoomCompiler.compile(#"MetalView("gradient", textures: [[:], [:], [:]])"#, trust: .app))
        for n in [0.0, -1, 2049, .infinity, .nan, 12.5] {
            let value = Value.record(["noise": .int(5), "width": .double(n), "height": .int(10)])
            XCTAssertNil(LoomShaderTextureSpec(value))
        }
        XCTAssertNil(LoomShaderTextureSpec(.record(["asset": .string("a"), "element": .string("b")])))
        XCTAssertEqual(LoomShaderTextureSpec(.record(["asset": .string("a"), "filter": .string("trilinear")]))?.mipmapped, true)
        XCTAssertEqual(LoomShaderTextureSpec(.record(["asset": .string("a")]))?.mipmapped, false)
        XCTAssertEqual(LoomShaderTextureSpec(.record(["element": .string("a"), "filter": .string("trilinear")]))?.mipmapped, true)
        XCTAssertNil(LoomShaderTextureSpec(.record(["noise": .int(1), "width": .int(4), "height": .int(4), "filter": .string("trilinear")])))
        XCTAssertNil(LoomShaderTextureSpec(.record(["noise": .int(1), "width": .int(2), "height": .int(2), "filter": .string("trilinear")])))
        XCTAssertFalse(LoomShaderTextureSpec.valid(2048, 2048))
        XCTAssertTrue(LoomShaderTextureSpec.valid(2048, 512))
        var reservations = [LoomTextureReservation]()
        let room = (32 << 20) - LoomTextureReservation.allocated
        for _ in 0..<room / (4 << 20) { reservations.append(try XCTUnwrap(LoomTextureReservation(width: 1024, height: 1024))) }
        XCTAssertGreaterThanOrEqual(reservations.count, 7)
        let rest = ((32 << 20) - LoomTextureReservation.allocated) / 4096
        if rest > 0 { reservations.append(try XCTUnwrap(LoomTextureReservation(width: 1024, height: rest))) }
        XCTAssertNil(LoomTextureReservation(width: 1024, height: 1))
        reservations.removeFirst()
        XCTAssertNotNil(LoomTextureReservation(width: 1024, height: 1024))
        XCTAssertNil(LoomTextureReservation(width: 1024, height: 1024, mipmapped: true), "mip levels count a third more")
    }

    #if DEBUG || LOOM_TEST_CLOCK
    @MainActor func testGeneratedTexturesKeepTheirPixelsAcrossRefreshes() throws {
        guard LoomShaders.shared.device != nil else { throw XCTSkip("Metal device required") }
        let document = try LoomCompiler.compile("Rect()", trust: .app)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 8, height: 8), trust: .app, rendersInitially: false)
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: view, framesPerSecond: 60))
        let values: [Float] = [0, -0.0, -2, 0.5, .leastNormalMagnitude, .greatestFiniteMagnitude]
        let specs = try XCTUnwrap(LoomShaderTextureSpec.list(.list([
            .record(["values": .list(values.map { .double(Double($0)) }), "width": .int(3), "height": .int(2)]),
            .record(["noise": .int(7), "width": .int(4), "height": .int(2)])
        ])))
        let owner = LoomLayer(), shader = owner.beginShading()
        defer { withExtendedLifetime(view) { owner.endShading() } }
        shader.shaderHost = view.renderer
        shader.useManualTime(try XCTUnwrap(view.frameClock))
        let inputs = LoomShaderTextures(specs, state: shader)
        shader.inputs = inputs
        inputs.refresh()
        let numbers = try XCTUnwrap(inputs.binding(0)?.texture)
        let noise = try XCTUnwrap(inputs.binding(1)?.texture)
        XCTAssertEqual(numbers.pixelFormat, .r32Float)
        XCTAssertEqual(noise.pixelFormat, .r8Unorm)
        var samples = [Float](repeating: 0, count: values.count)
        numbers.getBytes(&samples, bytesPerRow: 12, from: MTLRegionMake2D(0, 0, 3, 2), mipmapLevel: 0)
        XCTAssertEqual(samples.map(\.bitPattern), values.map(\.bitPattern))
        var bytes = [UInt8](repeating: 0, count: 8)
        noise.getBytes(&bytes, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 4, 2), mipmapLevel: 0)
        XCTAssertEqual(bytes, [61, 233, 156, 237, 12, 219, 92, 13])
        clock.advance()
        inputs.refresh()
        XCTAssertTrue(inputs.binding(0)?.texture === numbers)
        XCTAssertTrue(inputs.binding(1)?.texture === noise)
    }

    @MainActor func testIndependentSamplersLiveSubtreeAndRebinding() throws {
        guard LoomShaders.isAvailable else { throw XCTSkip("Metal device and LoomUI shader library required") }
        var document = try LoomCompiler.compile(#"""
        shader mixInputs """
        LOOM_FILL(mixInputs) {
            float2 uv = position / u.size;
            return half4(inputs.sample0(float2(uv.x + 1, 0.5)).r, inputs.sample1(uv).r, inputs.sample1(uv).b, 1);
        }
        """
        state generated = false
        state swapped = false
        HStack {
            VStack(spacing: 0) {
                Rect().fill(swapped ? "#0000FF" : "#FF0000").frame(width: 4, height: 2)
                Rect().fill("#0000FF").frame(width: 4, height: 2)
            }.frame(width: 4, height: 4).id("source")
            MetalView("mixInputs", textures: [
                generated ? ["noise": 7, "width": 2, "height": 1, "filter": "nearest", "wrap": "repeat"] : ["asset": "ramp", "filter": "nearest", "wrap": "repeat"],
                ["element": "source", "filter": "linear", "wrap": "clamp"]
            ]).frame(width: 4, height: 4).id("target")
        }
        """#, trust: .app)
        try LoomShaderBuild.embedLibrary(&document, file: "inputs.loom")
        let ctx = try XCTUnwrap(LoomShaderState.context(2, 1))
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        let ramp = try XCTUnwrap(ctx.makeImage())
        var theme = LoomTheme.light
        theme.images = { $0 == "ramp" ? ramp : nil }
        let view = LoomView(document: document, theme: theme, frame: CGRect(x: 0, y: 0, width: 8, height: 4), trust: .app, rendersInitially: false)
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: view, framesPerSecond: 60))
        let shader = try XCTUnwrap(view.mountedLayer("target")?.shader)
        let inputs = try XCTUnwrap(shader.inputs)
        func pixels() throws -> [[UInt8]] {
            let picture = try shader.picture(), scale = picture.width / 4, all = bytes(picture)
            return [(0, 0), (3, 0), (0, 3)].map { x, y in Array(all[(y * picture.width + x) * scale * 4 ..< (y * picture.width + x) * scale * 4 + 4]) }
        }
        XCTAssertEqual(inputs.bindings.compactMap { $0 }.count, 2)
        XCTAssertEqual(try pixels(), [[0, 255, 0, 255], [255, 255, 0, 255], [0, 0, 255, 255]])
        let originalTexture = inputs.bindings[1]
        clock.advance()
        XCTAssertTrue(inputs.bindings[1] === originalTexture)
        view.runtime.set("swapped", .bool(true))
        clock.advance()
        XCTAssertEqual(try pixels()[0], [0, 0, 255, 255])
        view.runtime.set("generated", .bool(true))
        clock.advance()
        let noise = try pixels()
        XCTAssertEqual(noise[0][0], 61)
        XCTAssertEqual(noise[1][0], 233)
        view.runtime.set("generated", .bool(false))
        clock.advance()
        view.runtime.set("generated", .bool(true))
        clock.advance()
        XCTAssertEqual(try pixels(), noise)
    }

    @MainActor func testTrilinearAssetIsMipmappedSharedAndReadyOnMount() throws {
        guard LoomShaders.isAvailable else { throw XCTSkip("Metal device and LoomUI shader library required") }
        var document = try LoomCompiler.compile(#"""
        shader readLevel """
        LOOM_FILL(readLevel) {
            float2 uv = position / u.size;
            return inputs.sample0(uv, loom_arg(u, 0, 0));
        }
        """
        state level = 3
        state first = true
        state second = false
        HStack {
            if first {
                MetalView("readLevel", [level], textures: [["asset": "checker", "filter": "trilinear"]]).frame(width: 4, height: 4).id("first")
            }
            if second {
                MetalView("readLevel", [level], textures: [["asset": "checker", "filter": "trilinear"]]).frame(width: 4, height: 4).id("second")
            }
        }
        """#, trust: .app)
        try LoomShaderBuild.embedLibrary(&document, file: "trilinear.loom")
        let ctx = try XCTUnwrap(LoomShaderState.context(8, 8))
        for y in 0..<8 {
            for x in 0..<8 where (x + y) % 2 == 0 {
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        let checker = try XCTUnwrap(ctx.makeImage())
        var theme = LoomTheme.light
        theme.images = { $0 == "checker" ? checker : nil }
        let view = LoomView(document: document, theme: theme, frame: CGRect(x: 0, y: 0, width: 8, height: 4), trust: .app, rendersInitially: false)
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: view, framesPerSecond: 60))
        func binding(_ id: String) -> LoomShaderTexture? {
            view.mountedLayer(id)?.shader?.inputs?.bindings.first ?? nil
        }
        weak var held: LoomShaderTexture?
        do {
            let shader = try XCTUnwrap(view.mountedLayer("first")?.shader)
            let texture = try XCTUnwrap(binding("first"))
            XCTAssertEqual(texture.texture.mipmapLevelCount, 4)
            let pixels = bytes(try shader.picture())
            XCTAssertEqual(Set(pixels.enumerated().filter { $0.offset % 4 != 3 }.map(\.element)).count, 1)
            XCTAssertTrue((126...129).contains(pixels[0]))
            view.runtime.set("second", .bool(true))
            clock.advance()
            XCTAssertTrue(binding("second") === texture)
            held = texture
        }
        view.runtime.set("first", .bool(false))
        view.runtime.set("second", .bool(false))
        clock.advance()
        XCTAssertNil(binding("first"))
        XCTAssertNotNil(held)
        XCTAssertTrue(held?.source === checker, "a kept texture holds its image, so a new image cannot reuse its identity")
        view.runtime.set("first", .bool(true))
        clock.advance()
        XCTAssertTrue(binding("first") === held)
    }
    #endif
}
