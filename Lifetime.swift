#if LOOM_PORTABLE
import Foundation
import LoomApp
import LoomCore
@testable import LoomUI
import XCTest

// Supplementary QA. Installed only after the repository's tests have run.
final class ShapeLifetimeWitnessTests: XCTestCase {
    private final class Witness {
        weak var owner: SimpleLayer?
        weak var child: SimpleLayer?
        weak var mask: SimpleLayer?
        weak var image: LoomPixelImage?
    }
    private let area = CGRect(x: 0, y: 0, width: 40, height: 40)

    @inline(never)
    private func render(_ host: SimpleLayer, gradient: Bool, scale: CGFloat) throws -> Witness {
        let mask: SimpleLayer
        if gradient {
            let fade = LoomGradientLayer()
            fade.colors = [.black, .clear]
            mask = fade
        } else {
            let shape = LoomEffects.shapeLayer(scale: scale)
            shape.path = try XCTUnwrap(LoomShapePath(data: "M40 20 C40 31.04569499661587 31.04569499661587 40 20 40 S0 31.04569499661587 0 20 S8.954305003384128 0 20 0 S40 8.954305003384128 40 20 Z"))
            mask = shape
        }
        mask.frame = area
        host.mask = mask
        let image = try XCTUnwrap(host.flattened(scale: scale, visible: area)?.image)
        let bytes = try XCTUnwrap(LoomBitmap.packedRows(image))
        let alpha = stride(from: 3, to: bytes.count, by: 4).map { bytes[$0] }
        XCTAssertGreaterThan(try XCTUnwrap(alpha.max()), 170)
        XCTAssertLessThan(try XCTUnwrap(alpha.min()), 85)
        XCTAssertTrue(host.flattened(scale: scale, visible: area)?.image === image)
        let witness = Witness()
        witness.owner = host
        witness.child = host.sublayers?.first
        witness.mask = mask
        witness.image = image
        return witness
    }

    @inline(never)
    private func roundTrip(_ gradient: Bool, scale: CGFloat, remove: Bool) throws -> Witness {
        let host = SimpleLayer(frame: area)
        let fill = SimpleLayer(frame: area)
        fill.backgroundColor = .white
        host.addSublayer(fill)
        let w = try render(host, gradient: gradient, scale: scale)
        XCTAssertTrue(w.owner === host)
        XCTAssertTrue(w.child === fill)
        XCTAssertNotNil(w.mask)
        XCTAssertNotNil(w.image)
        if remove {
            host.mask = nil
            XCTAssertNil(w.mask)
            XCTAssertNil(w.image)
        }
        withExtendedLifetime(host) {}
        return w
    }

    func testReleasingAnActualShapeOrGradientMaskDropsItsRaster() throws {
        for scale: CGFloat in [1, 2] {
            for gradient in [false, true] {
                for remove in [false, true] {
                    for _ in 0 ..< 64 {
                        let w = try roundTrip(gradient, scale: scale, remove: remove)
                        XCTAssertNil(w.owner)
                        XCTAssertNil(w.child)
                        XCTAssertNil(w.mask)
                        XCTAssertNil(w.image)
                    }
                    print("ARC 64 cycles at \(scale)x gradient=\(gradient) detachFirst=\(remove)")
                }
            }
        }
    }
}
#endif
