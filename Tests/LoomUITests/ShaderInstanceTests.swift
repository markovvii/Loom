import AppKit
import Metal
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class ShaderInstanceTests: XCTestCase {
    func testAdmission() throws {
        XCTAssertNoThrow(try LoomCompiler.compile(##"MetalView("quad", "#FF0000", instances: [["x": 4, "y": 4, "width": 2, "height": 2]]).frame(width: 8, height: 8)"##, trust: .untrusted))
        XCTAssertThrowsError(try LoomCompiler.compile(#"MetalView("gradient", instances: [["x": 1]])"#, trust: .app))
        XCTAssertThrowsError(try LoomCompiler.compile(#"MetalView("quad")"#, trust: .app))
        XCTAssertThrowsError(try LoomCompiler.compile(#"Rect().layerEffect("identity", instances: [["x": 1]])"#, trust: .app))
        XCTAssertThrowsError(try LoomCompiler.compile(#"""
        shader dot """
        LOOM_INSTANCE(dot) { return half4(half(instance.opacity)); }
        """
        MetalView("dot")
        """#, trust: .app))
        XCTAssertNoThrow(try LoomCompiler.compile(#"""
        shader dot """
        LOOM_INSTANCE(dot) { return half4(half(instance.opacity)); }
        """
        MetalView("dot", instances: [["x": 1, "width": 1, "height": 1]])
        """#, trust: .app))
        XCTAssertNoThrow(try LoomCompiler.compile(#"MetalView("appGlyph", instances: [["x": 1, "width": 1, "height": 1]])"#, trust: .app), "an app-registered instance shader is unknown to the compiler")
        XCTAssertThrowsError(try LoomCompiler.compile(#"MetalView("appGlyph", instances: [["x": 1]])"#, trust: .user))
        XCTAssertThrowsError(try LoomCompiler.compile(#"MetalView("noise", instances: [["x": 1]])"#, trust: .app))
        let many = Array(repeating: #"["x": 1]"#, count: LoomShaderCode.maxInstances + 1).joined(separator: ", ")
        XCTAssertThrowsError(try LoomCompiler.compile(#"MetalView("quad", instances: [\#(many)])"#, trust: .user))
        XCTAssertNoThrow(try LoomCompiler.compile(#"MetalView("quad", instances: [\#(many)])"#, trust: .app))

        XCTAssertNil(LoomShaderInstance.list(.list([.record(["x": .double(.nan)])]), limit: 10))
        XCTAssertNil(LoomShaderInstance.list(.list([.record(["args": .list([.int(1), .int(2), .int(3), .int(4), .int(5)])])]), limit: 10))
        XCTAssertNil(LoomShaderInstance.list(.list(Array(repeating: .record([:]), count: 3)), limit: 2))
        XCTAssertNil(LoomShaderInstance.list(.list([.int(3)]), limit: 2))
        let clamped = try XCTUnwrap(LoomShaderInstance.list(.list([.record(["opacity": .int(4), "x": .double(1e12), "cell": .int(-3), "key": .int(7)])]), limit: 2))
        XCTAssertEqual(clamped[0].values[6], 1)
        XCTAssertEqual(clamped[0].values[0], LoomShaderInstance.limit)
        XCTAssertEqual(clamped[0].cell, 0)
        XCTAssertEqual(clamped[0].key, "7")
        let packed = LoomShaderInstance.pack(clamped, shown: [], atlas: nil)
        XCTAssertEqual(packed.count, LoomShaderInstance.floatsPerInstance)
    }

    private func pixels(_ state: LoomShaderState, width: Int, height: Int) throws -> [UInt8] {
        let shaders = LoomShaders.shared
        let queue = try XCTUnwrap(shaders.queue)
        let pipeline = try XCTUnwrap(shaders.instancePipeline(state.name, library: state.library, place: state.place))
        let target = try XCTUnwrap(shaders.makeTexture(width: width, height: height, renderTarget: true))
        let instances = try XCTUnwrap(state.instances)
        let bindings = state.inputs?.bindings ?? []
        let data = LoomShaderInstance.pack(instances, shown: state.shownInstances, atlas: bindings.first ?? nil)
        let size = CGSize(width: width, height: height)
        let buffer = try XCTUnwrap(LoomShaderChain.encode(queue: queue, builtins: nil, target: target, inputs: bindings, steps: []) { b, t in
            LoomShaderChain.drawInstances(b, pipeline, into: t, uniforms: LoomShaderChain.uniforms(size: size, scale: 1, time: 0, args: state.args, contentScale: 1, sourceScale: 1, target: t), data: data, count: instances.count, inputs: bindings)
        })
        if target.storageMode == .managed, let blit = buffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: target)
            blit.endEncoding()
        }
        buffer.commit()
        buffer.waitUntilCompleted()
        XCTAssertNil(buffer.error)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&out, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return out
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

    func testPlacedInstancesAdmission() throws {
        XCTAssertNoThrow(try LoomCompiler.compile(Self.placed, trust: .untrusted))
        let document = try LoomCompiler.compile(Self.placed, trust: .untrusted)
        XCTAssertEqual(LoomShaderCode.shaders(in: document.meta).first { $0.name == "dotsPlace" }?.kind, "place")
        let source = LoomShaderCode.shaders(in: document.meta).first { $0.name == "dotsPlace" }?.source ?? ""
        XCTAssertTrue(source.contains("LOOM_PLACE(dotsPlace)"))
        let body = Self.placed.components(separatedBy: "state shift")[0]
        XCTAssertThrowsError(try LoomCompiler.compile(body + #"MetalView("dots", place: "dotsPlace")"#, trust: .app))
        XCTAssertThrowsError(try LoomCompiler.compile(body + #"MetalView("dotsPlace", instances: 3)"#, trust: .app))
        XCTAssertThrowsError(try LoomCompiler.compile(body + #"MetalView("dots", instances: 3, place: "dots")"#, trust: .app))
        XCTAssertThrowsError(try LoomCompiler.compile(body + #"MetalView("dots", instances: 3, place: "missing")"#, trust: .app))
        XCTAssertThrowsError(try LoomCompiler.compile(body + #"MetalView("dots", instances: 100000, place: "dotsPlace")"#, trust: .user))
        XCTAssertThrowsError(try LoomCompiler.compile(#"""
        shader spot """
        LOOM_PLACE(spot) { return float4x4(float4(position, 1, 0), float4(0), float4(0), float4(1)); }
        """
        """#, trust: .untrusted), "a placement has no pixel position")
        XCTAssertThrowsError(try LoomCompiler.compile(#"""
        shader spot """
        LOOM_PLACE(spot) { return float4x4(float4(inputs.sample0(float2(0)).r), float4(0), float4(0), float4(1)); }
        """
        """#, trust: .untrusted), "a placement samples no textures")
    }

    func testPlacementRunsOnTheCPU() throws {
        let document = try LoomCompiler.compile(Self.placed, trust: .untrusted)
        let info = try XCTUnwrap(LoomShaderCode.shaders(in: document.meta).first { $0.name == "dotsPlace" })
        let machine = try LoomShaderMachine(XCTUnwrap(LoomShaderCode.program(info)))
        machine.set(.instanceIndex, SIMD4(1, 0, 0, 0))
        machine.setArgument(0, SIMD4(2, 0, 0, 0))
        XCTAssertEqual(machine.place(), [14, 4, 4, 0, 0, 0, 1, 1, 0, 0, 0, 0, 1, 0, 0, 0])
    }

    @MainActor func testPlacedInstancesAreComputedOnTheGPUFromTheirIndex() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.instancePipeline("quad") != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let document = try LoomCompiler.compile(Self.placed, trust: .untrusted)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 24, height: 8), trust: .untrusted)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.updateNow()
        var tries = 0
        while (view.element(id: "target")?.renderObject as? LoomLayer)?.shader == nil, tries < 100 {
            settle()
            view.updateNow()
            tries += 1
        }
        let state = try XCTUnwrap((view.element(id: "target")?.renderObject as? LoomLayer)?.shader)
        XCTAssertEqual(state.instances?.count, 3)
        XCTAssertEqual(state.place, "dotsPlace")
        func px(_ p: [UInt8], _ x: Int, _ y: Int) -> [UInt8] { Array(p[(y * 24 + x) * 4 ..< (y * 24 + x) * 4 + 4]) }
        var p = try pixels(state, width: 24, height: 8)
        XCTAssertEqual(px(p, 4, 4), [0, 0, 255, 255])
        XCTAssertEqual(px(p, 12, 4), [255, 0, 0, 255])
        XCTAssertEqual(px(p, 20, 4), [0, 0, 0, 0], "an instance placed with no opacity is not drawn")
        XCTAssertEqual(px(p, 8, 4), [0, 0, 0, 0])
        view.runtime.set("shift", .int(2))
        view.updateNow()
        settle()
        p = try pixels(state, width: 24, height: 8)
        XCTAssertEqual(px(p, 3, 4), [0, 0, 0, 0])
        XCTAssertEqual(px(p, 6, 4), [0, 0, 255, 255])
        XCTAssertEqual(px(p, 14, 4), [255, 0, 0, 255])
    }

    private func settle() {
        for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    @MainActor func testInstancesDrawInOneCallAndUpdateWithoutLayout() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.instancePipeline("quad") != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let document = try LoomCompiler.compile(##"""
        state x = 4
        state spin = 0
        MetalView("quad", "#FF0000", instances: [
            ["x": x, "y": 4, "width": 4, "height": 4],
            ["x": 12, "y": 4, "width": 4, "height": 4, "opacity": 0.5],
            ["x": 8, "y": 12, "width": 6, "height": 2, "rotation": spin]
        ]).frame(width: 16, height: 16).id("target")
        """##, trust: .user)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 16, height: 16), trust: .user)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.updateNow()
        settle()
        let state = try XCTUnwrap((view.element(id: "target")?.renderObject as? LoomLayer)?.shader)
        XCTAssertEqual(state.instances?.count, 3)
        XCTAssertGreaterThan(state.draws, 0)
        func px(_ p: [UInt8], _ x: Int, _ y: Int) -> [UInt8] { Array(p[(y * 16 + x) * 4 ..< (y * 16 + x) * 4 + 4]) }
        var p = try pixels(state, width: 16, height: 16)
        XCTAssertEqual(px(p, 4, 4), [0, 0, 255, 255])
        XCTAssertEqual(px(p, 7, 4), [0, 0, 0, 0])
        let half = px(p, 12, 4)
        XCTAssertEqual(Int(half[2]), 128, accuracy: 1)
        XCTAssertEqual(Int(half[3]), 128, accuracy: 1)
        XCTAssertEqual(px(p, 6, 12), [0, 0, 255, 255])
        XCTAssertEqual(px(p, 8, 9), [0, 0, 0, 0])
        let measures = view.layoutEngine.measureCount
        let draws = state.draws
        view.runtime.set("x", .int(8))
        view.runtime.set("spin", .int(90))
        view.updateNow()
        settle()
        XCTAssertEqual(view.layoutEngine.measureCount, measures)
        XCTAssertGreaterThan(state.draws, draws)
        p = try pixels(state, width: 16, height: 16)
        XCTAssertEqual(px(p, 4, 4), [0, 0, 0, 0])
        XCTAssertEqual(px(p, 8, 4), [0, 0, 255, 255])
        XCTAssertEqual(px(p, 8, 9), [0, 0, 255, 255])
        XCTAssertEqual(px(p, 5, 12), [0, 0, 0, 0])
    }

    @MainActor func testGridCellsSampleTheirOwnRegion() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.instancePipeline("atlas") != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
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
        let state = try XCTUnwrap((view.element(id: "target")?.renderObject as? LoomLayer)?.shader)
        XCTAssertNotNil(state.inputs?.bindings.first ?? nil)
        let p = try pixels(state, width: 8, height: 4)
        XCTAssertEqual(Array(p[(1 * 8 + 1) * 4 ..< (1 * 8 + 1) * 4 + 4]), [255, 0, 0, 255])
        XCTAssertEqual(Array(p[(1 * 8 + 6) * 4 ..< (1 * 8 + 6) * 4 + 4]), [0, 0, 255, 255])
        XCTAssertNil(LoomShaderTextureSpec(.record(["asset": .string("pair"), "grid": .list([.int(0), .int(1)])])))
    }

    func testArgumentsKeepWholeNumbersUpTo24Bits() throws {
        let packed = 33.0 * 65536 + 153 * 256 + 73
        let instance = try XCTUnwrap(LoomShaderInstance(.record(["x": .double(2_000_000), "args": .list([.double(packed), .double(-20_000_000), .double(0.5)])])))
        XCTAssertEqual(instance.values[0], 1_000_000)
        XCTAssertEqual(instance.values[7], Float(packed))
        XCTAssertEqual(Int(instance.values[7]), 2_201_929)
        XCTAssertEqual(instance.values[8], -16_777_216)
        XCTAssertEqual(instance.values[9], 0.5)
    }

    func testKeyedSpringsAreReaimedWithoutJumps() {
        let curve = LoomCurve.spring(response: 0.3, bounce: 0.2)
        let motion = LoomInstanceMotion()
        let a0 = [LoomShaderInstance(values: [0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0], key: "a"), LoomShaderInstance(values: [50, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0], key: "b")]
        motion.retarget(old: [], new: a0, curve: curve)
        XCTAssertFalse(motion.isMoving)
        var a1 = a0
        a1[0].values[0] = 100
        motion.retarget(old: a0, new: a1, curve: curve)
        XCTAssertTrue(motion.isMoving)
        for _ in 0..<6 { motion.step(1 / 60) }
        let mid = motion.shown[0][0]
        XCTAssertGreaterThan(mid, 5)
        XCTAssertLessThan(mid, 100)
        XCTAssertEqual(motion.shown[1][0], 50)
        let a2 = [LoomShaderInstance(values: [40, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0], key: "b"), LoomShaderInstance(values: [20, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0], key: "a")]
        motion.retarget(old: a1, new: a2, curve: curve)
        XCTAssertEqual(motion.shown[1][0], mid)
        XCTAssertEqual(motion.shown[0][0], 50)
        motion.step(1 / 60)
        XCTAssertGreaterThan(motion.shown[1][0], mid)
        for _ in 0..<240 { motion.step(1 / 60) }
        XCTAssertFalse(motion.isMoving)
        XCTAssertEqual(motion.shown[1][0], 20)
        XCTAssertEqual(motion.shown[0][0], 40)
        let linear = LoomCurve(kind: .timing("linear"), duration: 1, delay: 0)
        motion.retarget(old: a2, new: a0, curve: linear)
        for _ in 0..<30 { motion.step(1 / 60) }
        XCTAssertEqual(motion.shown[0][0], 10, accuracy: 0.01)
        XCTAssertEqual(motion.shown[1][0], 45, accuracy: 0.01)
        for _ in 0..<31 { motion.step(1 / 60) }
        XCTAssertEqual(motion.shown[0][0], 0)
        XCTAssertFalse(motion.isMoving)
    }

    #if DEBUG || LOOM_TEST_CLOCK
    @MainActor func testInstancesAnimateOnTheViewClock() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.instancePipeline("quad") != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let document = try LoomCompiler.compile(#"""
        state x = 0
        MetalView("quad", instances: [["key": "a", "x": x, "y": 4, "width": 2, "height": 2]]).frame(width: 64, height: 8).animation(duration: 1, curve: "linear").id("target")
        """#, trust: .user)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 64, height: 8), trust: .user, rendersInitially: false)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view.adoptBacking(of: window)
        window.contentView = view
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: view, framesPerSecond: 60))
        clock.advance()
        settle()
        let state = try XCTUnwrap((view.element(id: "target")?.renderObject as? LoomLayer)?.shader)
        XCTAssertGreaterThan(state.draws, 0)
        view.runtime.set("x", .int(60))
        for _ in 0..<30 { clock.advance() }
        XCTAssertEqual(Double(state.shownInstances[0][0]), 30, accuracy: 2.5)
        for _ in 0..<40 { clock.advance() }
        XCTAssertEqual(state.shownInstances[0][0], 60)
    }
    #endif
}
