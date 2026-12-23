@testable import Loom3D
import LoomCore
import XCTest

final class AsciiConfig3DTests: XCTestCase {
    func testFlagsDefaultsAndLimits() throws {
        XCTAssertNil(Ascii3DConfig(nil))
        XCTAssertNil(Ascii3DConfig(.bool(false)))
        XCTAssertNil(Ascii3DConfig(.record(["enabled": .bool(false)])))
        XCTAssertEqual(Ascii3DConfig(.bool(true)), Ascii3DConfig())
        let config = try XCTUnwrap(Ascii3DConfig(.record([
            "cell": .list([.int(1), .int(100)]), "stars": .double(1), "exposure": .double(.nan),
            "ramp": .string(String(repeating: "é", count: 30)), "water": .string("123456789"),
            "edgeGlyphs": .string("XYZ"), "fog": .list([.int(20), .int(10)]),
            "outline": .list([.string("#12345678"), .double(1.5)])
        ])))
        XCTAssertEqual(config.cell, SIMD2(4, 48))
        XCTAssertEqual(config.ramp.count, 24)
        XCTAssertEqual(config.water, "12345678")
        XCTAssertEqual(config.edgeGlyphs, Ascii3DConfig.defaultEdges)
        XCTAssertEqual(config.stars, 0.25)
        XCTAssertTrue(config.animatesWithoutNodes)
        XCTAssertEqual(config.exposure, 1)
        XCTAssertEqual(config.asciiAerialRange, SIMD2(20, 20.01))
        XCTAssertEqual(config.outline, 1)
        XCTAssertEqual(config.outlineColor, 0x78563412)
    }

    func testGlyphsKeepOrderAndEdgePositionsWhenASymbolIsMissing() {
        var config = Ascii3DConfig()
        config.ramp = "é🙂é##~"
        config.edgeGlyphs = "-🙂-~"
        config.water = "~~+~"
        config.grass = "X?"
        let set = AsciiGlyphSet(config: config) { "é~-+".contains($0) }
        XCTAssertEqual(String(set.ramp), "é~")
        XCTAssertEqual(String(set.edges), "- -~")
        XCTAssertEqual(String(set.water), "~+")
        XCTAssertEqual(String(set.grass), " ")
        XCTAssertEqual(String(set.stars), "+")
        XCTAssertEqual([set.edgeStart, set.waterStart, set.grassStart, set.starStart, set.quietStart], [2, 6, 8, 9, 10])
        XCTAssertEqual(String(set.all.suffix(3)), Ascii3DConfig.quietGlyphs)
    }

    func testEmptyFontKeepsAValidSlotInEveryRange() {
        let set = AsciiGlyphSet(config: Ascii3DConfig()) { _ in false }
        XCTAssertEqual(String(set.ramp), " ")
        XCTAssertEqual(String(set.edges), "    ")
        XCTAssertEqual(String(set.water + set.grass + set.stars), "   ")
        XCTAssertEqual(set.all.count, 11)
    }
}
