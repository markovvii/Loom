import LoomCore
@testable import LoomUI
import XCTest

final class ShaderTextureSpecTests: XCTestCase {
    typealias Spec = LoomShaderTextureSpec

    func testSamplerAndGrid() throws {
        for wrap in Spec.Wrap.allCases {
            let spec = try XCTUnwrap(Spec(.record(["asset": .string("tile"), "wrap": .string(wrap.rawValue),
                                                   "filter": .string("trilinear"), "grid": .list([.int(2), .int(3)])])))
            XCTAssertEqual(spec.wrap, wrap)
            XCTAssertTrue(spec.mipmapped)
        }
        XCTAssertEqual(Spec(.record(["asset": .string("tile"), "filter": .string("nearest")]))?.filter, .nearest)
        XCTAssertNil(Spec(.record(["asset": .string("tile"), "grid": .list([.int(0), .int(3)])])))
        XCTAssertNil(Spec(.record(["asset": .string("tile"), "grid": .list([.int(2), .int(257)])])))
        XCTAssertNil(Spec(.record(["element": .string("view"), "wrap": .string("unknown")])))
        XCTAssertNil(Spec(.record(["asset": .string("tile"), "filter": .string("unknown")])))
        XCTAssertNil(Spec(.record(["asset": .string("")])))
        XCTAssertNil(Spec(.record(["asset": .string(String(repeating: "a", count: 201))])))
    }

    func testValuesFitInFiniteFloatPixels() throws {
        func values(_ v: Double, filter: String = "linear") -> Spec? {
            Spec(.record(["values": .list([.double(v), .int(-2)]), "width": .int(2), "height": .int(1), "filter": .string(filter)]))
        }
        let spec = try XCTUnwrap(values(0.5))
        XCTAssertEqual(spec.source, .values([0.5, -2], 2, 1))
        XCTAssertEqual(spec.filter, .nearest)
        XCTAssertNotNil(values(Double(Float.greatestFiniteMagnitude)))
        for invalid in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude, -.greatestFiniteMagnitude] {
            XCTAssertNil(values(invalid))
        }
        XCTAssertNil(values(1, filter: "trilinear"))
        XCTAssertNil(Spec(.record(["values": .list([.int(1)]), "width": .int(1), "height": .int(2)])))
    }

    func testNoiseAndInputLimits() {
        let noise = Value.record(["noise": .int(7), "width": .int(4), "height": .int(2)])
        let glyphs = Value.record(["glyphs": .string("012")])
        XCTAssertEqual(Spec.list(.list([noise, glyphs]))?.first?.source, .noise(7, 4, 2))
        XCTAssertEqual(Spec.noise(seed: 7, count: 8), [61, 233, 156, 237, 12, 219, 92, 13])
        XCTAssertTrue(Spec.valid(2048, 512))
        XCTAssertFalse(Spec.valid(2049, 1))
        XCTAssertFalse(Spec.valid(1024, 1025))
        XCTAssertFalse(Spec.valid(0, 1))
        XCTAssertNil(Spec.list(.list([noise, glyphs, noise])))
        XCTAssertNil(Spec.list(.list([noise, .null])))
        XCTAssertNil(Spec(.record(["asset": .string("a"), "element": .string("b")])))
        XCTAssertNil(Spec(.record(["noise": .int(1), "width": .int(1), "height": .int(2), "filter": .string("trilinear")])))
        XCTAssertNil(Spec(.record(["glyphs": .string("012"), "filter": .string("trilinear")])))
        XCTAssertEqual(Set([Spec(noise)?.source, Spec(glyphs)?.source, Spec(noise)?.source]).count, 2)
    }

    func testBudgetReturnsOnRelease() throws {
        let start = LoomTextureReservation.allocated
        XCTAssertNil(LoomTextureReservation(width: 2048, height: 2048))
        do {
            let reservation = try XCTUnwrap(LoomTextureReservation(width: 24, height: 24, mipmapped: true))
            withExtendedLifetime(reservation) {
                XCTAssertEqual(LoomTextureReservation.allocated, start + 24 * 24 * 16 / 3)
            }
        }
        XCTAssertEqual(LoomTextureReservation.allocated, start)
    }
}
