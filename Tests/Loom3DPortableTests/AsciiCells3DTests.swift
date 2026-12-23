@testable import Loom3D
import XCTest

final class AsciiCells3DTests: XCTestCase {
    private let glyphs = AsciiGlyphSet(config: Ascii3DConfig()) { _ in true }
    private var cells = AsciiCells3D()

    private func frame(_ style: AsciiNodeStyle = .standard, gray: UInt8 = 128, cols: Int = 1, rows: Int = 1) -> AsciiInput3D {
        let w = cols * 6, h = rows * 8
        var pixels = Array(repeating: gray, count: w * h * 4)
        for i in 0..<(w * h) { pixels[i * 4 + 3] = 255 }
        return AsciiInput3D(width: w, height: h, cols: cols, rows: rows, pixels: pixels,
                            depth: Array(repeating: 0.5, count: w * h),
                            info: Array(repeating: SIMD4(128, style.rawValue, 0, 128), count: w * h), config: Ascii3DConfig())
    }

    private func first(_ frame: AsciiInput3D) throws -> AsciiCell3D {
        try XCTUnwrap(cells.analyze(frame, glyphs: glyphs).first)
    }

    func testLinearLightAndBilinearSamplingUseRasterChannelOrder() {
        let red = AsciiColor.oklab(F3(1, 0, 0))
        XCTAssertEqual(red.x, 0.627955, accuracy: 1e-5)
        XCTAssertEqual(red.y, 0.224863, accuracy: 1e-5)
        XCTAssertEqual(red.z, 0.125846, accuracy: 1e-5)
        XCTAssertEqual(AsciiColor.fromLinear(F3(repeating: 0.125)).x, 0.5, accuracy: 1e-5)
        let input = AsciiInput3D(width: 2, height: 1, cols: 1, rows: 1, pixels: [255, 0, 0, 255, 0, 0, 255, 255],
                                 depth: [0.5, 0.5], info: [.zero, .zero], config: Ascii3DConfig())
        XCTAssertEqual(input.sample(SIMD2(-1, 0)), F3(1, 0, 0))
        XCTAssertEqual(input.sample(SIMD2(0.5, 0.5)), F3(0.5, 0, 0.5))
        XCTAssertEqual(input.sample(SIMD2(1, 2)), F3(0, 0, 1))
    }

    func testLightAndDarkPaperAndNodeExposure() throws {
        var input = frame()
        let gray = try first(input)
        XCTAssertEqual(gray.glyph, 6)
        XCTAssertEqual(gray.ink, F3(repeating: 180) / 255)
        XCTAssertEqual(gray.paper, F3(repeating: 49) / 255)
        input.sets = [AsciiNodeSets.defaults, F4(0.5, 0, 0, 1)]
        for i in input.info.indices { input.info[i].z = 1 }
        XCTAssertEqual(try first(input).glyph, 3)
        input = frame(gray: 255)
        input.sets[0].y = 1
        let reversed = try first(input)
        XCTAssertEqual(reversed.ink, F3(repeating: 141) / 255)
        XCTAssertEqual(reversed.paper, F3(repeating: 237) / 255)
    }

    func testOneTexelCoversTheGridAndAnIncompleteFrameIsRejected() throws {
        var tiny = AsciiInput3D(width: 1, height: 1, cols: 1, rows: 1, pixels: [128, 128, 128, 255],
                                depth: [0.5], info: [SIMD4(128, 0, 0, 128)], config: Ascii3DConfig())
        let full = try first(frame())
        let small = try first(tiny)
        XCTAssertEqual(small.glyph, full.glyph)
        XCTAssertEqual(small.ink, full.ink)
        XCTAssertEqual(small.paper, full.paper)
        tiny.pixels.removeLast()
        XCTAssertTrue(cells.analyze(tiny, glyphs: glyphs).isEmpty)
    }

    func testSilhouetteSurvivesSuppressedEdgesButPlainKeepsTheOriginalImage() throws {
        var input = frame()
        for i in input.depth.indices where i % 6 >= 3 { input.depth[i] = 1 }
        input.sets[0].z = 1
        XCTAssertEqual(try first(input).glyph, glyphs.edgeStart)
        input.config.edges = false
        input.config.outline = 1
        input.config.outlineColor = 0xff000000
        let outlined = try first(input)
        XCTAssertEqual(outlined.glyph, glyphs.edgeStart)
        XCTAssertEqual(outlined.ink, .zero)
        for i in input.info.indices { input.info[i].y = AsciiNodeStyle.plain.rawValue }
        XCTAssertEqual(try first(input).mode, 1)
        input.config.outline = 0
        input.depth = []
        XCTAssertEqual(try first(input).mode, 1)
        XCTAssertEqual(cells.bytes, 0)
    }

    func testNormalEdgesAndLumaEdgesRespectSurfaceStyleAndNodeFlags() throws {
        var normal = frame(.water)
        for i in 24..<48 { normal.info[i].w = 255 }
        XCTAssertEqual(try first(normal).glyph, glyphs.edgeStart + 2)
        normal.sets[0].z = 1
        XCTAssertEqual(try first(normal).glyph, glyphs.waterStart + 4)
        for reflected in [false, true] {
            var diagonal = frame()
            for i in diagonal.info.indices {
                let y = reflected ? 7 - i / 6 : i / 6
                diagonal.info[i].w = i % 6 + y >= 6 ? 255 : 0
            }
            XCTAssertEqual(try first(diagonal).glyph, glyphs.edgeStart + (reflected ? 3 : 1))
        }
        var luma = frame(gray: 0)
        for i in luma.info.indices where i % 6 >= 3 {
            for channel in 0..<3 { luma.pixels[i * 4 + channel] = 255 }
        }
        XCTAssertEqual(try first(luma).glyph, glyphs.edgeStart)
        for i in luma.info.indices { luma.info[i].y = AsciiNodeStyle.grass.rawValue }
        XCTAssertEqual(try first(luma).glyph, glyphs.grassStart + 3)
    }

    func testWaterAnimationAndQuietGrassHaveDifferentGlyphRanges() throws {
        var water = frame(.water)
        water.time = .pi / 3.8
        XCTAssertEqual(try first(water).glyph, glyphs.waterStart + 5)
        water.config.animate = false
        XCTAssertEqual(try first(water).glyph, glyphs.waterStart + 4)
        var grass = frame(.grass)
        grass.config.quiet = 1
        XCTAssertTrue(try (glyphs.quietStart + 1...glyphs.quietStart + 2).contains(first(grass).glyph))
        grass.config.quiet = 0
        XCTAssertEqual(try first(grass).glyph, glyphs.grassStart + 3)
    }

    func testSkyStarsAndHorizonIgnoreFogAndTints() throws {
        var input = frame(rows: 2)
        for i in input.info.indices { input.info[i].x = 255 }
        input.tints = [F4(0, 0, 0, 1)]
        input.config.stars = 0.25
        input.config.background = 0xff0000ff
        input.config.horizon = 0xffff0000
        input.config.fog = SIMD2(0, 1)
        let sky = cells.analyze(input, glyphs: glyphs)
        XCTAssertEqual(sky.map(\.paper), [F3(1, 0, 0), F3(0, 0, 1)])
        let star = try XCTUnwrap(sky.first)
        XCTAssertTrue((glyphs.starStart..<glyphs.quietStart).contains(star.glyph))
        XCTAssertGreaterThan(star.ink.x, 0.7)
        input.config.stars = 0
        XCTAssertEqual(try first(input).glyph, 0)
    }

    func testFogThenTintThenPalette() throws {
        var input = frame()
        input.config.fog = SIMD2(0, 8)
        input.config.fogColor = 0xffff0000
        XCTAssertEqual(try first(input).paper, F3(0, 0, 97) / 255)
        input.tints = [F4(AsciiColor.oklab(F3(1, 0, 0)), 1)]
        XCTAssertEqual(try first(input).ink, F3(1, 0, 0))
        input.config.palette = [0xff00ff00]
        let picked = try first(input)
        XCTAssertGreaterThan(picked.ink.y, 0.8)
        XCTAssertLessThan(picked.ink.x, 0.1)
    }

    func testAerialFadingUsesTheDecodedDistanceAndGroundDimmingOnlyTouchesGrass() throws {
        var input = frame()
        input.config.aerial = 1
        input.config.aerialRange = SIMD2(0, 8)
        XCTAssertEqual(try first(input).glyph, 3)
        input.config.aerialRange = SIMD2(9, 20)
        input.config.groundDim = 1
        let near = try first(input)
        XCTAssertEqual(near.glyph, 6)
        for i in input.info.indices { input.info[i].y = AsciiNodeStyle.grass.rawValue }
        let grass = try first(input)
        XCTAssertEqual(grass.glyph, glyphs.grassStart + 1)
        XCTAssertLessThan(grass.paper.y, near.paper.y)
    }

    func testGlowReachesTheNeighbourWithoutChangingItsSurface() throws {
        var input = frame(gray: 0, cols: 2)
        input.config.edges = false
        for i in input.info.indices where i % 12 >= 6 {
            input.info[i].y = AsciiNodeStyle.glow.rawValue
            input.pixels[i * 4] = 255
        }
        let lit = cells.analyze(input, glyphs: glyphs)
        XCTAssertGreaterThan(try XCTUnwrap(lit.first).paper.x, 0)
        XCTAssertEqual(lit.last?.glyph, glyphs.ramp.count - 1)
        input.config.glow = 0
        XCTAssertEqual(try first(input).paper, .zero)
    }

    func testHeroRequiresAQuarterAndFineRequiresHalfInsideTheRectangle() throws {
        var input = frame()
        input.config.focus = 1
        input.fineLevel = 2
        input.fineRects = [F4(0, 0, 1, 1)]
        for i in 0..<11 { input.info[i].y = AsciiNodeStyle.heroDetail.rawValue }
        XCTAssertEqual(try first(input).glyph, 6)
        input.info[11].y = AsciiNodeStyle.heroDetail.rawValue
        XCTAssertEqual(try first(input).glyph, 8)
        for i in 12..<23 { input.info[i].y = AsciiNodeStyle.standardDetail.rawValue }
        XCTAssertEqual(try first(input).mode, 0)
        input.info[23].y = AsciiNodeStyle.standardDetail.rawValue
        XCTAssertEqual(try first(input).mode, 0.5)
        input.fineRects = []
        XCTAssertEqual(try first(input).mode, 0)
    }

    func testFineTilesArePackedByParentThenByRow() {
        var input = frame(.standardDetail, cols: 3)
        input.config.edges = false
        input.fineLevel = 2
        input.fineRects = [F4(2, 0, 3, 1), F4(0, 0, 1, 1)]
        let levels: [UInt8] = [0, 64, 128, 255]
        for i in input.info.indices {
            let x = i % input.width, y = i / input.width, tile = y / 4 * 2 + x % 6 / 3
            let gray = levels[x >= 12 ? 3 - tile : tile]
            for channel in 0..<3 { input.pixels[i * 4 + channel] = gray }
        }
        let parent = cells.analyze(input, glyphs: glyphs)
        XCTAssertEqual(parent.map(\.mode), [0.5, 0, 0.5])
        let children = cells.refine(input, glyphs: glyphs, parent: parent)
        XCTAssertEqual(children.map(\.glyph), [0, 3, 6, 9, 9, 6, 3, 0])
    }

    func testFineSilhouetteNeedsOnlyOneVote() {
        var input = frame(.standardDetail)
        input.config.edgeThreshold = 1
        input.fineLevel = 2
        input.fineRects = [F4(0, 0, 1, 1)]
        for i in input.depth.indices where i % 6 >= 3 { input.depth[i] = 1 }
        let parent = cells.analyze(input, glyphs: glyphs)
        XCTAssertEqual(parent.map(\.glyph), [6])
        let children = cells.refine(input, glyphs: glyphs, parent: parent)
        XCTAssertEqual(children.map(\.glyph), Array(repeating: glyphs.edgeStart, count: 4))
    }
}
