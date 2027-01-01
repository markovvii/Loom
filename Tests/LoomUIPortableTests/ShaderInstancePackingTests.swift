import XCTest
@_spi(LoomDesktop) @testable import LoomUI

final class ShaderInstancePackingTests: XCTestCase {
    func testGlyphSizesAndOffsetsAnUnsizedInstance() {
        let glyph = LoomAtlasCell(uv: [0, 0, 0.5, 1], size: (12, 16), offset: (3, -2))
        let atlas = LoomShaderAtlas()
        XCTAssertNil(atlas.cell(index: 0, glyph: nil))
        atlas.glyphCells = ["a": glyph]
        atlas.orderedCells = [glyph]
        XCTAssertEqual(atlas.cell(index: 0, glyph: nil), glyph)
        XCTAssertNil(atlas.cell(index: 1, glyph: nil))
        XCTAssertNil(atlas.cell(index: 0, glyph: "b"))
    }
}
