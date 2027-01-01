import AppKit
import Metal
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class ShaderFastPathTests: XCTestCase {
    @MainActor private func host(_ source: String, trust: LoomTrust = .user, width: CGFloat = 64, height: CGFloat = 32) throws -> (LoomView, NSWindow) {
        let document = try LoomCompiler.compile(source, trust: trust)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: width, height: height), trust: trust, rendersInitially: false)
        let window = makeWindow(view)
        view.updateNow()
        return (view, window)
    }

    @MainActor private func shader(_ view: LoomView, _ id: String) throws -> LoomShaderState {
        try XCTUnwrap(view.mountedLayer(id)?.shader)
    }

    @MainActor func testUpdatesWithoutChangesSkipTheFullRenderBesideAMetalView() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let (view, window) = try host(##"""
        state label = "a"
        VStack {
            MetalView("quad", "#FF0000", instances: [["x": 4, "y": 4, "width": 4, "height": 4]]).frame(width: 16, height: 16).id("metal")
            Text(label)
        }
        """##)
        defer { window.close() }
        let state = try shader(view, "metal")
        let renders = view.renderer.renders
        let refreshes = state.refreshes
        let draws = state.draws
        view.updateNow()
        view.updateNow()
        XCTAssertEqual(view.renderer.renders, renders)
        XCTAssertEqual(state.refreshes, refreshes)
        set(view, "label", .string("b"))
        XCTAssertEqual(state.draws, draws, "an unrelated change doesn't redraw the MetalView")
        set(view, "label", .string("c"))
        XCTAssertEqual(state.draws, draws, "nor does the text path")
    }

    @MainActor func testViewsThatChangeTogetherShareOneCommandBuffer() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("gradient") != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let (view, window) = try host(##"""
        state top = "#FF0000"
        state wide = 16
        HStack {
            MetalView("gradient", top, "#0000FF").frame(width: 16, height: 16).id("a")
            MetalView("gradient", top, "#00FF00").frame(width: 16, height: 16).id("b")
            MetalView("gradient", top, "#000000").frame(width: wide, height: 16).id("c")
        }
        """##, trust: .app, width: 96)
        defer { window.close() }
        let states = try ["a", "b", "c"].map { try shader(view, $0) }
        for (name, value) in [("top", Value.string("#FFFFFF")), ("wide", .double(24))] {
            let batches = LoomShaders.batchCount, shown = states.map(\.shown)
            set(view, name, value)
            XCTAssertEqual(LoomShaders.batchCount, batches + 1, name)
            XCTAssertEqual(states[2].shown, shown[2] + 1, "the picture is on its layer when the update returns")
        }
        LoomShaderBatch.record(0.02, for: states)
        XCTAssertEqual(states.map(\.soloDraws), [60, 60, 60], "a slow batch draws its views alone, so that each is timed by itself")
        let batches = LoomShaders.batchCount
        set(view, "top", .string("#222222"))
        XCTAssertEqual(LoomShaders.batchCount, batches)
        XCTAssertEqual(states.map(\.soloDraws), [59, 59, 59])
        states.forEach { $0.soloDraws = 1 }
        set(view, "top", .string("#333333"))
        XCTAssertEqual(LoomShaders.batchCount, batches + 1)
        XCTAssertNotNil(states[0].owner?.shader)
    }

    @MainActor func testAnUnchangedSourceIsDrawnOnceWhileItsPassesChange() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("gradient") != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let (view, window) = try host(##"""
        state radius = 1
        state top = "#FF0000"
        MetalView("gradient", top, "#0000FF", passes: [["blur": radius]]).frame(width: 32, height: 32).id("metal")
        """##, trust: .app)
        defer { window.close() }
        let state = try shader(view, "metal")
        XCTAssertEqual(state.run.reuses, 0)
        let draws = state.draws
        for radius in [2.0, 3.0, 4.0] {
            set(view, "radius", .double(radius))
        }
        XCTAssertEqual(state.draws, draws + 3, "every pass change redraws the view")
        XCTAssertEqual(state.run.reuses, 3, "the source shader's inputs didn't change, so its image is reused")
        set(view, "top", .string("#00FF00"))
        let deadline = Date().addingTimeInterval(1)
        while state.draws < draws + 4, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(state.draws, draws + 4)
        XCTAssertEqual(state.run.reuses, 3, "a changed argument draws the source again")
    }

    @MainActor func testChangingOnlyTheBackingScaleRedrawsTheFillAndItsPassSource() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("gradient") != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let page = try ShadedPage(##"MetalView("gradient", "#FF0000", "#0000FF", passes: [["blur": 2]])"##, width: 32, height: 32)
        let state = page.state, draws = state.draws
        page.host.scale = 2
        page.host.updateNow()
        XCTAssertEqual(state.draws, draws + 1)
        XCTAssertEqual(state.run.reuses, 0)
        XCTAssertEqual(state.frameLayer.contentsScale, 2)
        XCTAssertEqual(state.list?.width, 64)
        state.refresh()
        XCTAssertEqual(state.draws, draws + 1)
        XCTAssertEqual(state.run.reuses, 0)
    }

    @MainActor func testMotionBesideAMetalViewTakesTheMotionPath() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let (view, window) = try host(##"""
        state fade = 1
        ZStack {
            MetalView("quad", "#FF0000", instances: [["x": 4, "y": 4, "width": 4, "height": 4]]).frame(width: 16, height: 16).id("metal")
            Rect().background("#00FF00").frame(width: 8, height: 8).opacity(fade).id("dot")
        }
        """##)
        defer { window.close() }
        let state = try shader(view, "metal")
        let renders = view.renderer.renders
        let draws = state.draws
        set(view, "fade", .double(0.5))
        XCTAssertEqual(view.renderer.renders, renders)
        let dot = view.rustPage?.isLive == true ? view.rustPage?.layers(id: "dot").first : view.element(id: "dot")?.renderObject as? CALayer
        XCTAssertEqual(dot?.opacity, 0.5)
        XCTAssertEqual(state.draws, draws)
    }

    @MainActor func testInstanceAndArgumentChangesRedrawThroughTheUniformPath() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let (view, window) = try host(##"""
        state x = 4
        state tint = "#FF0000"
        state label = "a"
        VStack {
            MetalView("quad", tint, instances: [["x": x, "y": 4, "width": 4, "height": 4]]).frame(width: 16, height: 16).id("metal")
            Text(label).id("label")
        }
        """##)
        defer { window.close() }
        let state = try shader(view, "metal")
        let renders = view.renderer.renders
        let measures = view.layoutEngine.measureCount
        func fresh(_ tint: String) throws -> LoomShaderList? {
            try ShadedPage("MetalView(\"quad\", \"\(tint)\", instances: [[\"x\": 9, \"y\": 4, \"width\": 4, \"height\": 4]])", width: 16, height: 16, scale: view.renderer.scale).state.list
        }
        var draws = state.draws
        set(view, "x", .int(9))
        XCTAssertEqual(view.renderer.renders, renders)
        XCTAssertEqual(view.layoutEngine.measureCount, measures)
        XCTAssertEqual(state.draws, draws + 1)
        XCTAssertEqual(state.list, try fresh("#FF0000"))
        draws = state.draws
        set(view, "tint", .string("#0000FF"))
        XCTAssertEqual(view.renderer.renders, renders)
        XCTAssertEqual(state.draws, draws + 1)
        XCTAssertEqual(state.list, try fresh("#0000FF"))
        set(view, "label", .string("b"))
        XCTAssertEqual(state.draws, draws + 1, "an unrelated change doesn't redraw the MetalView")
        let full = view.renderer.renders
        set(view, "label", .string("c"))
        XCTAssertEqual(view.renderer.renders, full, "a words-only change repaints just the text")
        XCTAssertEqual(state.draws, draws + 1, "nor does the text path")
    }

    @MainActor func testARenderRefreshesOnlyItsOwnMetalViews() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let source = ##"""
        state wide = 16
        ZStack {
            MetalView("quad", "#FF0000", instances: [["x": 4, "y": 4, "width": 4, "height": 4]]).frame(width: wide, height: 16).id("metal")
        }
        """##
        let (a, first) = try host(source)
        let (b, second) = try host(source)
        defer {
            first.close()
            second.close()
        }
        let own = try shader(a, "metal")
        let other = try shader(b, "metal")
        let refreshes = other.refreshes
        let draws = own.draws
        a.runtime.set("wide", .int(24))
        a.updateNow()
        XCTAssertEqual(own.draws, draws + 1)
        XCTAssertEqual(other.refreshes, refreshes)
    }

    @MainActor func testMetalViewsWithTheSameGlyphAtlasShareOneTexture() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("atlas", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let (view, window) = try host(#"""
        state extra = false
        VStack {
            MetalView("atlas", instances: [["glyph": "7", "x": 10, "y": 20]], textures: [["glyphs": "0123456789", "size": 26, "weight": "bold", "outline": true]]).frame(width: 40, height: 40).id("first")
            if extra {
                MetalView("atlas", instances: [["glyph": "3", "x": 10, "y": 20]], textures: [["glyphs": "0123456789", "size": 26, "weight": "bold", "outline": true]]).frame(width: 40, height: 40).id("second")
                MetalView("atlas", instances: [["glyph": "3", "x": 10, "y": 20]], textures: [["glyphs": "0123456789", "size": 20, "weight": "bold", "outline": true]]).frame(width: 40, height: 40).id("smaller")
            }
        }
        """#, trust: .app, width: 80, height: 160)
        defer { window.close() }
        for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let first = try XCTUnwrap(try shader(view, "first").inputs?.bindings.first ?? nil)
        set(view, "extra", .bool(true))
        for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let second = try XCTUnwrap(try shader(view, "second").inputs?.bindings.first ?? nil)
        let smaller = try XCTUnwrap(try shader(view, "smaller").inputs?.bindings.first ?? nil)
        XCTAssertTrue(first === second, "a MetalView created later with the same atlas reuses the built texture")
        XCTAssertFalse(first === smaller, "a different atlas gets its own texture")
    }

    @MainActor func testAMountedGlyphMetalViewDrawsItsGlyphsInTheSameUpdate() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("atlas", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let (view, window) = try host(#"""
        state shown = false
        ZStack {
            if shown {
                MetalView("atlas", instances: [["glyph": "Q", "x": 10, "y": 20]], textures: [["glyphs": "QWXZ", "size": 23, "weight": "bold", "outline": true]]).frame(width: 40, height: 40).id("target")
            }
        }.frame(width: 40, height: 40)
        """#, trust: .app, width: 40, height: 40)
        defer { window.close() }
        for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        set(view, "shown", .bool(true))
        let state = try shader(view, "target")
        XCTAssertNotNil(state.inputs?.bindings.first ?? nil, "the first atlas is ready in the update that mounts the view")
        XCTAssertGreaterThan(state.draws, 0, "the glyphs are drawn in the same update")
    }

    @MainActor func testAGlyphAtlasResolvesItsFontOncePerThemeAndScale() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("atlas", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let (view, window) = try host(#"""
        state wide = 60
        state x = 4
        MetalView("atlas", instances: [["glyph": "7", "x": x, "y": 30]], textures: [["glyphs": "0123456789", "size": 28, "weight": "bold"]]).frame(width: wide, height: 40).id("target")
        """#, trust: .app, width: 80, height: 40)
        defer { window.close() }
        for _ in 0..<3 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let state = try shader(view, "target")
        XCTAssertNotNil(state.inputs?.bindings.first ?? nil)
        let resolved = LoomShaderTextures.atlasResolutions
        for step in 0..<4 {
            view.runtime.set("wide", .int(60 + step))
            set(view, "x", .int(4 + step))
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(LoomShaderTextures.atlasResolutions, resolved)
        XCTAssertNotNil(state.inputs?.bindings.first ?? nil)
    }
    @MainActor func testADynamicMetalViewNeverWaitsForAFreeImage() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let (view, window) = try host(##"""
        state x = 0
        ZStack {
            MetalView("quad", "#FF0000", instances: [["x": x, "y": 4, "width": 4, "height": 4]]).frame(width: 16, height: 16).id("metal")
        }
        """##)
        defer { window.close() }
        let state = try shader(view, "metal")
        for step in 1...4 {
            set(view, "x", .int(step))
        }
        XCTAssertLessThanOrEqual(state.frameSurfaces.count, LoomShaderFrames.limit)
        XCTAssertNil(state.metalLayer)
        let held = state.frameSurfaces
        held.forEach { $0.incrementUseCount() }
        for step in 0..<LoomShaderFrames.limit where state.frameSurfaces.count < LoomShaderFrames.limit {
            set(view, "x", .int(10 + step))
            state.frameSurfaces.last?.incrementUseCount()
        }
        XCTAssertEqual(state.frameSurfaces.count, LoomShaderFrames.limit)
        let all = state.frameSurfaces
        let extra = all.filter { surface in !held.contains { $0 === surface } }
        let draws = state.draws
        let skipped = state.skippedFrames
        let shownBefore = try XCTUnwrap(state.frameLayer.contents.map { $0 as AnyObject })
        let start = CACurrentMediaTime()
        set(view, "x", .int(50))
        XCTAssertLessThan(CACurrentMediaTime() - start, 0.05)
        XCTAssertEqual(state.draws, draws)
        XCTAssertEqual(state.skippedFrames, skipped + 1)
        XCTAssertTrue(state.frameLayer.contents.map { $0 as AnyObject } === shownBefore, "the last image stays up")
        (held + extra).forEach { $0.decrementUseCount() }
        let deadline = Date().addingTimeInterval(1)
        while state.draws == draws && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        XCTAssertEqual(state.draws, draws + 1, "the skipped frame is drawn once an image is free")
        let fresh = try ShadedPage(##"MetalView("quad", "#FF0000", instances: [["x": 50, "y": 4, "width": 4, "height": 4]])"##, width: 16, height: 16, scale: view.renderer.scale)
        XCTAssertEqual(state.list, fresh.state.list)
    }

    @MainActor func testAFillingMetalViewLeavesItsUnusedSourceLayerAlone() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let (view, window) = try host(##"""
        state x = 4
        ZStack {
            MetalView("quad", "#FF0000", instances: [["x": x, "y": 4, "width": 4, "height": 4]]).frame(width: 16, height: 16).cornerRadius(6).id("metal")
        }
        """##)
        defer { window.close() }
        let state = try shader(view, "metal")
        set(view, "x", .int(8))
        XCTAssertEqual(state.frameLayer.cornerRadius, 6)
        XCTAssertEqual(state.source.cornerRadius, 0)
        XCTAssertEqual(state.source.contentsScale, 1)
    }

    @MainActor func testAResizingPlainMetalViewKeepsItsImagesWhileTheyAreRoomyEnough() throws {
        guard LoomShaders.isAvailable else { throw XCTSkip("Metal device and LoomUI shader library required") }
        LoomShaderSurfacePool.shared.removeAll()
        let space = LoomRasterSpace.sRGB
        let frames = LoomShaderFrames()
        let exact = try XCTUnwrap(frames.next(width: 40, height: 30, space: space, resizable: true))
        XCTAssertEqual(exact.texture.width, 40, "the first image is the exact size")
        frames.show(exact.index)
        let grown = try XCTUnwrap(frames.next(width: 42, height: 31, space: space, resizable: true))
        XCTAssertEqual(grown.texture.width, LoomShaderFrames.roomy(42))
        XCTAssertEqual(grown.texture.height, LoomShaderFrames.roomy(31))
        frames.show(grown.index)
        let again = try XCTUnwrap(frames.next(width: 50, height: 36, space: space, resizable: true))
        XCTAssertEqual(again.texture.width, grown.texture.width, "a size within the roomy image reuses the ring")
        frames.show(again.index)
        let back = try XCTUnwrap(frames.next(width: 44, height: 33, space: space, resizable: true))
        XCTAssertTrue(back.surface === grown.surface, "the ring cycles through the same images")
        frames.show(back.index)
        let small = try XCTUnwrap(frames.next(width: 8, height: 6, space: space, resizable: true))
        XCTAssertEqual(small.texture.width, LoomShaderFrames.roomy(8), "an image far larger than the roomy size is replaced")
        let fixed = LoomShaderFrames()
        _ = try XCTUnwrap(fixed.next(width: 40, height: 30, space: space))
        XCTAssertEqual(try XCTUnwrap(fixed.next(width: 42, height: 31, space: space)).texture.width, 42, "a view with passes keeps exact images")
        frames.removeAll()
        fixed.removeAll()
        LoomShaderSurfacePool.shared.removeAll()
    }

    @MainActor func testAMetalViewThatGoesAwayLendsItsImagesToTheNextOne() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("quad", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        LoomShaderSurfacePool.shared.removeAll()
        let space = LoomRasterSpace.sRGB
        let first = LoomShaderFrames()
        let a = try XCTUnwrap(first.next(width: 8, height: 8, space: space))
        first.show(a.index)
        let b = try XCTUnwrap(first.next(width: 8, height: 8, space: space))
        XCTAssertFalse(a.surface === b.surface)
        first.removeAll()
        XCTAssertEqual(LoomShaderSurfacePool.shared.count, 2)
        let reuses = LoomShaderSurfacePool.shared.reuses
        let second = LoomShaderFrames()
        XCTAssertNotNil(second.next(width: 12, height: 8, space: space))
        XCTAssertEqual(LoomShaderSurfacePool.shared.reuses, reuses, "a different size never takes a pooled image")
        let third = LoomShaderFrames()
        a.surface.incrementUseCount()
        b.surface.incrementUseCount()
        let fresh = try XCTUnwrap(third.next(width: 8, height: 8, space: space))
        XCTAssertFalse(fresh.surface === a.surface || fresh.surface === b.surface, "an image the window server still shows is never handed out")
        a.surface.decrementUseCount()
        b.surface.decrementUseCount()
        third.show(fresh.index)
        let reused = try XCTUnwrap(third.next(width: 8, height: 8, space: space))
        XCTAssertTrue(reused.surface === a.surface || reused.surface === b.surface)
        XCTAssertEqual(LoomShaderSurfacePool.shared.reuses, reuses + 1)
        LoomShaderSurfacePool.shared.removeAll()
        XCTAssertEqual(LoomShaderSurfacePool.shared.count, 0)

        let (view, window) = try host(##"""
        state x = 0
        state second = false
        ZStack {
            if second {
                MetalView("quad", "#00FF00", instances: [["x": x, "y": 4, "width": 4, "height": 4]]).frame(width: 16, height: 16).id("b")
            } else {
                MetalView("quad", "#FF0000", instances: [["x": x, "y": 4, "width": 4, "height": 4]]).frame(width: 16, height: 16).id("a")
            }
        }
        """##)
        defer { window.close() }
        for step in 1...3 {
            set(view, "x", .int(step))
        }
        let images = try shader(view, "a").frameSurfaces
        XCTAssertGreaterThan(images.count, 1)
        let before = LoomShaderSurfacePool.shared.reuses
        set(view, "second", .bool(true))
        XCTAssertNotNil(try shader(view, "b").frameSurfaces.first)
        XCTAssertGreaterThan(LoomShaderSurfacePool.shared.count + LoomShaderSurfacePool.shared.reuses - before, 0, "the replaced view's images go to the pool")
        LoomShaderSurfacePool.shared.removeAll()
    }
}
