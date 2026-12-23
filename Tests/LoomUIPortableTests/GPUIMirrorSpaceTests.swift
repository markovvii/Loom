import Foundation
import LoomGeometry
@testable import LoomUI
import XCTest

final class GPUIMirrorSpaceTests: XCTestCase {
    private func layer(_ change: (inout GPUILayerGeometry) -> Void = { _ in }) -> GPUILayerGeometry {
        var geometry = GPUILayerGeometry()
        geometry.bounds = CGRect(x: 0, y: 0, width: 100, height: 40)
        geometry.position = CGPoint(x: 70, y: 50)
        change(&geometry)
        return geometry
    }

    private func assertEqual(_ a: CGRect, _ b: CGRect, line: UInt = #line) {
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
            XCTAssertEqual(x, y, accuracy: 1e-9, line: line)
        }
    }

    func testAPlainLayerIsPlacedByItsAnchor() {
        let space = GPUIMirrorSpace(local: CGAffineTransform(scaleX: 2, y: 2), clip: .zero)
        let child = space.child(layer(), of: GPUILayerGeometry())
        assertEqual(child.space.rect(CGRect(x: 0, y: 0, width: 100, height: 40)), CGRect(x: 40, y: 60, width: 200, height: 80))
        XCTAssertFalse(child.facesAway)
        XCTAssertTrue(child.space.flipped)
    }

    func testScrollTranslationKeepsLocalCoordinatesStableAndPreciseOnLongLists() throws {
        let clip = CGRect(x: 10, y: 10, width: 180, height: 140)
        let row = CGRect(x: 12, y: 4_194_304.25, width: 60, height: 20)
        let start = GPUIMirrorSpace(local: CGAffineTransform(translationX: 10, y: 10 - 4_194_250), clip: clip)
        let pushed = try XCTUnwrap(start.scrolling(scale: 2))
        var next = start
        next.local.ty -= 0.5
        let shifted = try XCTUnwrap(next.scrolling(scale: 2))
        XCTAssertEqual(pushed.space.local, shifted.space.local)
        XCTAssertEqual(shifted.transform.ty, pushed.transform.ty - 0.5)
        for (original, wrapped) in [(start, pushed), (next, shifted)] {
            let rect = wrapped.space.rect(row)
            let displayed = CGFloat(Float(rect.minY) + Float(wrapped.transform.ty))
            XCTAssertEqual(displayed, original.rect(row).minY)
            assertEqual(wrapped.space.clip.applying(wrapped.transform), clip)
            XCTAssertEqual(wrapped.space.surface, wrapped.transform)
        }
    }

    func testScrollTranslationLeavesBounceAndTransformedOrUnalignedContentAlone() {
        let clip = CGRect(x: 10, y: 10, width: 180, height: 140)
        var space = GPUIMirrorSpace(local: CGAffineTransform(translationX: 10, y: 15), clip: clip)
        XCTAssertNil(space.scrolling(scale: 2))
        space.local.ty = -10.25
        XCTAssertNil(space.scrolling(scale: 2))
        space.local.ty = -10.5
        XCTAssertNil(space.scrolling(scale: 1))
        XCTAssertNotNil(space.scrolling(scale: 2))
        space.surface.tx = 1
        XCTAssertNil(space.scrolling(scale: 2))
        space.surface = .identity
        space.local.a = 2
        XCTAssertNil(space.scrolling(scale: 2))
    }

    func testAFlippedLayerTurnsItsContentOver() {
        let child = GPUIMirrorSpace(clip: .zero).child(layer { $0.isFlipped = true }, of: GPUILayerGeometry()).space
        XCTAssertFalse(child.flipped)
        assertEqual(child.rect(CGRect(x: 0, y: 0, width: 100, height: 10)), CGRect(x: 20, y: 60, width: 100, height: 10))
        XCTAssertTrue(GPUIMirrorSpace.isAligned(child.upright))
    }

    func testAffineAndProjectedPathsAgree() {
        let turned = LoomTransform3D(rotationAngle: 0.4, x: 0, y: 0, z: 1).scaledBy(x: 1.5, y: 0.5, z: 1)
        for flips in [false, true] {
            let own = layer { $0.transform = turned; $0.isFlipped = flips }
            let affine = GPUIMirrorSpace(clip: .zero).child(own, of: GPUILayerGeometry()).space.local
            var container = GPUILayerGeometry()
            container.isTransformLayer = true
            let below = GPUIMirrorSpace(clip: .zero).child(container, of: GPUILayerGeometry()).space
            XCTAssertNotNil(below.projection)
            let projected = below.child(own, of: GPUILayerGeometry()).space.local
            for (x, y) in [(affine.a, projected.a), (affine.b, projected.b), (affine.c, projected.c), (affine.d, projected.d), (affine.tx, projected.tx), (affine.ty, projected.ty)] {
                XCTAssertEqual(x, y, accuracy: 1e-9)
            }
        }
    }

    func testAOneSidedLayerTurnedAroundFacesAway() {
        for (angle, away) in [(0.2, false), (3.0, true)] {
            let own = layer { $0.transform = LoomTransform3D(rotationAngle: angle, x: 0, y: 1, z: 0); $0.isDoubleSided = false }
            XCTAssertEqual(GPUIMirrorSpace(clip: .zero).child(own, of: GPUILayerGeometry()).facesAway, away)
        }
    }

    func testPerspectiveOfTheParentShrinksADistantLayer() {
        var parent = GPUILayerGeometry()
        parent.bounds = CGRect(x: 0, y: 0, width: 140, height: 100)
        parent.sublayerTransform.m34 = -1 / 500
        let child = GPUIMirrorSpace(clip: .zero).child(layer { $0.zPosition = -500 }, of: parent).space
        assertEqual(child.rect(CGRect(x: 0, y: 0, width: 100, height: 40)), CGRect(x: 45, y: 40, width: 50, height: 20))
    }

    func testAnIdentityTransformIsNotStored() {
        var geometry = layer { $0.transform.m41 = 5; $0.sublayerTransform.m34 = 1 }
        XCTAssertFalse(geometry.transformIsIdentity || geometry.sublayerTransformIsIdentity)
        geometry.transform = .identity
        geometry.sublayerTransform = .identity
        XCTAssertTrue(geometry.transformIsIdentity && geometry.sublayerTransformIsIdentity)
    }
}
