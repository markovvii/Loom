@testable import Loom3D
import LoomCompiler
@testable import LoomCore
import LoomSIMD
import XCTest

final class SceneDriverAsciiTests: XCTestCase {
    private let source = """
    state effect = true
    state paused = false
    state stars = 0.0
    Scene3D(camera: .ortho(size: 4, position: [0, 0, 10], target: [0, 0, 0]), paused: paused) {
        Mesh(.box).size([16, 16, 1]).material(.unlit("#ff0000"))
    }.ascii(effect, cell: [8, 12], ramp: "#", edges: false, stars: stars, crisp: true).frame(width: 101, height: 83)
    """

    private func sync(_ runtime: LoomRuntime, _ driver: SceneDriver3D) throws {
        _ = runtime.flush()
        var node = runtime.root.kind == .scene3D ? runtime.root : nil
        runtime.root.forEachDescendant { if $0.kind == .scene3D { node = $0 } }
        let container = try XCTUnwrap(node)
        container.frame = CGRect(x: 0, y: 0, width: 101, height: 83)
        driver.sync(container)
    }

    func testSwitchingFromPlainToAsciiKeepsTheTargetSizeAndRestoresTheOriginalFrame() throws {
        let runtime = LoomRuntime(document: try LoomCompiler.compile(source), trust: .app)
        let driver = SceneDriver3D(trust: .app)
        try sync(runtime, driver)
        XCTAssertTrue(driver.draw(width: 101, height: 83))
        let plain = driver.pixels
        XCTAssertEqual(plain.count, 101 * 83 * 4)
        XCTAssertEqual(Array(plain.prefix(4)), [255, 0, 0, 255])
        var requests: [String: Int] = [:]
        driver.glyphMask = { text, w, h, _ in
            requests[text, default: 0] += 1
            var mask = [UInt8](repeating: 0, count: w * h)
            mask[0] = 255
            return mask
        }
        XCTAssertTrue(driver.draw(width: 101, height: 83))
        let image = driver.pixels
        XCTAssertEqual(driver.width, 101)
        XCTAssertEqual(driver.height, 83)
        XCTAssertEqual(image.count, plain.count)
        XCTAssertNotEqual(image, plain)
        guard image.count == plain.count else { return }
        XCTAssertGreaterThan(image[0], image[4])
        XCTAssertGreaterThan(image[0], image[2])
        XCTAssertEqual(image[0], image[8 * 4])
        XCTAssertEqual(image.last, 255)
        XCTAssertEqual(requests["#"], 1)
        XCTAssertFalse(driver.draw(width: 101, height: 83))
        XCTAssertFalse(driver.wantsClock)
        XCTAssertTrue(driver.draw(width: 202, height: 166))
        XCTAssertEqual(requests["#"], 2)
        runtime.set("effect", .bool(false))
        try sync(runtime, driver)
        XCTAssertTrue(driver.draw(width: 101, height: 83))
        XCTAssertEqual(driver.pixels, plain)
        XCTAssertEqual(requests["#"], 2)
        driver.release()
        XCTAssertTrue(driver.pixels.isEmpty)
        XCTAssertLessThan(driver.bufferBytes, 1024)
    }

    func testAnimatedSkyRequestsFramesOnlyWhenRunningAndReusesTheAtlas() throws {
        let runtime = LoomRuntime(document: try LoomCompiler.compile(source), trust: .app)
        let driver = SceneDriver3D(trust: .app)
        var requests = 0
        driver.glyphMask = { _, w, h, _ in
            requests += 1
            return Array(repeating: 255, count: w * h)
        }
        runtime.set("stars", .double(0.1))
        try sync(runtime, driver)
        XCTAssertTrue(driver.wantsClock)
        XCTAssertTrue(driver.draw(width: 101, height: 83))
        let initial = requests
        XCTAssertGreaterThan(initial, 0)
        driver.advance(1.0 / 60)
        XCTAssertTrue(driver.draw(width: 101, height: 83))
        XCTAssertEqual(requests, initial)
        runtime.set("paused", .bool(true))
        try sync(runtime, driver)
        XCTAssertFalse(driver.wantsClock)
        XCTAssertFalse(driver.draw(width: Int.max, height: Int.max))
        XCTAssertFalse(driver.draw(width: 0, height: 1))
        driver.release()
        XCTAssertTrue(driver.pixels.isEmpty)
        XCTAssertTrue(driver.draw(width: 101, height: 83))
        XCTAssertGreaterThan(requests, initial)
    }

    func testTheAsciiPassSkipsEmitterSpritesAndReleasesTheirClock() throws {
        let document = try LoomCompiler.compile("""
        state effect = false
        Scene3D(camera: .ortho(size: 4, position: [0, 0, 10], target: [0, 0, 0])) {
            Emitter3D(image: "spark", rate: 2, life: 3, velocity: 0, size: 0.5, warmUp: 0.6)
        }.ascii(effect, cell: [8, 12], animate: false).frame(width: 101, height: 83)
        """)
        let runtime = LoomRuntime(document: document, trust: .app)
        let driver = SceneDriver3D(trust: .app)
        driver.glyphMask = { _, w, h, _ in Array(repeating: 0, count: w * h) }
        let spark = try XCTUnwrap(SceneSprite3D(width: 1, height: 1, bgra: [0, 0, 255, 255]))
        var requests = 0
        for enabled in [false, true, false] {
            runtime.set("effect", .bool(enabled))
            try sync(runtime, driver)
            let before = requests
            XCTAssertTrue(driver.draw(width: 101, height: 83) { _ in
                requests += 1
                return spark
            })
            XCTAssertEqual(requests - before, enabled ? 0 : 1)
            XCTAssertEqual(driver.wantsClock, !enabled)
        }
    }

    func testQuietDotsDoNotDependOnTheRampAndAnInvalidMaskIsIgnored() {
        var config = Ascii3DConfig()
        config.ramp = "#"
        config.water = "~"
        config.grass = "|"
        let atlas = AsciiMasks3D(slot: SIMD2(4, 6), config: config) { text, w, h, _ in
            if text == "~" { return [1, 2] }
            return Array(repeating: text == "." || text == "," ? 255 : 0, count: w * h)
        }
        XCTAssertEqual(atlas.coverage(atlas.glyphs.quietStart + 1, 0, 0), 1)
        XCTAssertEqual(atlas.coverage(atlas.glyphs.quietStart + 2, 0, 0), 1)
        XCTAssertEqual(atlas.glyphs.water, [" "])
        XCTAssertEqual(atlas.coverage(atlas.glyphs.waterStart, 0, 0), 0)
    }

    func testFailedResizeDoesNotConsumeAPendingChange() throws {
        let runtime = LoomRuntime(document: try LoomCompiler.compile(source), trust: .app)
        let driver = SceneDriver3D(trust: .untrusted)
        driver.glyphMask = { _, w, h, _ in Array(repeating: 0, count: w * h) }
        runtime.set("effect", .bool(false))
        try sync(runtime, driver)
        XCTAssertTrue(driver.draw(width: 101, height: 83))
        let previous = driver.pixels
        runtime.set("effect", .bool(true))
        try sync(runtime, driver)
        XCTAssertFalse(driver.draw(width: 3000, height: 3000))
        XCTAssertTrue(driver.needsDraw)
        XCTAssertTrue(driver.draw(width: 101, height: 83))
        XCTAssertNotEqual(previous, driver.pixels)
    }

    func testAnOversizedGridIsRejectedBeforeCallingTheMaskProvider() {
        let grid = AsciiGrid3D.desktop(drawable: SIMD2(16384, 16384), scale: 1, config: Ascii3DConfig(), budget: 1 << 18)
        XCTAssertNil(grid)
    }

    func testTallCellsKeepTheSamplingGridInsideTheBudgetWhenOneAxisCannotShrink() throws {
        var config = Ascii3DConfig()
        config.cell = SIMD2(4, 16)
        let budget = (24 << 20) - 2000 * 2048 * 4
        let grid = try XCTUnwrap(AsciiGrid3D.desktop(drawable: SIMD2(2000, 2048), scale: 0.5, config: config, budget: budget))
        XCTAssertLessThanOrEqual(grid.sceneSize.x * grid.sceneSize.y * 26 + grid.cellBytes, budget)
        XCTAssertGreaterThanOrEqual(grid.sceneSize.x, grid.grid.x)
        XCTAssertGreaterThanOrEqual(grid.sceneSize.y, grid.grid.y)
    }

    func testSmallCellsRespectTheRemainingTextureBudget() throws {
        let budget = 4 << 20
        let layout = try XCTUnwrap(AsciiGrid3D.desktop(drawable: SIMD2(2048, 2048), scale: 0.01, config: Ascii3DConfig(), budget: budget))
        XCTAssertEqual(MemoryLayout<AsciiCell3D>.stride, 8)
        XCTAssertGreaterThanOrEqual(layout.sceneSize.x, layout.grid.x)
        XCTAssertGreaterThanOrEqual(layout.sceneSize.y, layout.grid.y)
        let scene = layout.sceneSize.x * layout.sceneSize.y * 26
        XCTAssertLessThanOrEqual(scene + layout.cellBytes, budget)
        XCTAssertGreaterThanOrEqual(layout.gridPixels.x, 2048)
        XCTAssertGreaterThanOrEqual(layout.gridPixels.y, 2048)
    }
}
