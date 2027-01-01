import AppKit
import CoreText
import Metal
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomDesktop) @testable import LoomUI

final class ShaderGlyphAtlasTests: XCTestCase {
    func testAdmission() {
        XCTAssertNotNil(LoomShaderTextureSpec(.record(["glyphs": .string("0123456789.,"), "size": .int(32), "weight": .string("semibold")])))
        XCTAssertNil(LoomShaderTextureSpec(.record(["glyphs": .string("")])))
        XCTAssertNil(LoomShaderTextureSpec(.record(["glyphs": .string("12"), "size": .int(900)])))
        XCTAssertNil(LoomShaderTextureSpec(.record(["glyphs": .string("12"), "asset": .string("x")])))
        XCTAssertNil(LoomShaderTextureSpec(.record(["glyphs": .string("12"), "grid": .list([.int(2), .int(1)])])))
        XCTAssertNil(LoomShaderTextureSpec(.record(["glyphs": .string("12"), "colour": .string("red")])))
        let many = String((0..<300).compactMap { UnicodeScalar(0x4E00 + $0).map(Character.init) })
        XCTAssertNil(LoomShaderTextureSpec(.record(["glyphs": .string(many)])))
        guard case let .glyphs(spec)? = LoomShaderTextureSpec(.record(["glyphs": .string("1121")]))?.source else { return XCTFail() }
        XCTAssertEqual(spec.glyphs, ["1", "2"])
    }

    func testLayoutCellsHoldEveryGlyphAtItsOrigin() throws {
        let font = NSFont.systemFont(ofSize: 30, weight: .bold)
        let keys = ["0", "1", "7", "g", "W", ","]
        let layout = try XCTUnwrap(LoomGlyphAtlasLayout(glyphs: keys, font: font, scale: 2))
        XCTAssertEqual(layout.pixelWidth, layout.columns * layout.cellPixels.width)
        XCTAssertEqual(layout.placements.count, 6)
        let g = layout.placements[try XCTUnwrap(layout.glyphs["g"])]
        XCTAssertEqual(g.size.0 * 2, Float(layout.cellPixels.width), accuracy: 0.001)
        let image = try XCTUnwrap(layout.render())
        XCTAssertEqual(image.width, layout.pixelWidth)
        let bytes = Array(try XCTUnwrap(image.dataProvider?.data) as Data)
        for (i, key) in keys.enumerated() {
            XCTAssertEqual(layout.glyphs[key], i)
            let c = i % layout.columns, r = i / layout.columns
            var ink = 0
            var edge = 0
            for y in 0..<layout.cellPixels.height {
                for x in 0..<layout.cellPixels.width {
                    let px = c * layout.cellPixels.width + x, py = r * layout.cellPixels.height + y
                    let a = bytes[py * image.bytesPerRow + px * 4 + 3]
                    if a > 0 { ink += 1 }
                    if a > 0 && (x == 0 || y == 0 || x == layout.cellPixels.width - 1 || y == layout.cellPixels.height - 1) { edge += 1 }
                }
            }
            XCTAssertGreaterThan(ink, 10, key)
            XCTAssertEqual(edge, 0, key)
        }
    }

    func testOutlineIndicesSkipEmptyPathsAndKeepTheLastOccurrence() throws {
        let font = NSFont.systemFont(ofSize: 24)
        let layout = try XCTUnwrap(LoomGlyphAtlasLayout(outlines: ["7", "", "2", "7"], font: font, scale: 2))
        XCTAssertEqual(layout.glyphs, ["7": 2, "2": 1])
        XCTAssertEqual(layout.placements.map(\.source), [0, 2, 3])
    }

    func testOutlineCellsAreTightAroundTheInkAndCentredOnTheAdvance() throws {
        let font = NSFont.systemFont(ofSize: 34, weight: .bold)
        XCTAssertNotNil(LoomShaderTextureSpec(.record(["glyphs": .string("12"), "outline": .bool(true)])))
        let layout = try XCTUnwrap(LoomGlyphAtlasLayout(outlines: ["1", "8", "."], font: font, scale: 2))
        for glyph in ["1", "8", "."] {
            let cell = layout.placements[try XCTUnwrap(layout.glyphs[glyph])]
            let outline = try XCTUnwrap(LoomGlyphAtlasLayout(outlines: [glyph], font: font, scale: 2)?.outlines.first)
            XCTAssertEqual(Double(cell.size.0), Double(outline.rect.width), accuracy: 0.001, glyph)
            XCTAssertEqual(Double(cell.size.1), Double(outline.rect.height), accuracy: 0.001, glyph)
            XCTAssertEqual(Double(cell.offset.0), Double(outline.rect.midX), accuracy: 0.001, glyph)
            let advance = (glyph as NSString).size(withAttributes: [.font: font]).width
            let ink = outline.path.boundingBoxOfPath
            XCTAssertTrue(outline.rect.contains(ink), glyph)
            XCTAssertLessThan(abs(ink.midX), advance / 2, glyph)
            XCTAssertLessThan(ink.maxY, 1, "the outline's origin is the baseline")
        }
        let image = try XCTUnwrap(layout.render())
        XCTAssertGreaterThan(Set(Array(try XCTUnwrap(image.dataProvider?.data) as Data)).count, 8)
    }

    #if DEBUG || LOOM_TEST_CLOCK
    @MainActor func testInstancedGlyphsMatchCoreText() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("atlas", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let document = try LoomCompiler.compile(#"""
        state digits = [["glyph": "7", "x": 4, "y": 30], ["glyph": "2", "x": 30, "y": 30]]
        MetalView("atlas", instances: digits, textures: [["glyphs": "0123456789", "size": 28, "weight": "bold", "filter": "nearest"]]).frame(width: 60, height: 40).id("target")
        """#, trust: .app)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 60, height: 40), trust: .app, rendersInitially: false)
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: view, framesPerSecond: 60))
        clock.advance()
        let state = try XCTUnwrap(view.mountedLayer("target")?.shader)
        let atlas = try XCTUnwrap(state.inputs?.bindings.first ?? nil)
        XCTAssertEqual(atlas.glyphs.count, 10)
        XCTAssertEqual(atlas.cells.count, 10)
        let scale = view.renderer.scale
        let width = Int(60 * scale), height = Int(40 * scale)
        let got = bytes(try state.picture())

        let font = LoomTheme.light.font(FontSpec(size: 28, weight: "bold"))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: LoomRasterSpace.sRGB, bitmapInfo: LoomBitmap.bgra))
        ctx.setShouldSmoothFonts(false)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.textMatrix = .identity
        ctx.scaleBy(x: scale, y: scale)
        for (glyph, x) in [("7", 4.0), ("2", 30.0)] {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: glyph, attributes: [.font: font, .foregroundColor: CGColor(gray: 1, alpha: 1)]))
            ctx.textPosition = CGPoint(x: x, y: 40 - 30)
            CTLineDraw(line, ctx)
        }
        let expected = Array(try XCTUnwrap(ctx.makeImage()?.dataProvider?.data) as Data)
        var worst = 0, ink = 0
        for i in stride(from: 3, to: expected.count, by: 4) {
            worst = max(worst, abs(Int(expected[i]) - Int(got[i])))
            if got[i] > 128 { ink += 1 }
        }
        XCTAssertGreaterThan(ink, 60)
        XCTAssertLessThanOrEqual(worst, 2)
    }

    @MainActor func testAGlyphWithItsOwnSizeFillsItsRectangle() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("atlas", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        let document = try LoomCompiler.compile(#"""
        MetalView("atlas", instances: [["glyph": "8", "x": 30, "y": 20, "width": 20, "height": 20]], textures: [["glyphs": "8", "size": 28, "weight": "bold"]])
            .frame(width: 60, height: 40).id("target")
        """#, trust: .app)
        let view = LoomView(document: document, frame: CGRect(x: 0, y: 0, width: 60, height: 40), trust: .app, rendersInitially: false)
        let clock = try XCTUnwrap(LoomTestAnimationClock(view: view, framesPerSecond: 60))
        clock.advance()
        let picture = try XCTUnwrap(view.mountedLayer("target")?.shader).picture(), scale = picture.width / 60, got = bytes(picture)
        let ink = (0 ..< picture.width * picture.height).filter { got[$0 * 4 + 3] > 0 }
        let columns = ink.map { $0 % picture.width / scale }, rows = ink.map { $0 / picture.width / scale }
        XCTAssertTrue(try 20 ..< 40 ~= XCTUnwrap(columns.min()) && 20 ..< 40 ~= XCTUnwrap(columns.max()))
        XCTAssertTrue(try 10 ..< 30 ~= XCTUnwrap(rows.min()) && 10 ..< 30 ~= XCTUnwrap(rows.max()))
    }

    @MainActor func testAShaderReadsTheBoxOfItsGlyph() throws {
        guard LoomShaders.isAvailable, LoomShaders.shared.pipeline("atlas", instances: true) != nil else { throw XCTSkip("Metal device and LoomUI shader library required") }
        var document = try LoomCompiler.compile(#"""
        shader box """
        LOOM_INSTANCE(box) {
            float4 box = instance.index < 1 ? instance.cellBox : instance.cellBox.zwxy;
            return half4(half2((box.xy + 64) / 128), 0, 1);
        }
        """
        MetalView("box", instances: [["glyph": "8", "x": 20, "y": 40], ["glyph": "8", "x": 60, "y": 40], ["glyph": "8", "x": 100, "y": 40, "width": 5]], textures: [["glyphs": "8", "size": 28]])
            .frame(width: 120, height: 60).id("target")
        """#, trust: .app)
        try LoomShaderBuild.embedLibrary(&document, file: "box.loom")
        let state = try ShadedPage(document, width: 120, height: 60).state
        let atlas = try XCTUnwrap(state.inputs?.binding(0))
        let cell = atlas.cells[try XCTUnwrap(atlas.glyphs["8"])]
        let picture = bytes(try state.picture())
        let edges = [cell.offset.0 - cell.size.0 / 2, cell.offset.1 - cell.size.1 / 2, cell.size.0, cell.size.1]
        for (index, center) in [20, 60].enumerated() {
            let at = ((40 + Int(cell.offset.1)) * 120 + center + Int(cell.offset.0)) * 4
            XCTAssertEqual(Float(picture[at]) / 255 * 128 - 64, edges[index * 2], accuracy: 1)
            XCTAssertEqual(Float(picture[at + 1]) / 255 * 128 - 64, edges[index * 2 + 1], accuracy: 1)
        }
        XCTAssertFalse((0 ..< 60).contains { row in (90 ..< 120).contains { picture[(row * 120 + $0) * 4 + 3] > 0 } }, "one given side is a size of its own")
    }
    #endif
}
