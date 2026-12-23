@testable import Loom3D
@testable import LoomCore
import LoomSIMD
import XCTest

final class SceneRaster3DTests: XCTestCase {
    private typealias Pixel = SIMD4<UInt8>
    private static let red: UInt32 = 0xFF00_00FF
    private static let green: UInt32 = 0xFF00_FF00
    private static let white: UInt32 = 0xFFFF_FFFF

    private struct Random {
        var state: UInt64

        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 40) / Float(1 << 24)
        }

        mutating func signed(_ reach: Float) -> Float { (next() * 2 - 1) * reach }
    }

    private func view(ortho size: Float = 4, from eye: F3 = F3(0, 0, 10), to target: F3 = .zero, aspect: Float = 1) -> SceneView3D {
        var camera = SceneCamera3D()
        (camera.ortho, camera.size) = (true, size)
        return view(camera, from: eye, to: target, aspect: aspect)
    }

    private func perspective(fov: Float = 60, from eye: F3 = F3(0, 0, 5), to target: F3 = .zero, aspect: Float = 1) -> SceneView3D {
        var camera = SceneCamera3D()
        camera.fov = fov
        return view(camera, from: eye, to: target, aspect: aspect)
    }

    private func view(_ camera: SceneCamera3D, from eye: F3, to target: F3, aspect: Float) -> SceneView3D {
        var view = SceneView3D()
        view.viewProj = camera.projection(distance: simd_length(eye - target), aspect: aspect, fov: camera.fov) * M3D.lookAt(eye: eye, target: target)
        view.eye = eye
        return view
    }

    private func place(_ position: F3, _ size: F3 = F3(1, 1, 1), turn: F3 = .zero) -> M4 { M3D.trs(position, turn, size) }

    private func surface(_ kind: UInt8 = RasterSurface3D.unlit) -> RasterSurface3D { RasterSurface3D(material: kind, roughness: 128, metalness: 0) }

    private func triangle(_ a: F3, _ b: F3, _ c: F3, _ color: UInt32 = white) -> MeshData {
        var mesh = MeshData()
        let normal = F3(0, 0, 1)
        mesh.vertices = [Vertex3D(a, normal, color), Vertex3D(b, normal, color), Vertex3D(c, normal, color)]
        mesh.indices = [0, 1, 2]
        return mesh
    }

    private func draw(_ view: SceneView3D, width: Int = 64, height: Int = 64, _ fill: (SceneRaster3D) -> Void) -> SceneRaster3D {
        let raster = SceneRaster3D()
        XCTAssertTrue(raster.begin(view, width: width, height: height))
        fill(raster)
        raster.finish()
        XCTAssertEqual(raster.pixels.count, width * height * 4)
        return raster
    }

    private func pixel(_ raster: SceneRaster3D, _ x: Int, _ y: Int) -> Pixel {
        let at = (y * raster.width + x) * 4
        return Pixel(raster.pixels[at], raster.pixels[at + 1], raster.pixels[at + 2], raster.pixels[at + 3])
    }

    private func covered(_ raster: SceneRaster3D) -> Double {
        stride(from: 3, to: raster.pixels.count, by: 4).reduce(0) { $0 + Double(raster.pixels[$1]) } / 255
    }

    func testABoxFromTheFrontCoversItsSquareAndKeepsTheBackgroundClear() {
        let view = view()
        let raster = draw(view) { $0.add(Primitives.box(), self.place(.zero, F3(2, 2, 2)), color: Self.red, self.surface(), view) }
        XCTAssertEqual(pixel(raster, 32, 32), Pixel(255, 0, 0, 255))
        XCTAssertEqual(pixel(raster, 16, 16), Pixel(255, 0, 0, 255))
        XCTAssertEqual(pixel(raster, 47, 47), Pixel(255, 0, 0, 255))
        for (x, y) in [(15, 32), (48, 32), (32, 15), (32, 48), (0, 0)] { XCTAssertEqual(pixel(raster, x, y), Pixel(0, 0, 0, 0)) }
        XCTAssertEqual(covered(raster), 1024)
    }

    func testTheOrthographicSizeIsTheVisibleHeightWhateverTheAspect() {
        for (size, side) in [(Float(4), 32), (8, 16), (16, 8)] {
            let view = view(ortho: size, aspect: 2)
            let raster = draw(view, width: 256, height: 128) { $0.add(Primitives.box(), self.place(.zero), color: Self.red, self.surface(), view) }
            XCTAssertEqual(covered(raster), Double(side * side))
        }
    }

    func testAPerspectiveBoxShrinksWithItsDistance() {
        let view = perspective(fov: 90, from: F3(0, 0, 0), to: F3(0, 0, -1))
        for (distance, side) in [(Float(2), 32.0), (4, 16), (8, 8)] {
            let raster = draw(view) { $0.add(Primitives.box(), self.place(F3(0, 0, -distance - 1), F3(2, 2, 2)), color: Self.red, self.surface(), view) }
            XCTAssertEqual(covered(raster), side * side, accuracy: side * 0.1)
        }
    }

    func testTheNearerOfTwoBoxesWinsInEitherOrder() {
        let view = view(), near = place(F3(0.5, 0, 2)), far = place(F3(0, 0, -2), F3(2, 2, 1))
        for nearFirst in [true, false] {
            let raster = draw(view) { raster in
                let boxes = [(near, Self.green), (far, Self.red)]
                for (instance, color) in nearFirst ? boxes : boxes.reversed() { raster.add(Primitives.box(), instance, color: color, self.surface(), view) }
            }
            XCTAssertEqual(pixel(raster, 40, 32), Pixel(0, 255, 0, 255))
            XCTAssertEqual(pixel(raster, 20, 32), Pixel(255, 0, 0, 255))
            XCTAssertEqual(pixel(raster, 40, 18), Pixel(255, 0, 0, 255))
        }
    }

    func testCrossingTrianglesAreSortedPerSample() {
        let view = view()
        let raster = draw(view) {
            $0.add(self.triangle(F3(-2, -2, -1), F3(2, -2, 1), F3(0, 2, 0)), M3D.identity, color: Self.red, self.surface(), view)
            $0.add(self.triangle(F3(-2, -2, 1), F3(2, -2, -1), F3(0, 2, 0)), M3D.identity, color: Self.green, self.surface(), view)
        }
        XCTAssertEqual(pixel(raster, 20, 50), Pixel(0, 255, 0, 255))
        XCTAssertEqual(pixel(raster, 44, 50), Pixel(255, 0, 0, 255))
    }

    func testAPlaneThroughTheCameraIsCutAtTheNearPlane() {
        let view = perspective(from: F3(0, 1, 0), to: F3(0, 1, -5))
        let raster = draw(view) { $0.add(Primitives.plane(), self.place(.zero, F3(200, 1, 200)), color: Self.green, self.surface(), view) }
        for x in stride(from: 0, to: 64, by: 7) {
            XCTAssertEqual(pixel(raster, x, 63), Pixel(0, 255, 0, 255))
            XCTAssertEqual(pixel(raster, x, 36), Pixel(0, 255, 0, 255))
            XCTAssertEqual(pixel(raster, x, 28), Pixel(0, 0, 0, 0))
        }
        let behind = draw(view) { $0.add(Primitives.box(), self.place(F3(0, 1, 5)), color: Self.red, self.surface(), view) }
        XCTAssertEqual(covered(behind), 0)
    }

    func testNothingIsDrawnBeforeTheNearPlane() {
        let view = perspective(fov: 90, from: F3(0, 0, 0), to: F3(0, 0, -5))
        func share(_ a: Float, _ b: Float) -> Double {
            let raster = draw(view) {
                $0.add(self.triangle(F3(-0.3, -0.3, -a), F3(0.3, -0.3, -a), F3(0.3, 0.3, -b)), M3D.identity, color: Self.red, self.surface(), view)
                $0.add(self.triangle(F3(-0.3, -0.3, -a), F3(0.3, 0.3, -b), F3(-0.3, 0.3, -b)), M3D.identity, color: Self.red, self.surface(), view)
            }
            return covered(raster) / 4096
        }
        XCTAssertEqual(share(0.09, 0.09), 0)
        XCTAssertEqual(share(0.11, 0.11), 1)
        XCTAssertEqual(share(0, 0.2), 0.5, accuracy: 0.02)
    }

    func testNothingIsDrawnBehindTheFarPlane() {
        let view = view()
        XCTAssertGreaterThan(covered(draw(view) { $0.add(Primitives.box(), self.place(F3(0, 0, -129)), color: Self.red, self.surface(), view) }), 0)
        XCTAssertEqual(covered(draw(view) { $0.add(Primitives.box(), self.place(F3(0, 0, -131)), color: Self.red, self.surface(), view) }), 0)
    }

    func testBackFacesAreCulledUnlessTheMaterialIsDoubleSided() {
        let view = view(), back = triangle(F3(-1, -1, 0), F3(0, 1, 0), F3(1, -1, 0))
        XCTAssertEqual(covered(draw(view) { $0.add(back, M3D.identity, color: Self.red, self.surface(), view) }), 0)
        var open = surface(1)
        (open.culls, open.flipsBack) = (false, true)
        var lit = view
        lit.lighting = SceneLighting3D([light(.directional, direction: F3(0, 0, -1))])
        let raster = draw(lit) { $0.add(back, M3D.identity, color: Self.red, open, lit) }
        XCTAssertEqual(covered(raster), 512, accuracy: 8)
        XCTAssertEqual(pixel(raster, 32, 32), Pixel(0, 0, 0, 255))
    }

    private func light(_ kind: Node3D.LightKind, color: F3 = F3(1, 1, 1), intensity: Float = 1, direction: F3 = F3(0, -1, 0), at: F3 = .zero, range: Float = 8) -> Node3D {
        let node = Node3D(Element(node: 0, kind: .rect, scope: .empty))
        (node.kind, node.lightKind, node.lightColor, node.intensity, node.direction, node.range) = (.light, kind, color, intensity, direction, range)
        node.world = place(at)
        return node
    }

    private func brightness(_ lights: [Node3D], normalTurn: F3 = .zero, kind: UInt8 = 1, fog: (Float, Float)? = nil, from eye: F3 = F3(0, 0, 10)) -> Pixel {
        var view = view(from: eye)
        view.lighting = SceneLighting3D(lights)
        if let fog { (view.fog, view.fogColor) = ((fog.0, fog.1), F3(0, 0, 1)) }
        let raster = draw(view) { $0.add(Primitives.box(), self.place(.zero, F3(2, 2, 2), turn: normalTurn), color: Self.white, self.surface(kind), view) }
        return pixel(raster, 32, 32)
    }

    func testTheSunLightsTheSideItShinesOn() {
        XCTAssertEqual(brightness([light(.directional, direction: F3(0, 0, -1))]), Pixel(255, 255, 255, 255))
        XCTAssertEqual(brightness([light(.directional, direction: F3(0, 0, 1))]), Pixel(0, 0, 0, 255))
        XCTAssertEqual(brightness([light(.directional, direction: F3(0.6, 0, -0.8))]).x, 204)
        XCTAssertEqual(brightness([light(.directional, color: F3(1, 0.5, 0), direction: F3(0, 0, -1))]), Pixel(255, 128, 0, 255))
    }

    func testAmbientLightIsWeakerOnSidesThanOnTop() {
        XCTAssertEqual(brightness([light(.ambient, intensity: 0.5)]).x, 102)
        XCTAssertEqual(brightness([light(.ambient, intensity: 0.5)], normalTurn: F3(0, 0, 0), from: F3(0, 10, 0.001)).x, 128)
    }

    func testAPointLightFadesWithTheSquareOfItsRemainingRange() {
        XCTAssertEqual(brightness([light(.point, at: F3(0, 0, 3), range: 4)]).x, 64, accuracy: 1)
        XCTAssertEqual(brightness([light(.point, at: F3(0, 0, 3), range: 2)]).x, 0)
        XCTAssertEqual(brightness([light(.point, at: F3(0, 0, -3), range: 8)]).x, 0)
    }

    func testOnlyFourPointLightsCount() {
        let lights = (0..<6).map { _ in light(.point, intensity: 0.1, at: F3(0, 0, 11), range: 100) }
        XCTAssertEqual(SceneLighting3D(lights).points, 4)
        XCTAssertEqual(brightness(lights).x, brightness(Array(lights.prefix(4))).x)
    }

    func testAPictureDrawnAgainWithTheSameBuffersIsTheSame() {
        var view = perspective(from: F3(1, 2, 5))
        view.lighting = SceneLighting3D([light(.directional, direction: F3(-0.4, -1, -0.5)), light(.ambient, intensity: 0.4), light(.point, at: F3(2, 2, 2))])
        view.background = 0xFF40_2010
        func fill(_ raster: SceneRaster3D) {
            for kind: UInt8 in 0...2 { raster.add(Primitives.sphere(), place(F3(Float(kind) - 1, 0, 0), F3(1.5, 1.5, 1.5)), color: Self.red, surface(kind), view) }
            raster.add(Primitives.plane(), place(F3(0, -1, 0), F3(200, 1, 200)), color: Self.green, surface(1), view)
        }
        for fog in [nil, (Float(3), Float(9))] {
            view.fog = fog
            let fresh = draw(view, fill), used = draw(self.view()) { $0.add(Primitives.box(), self.place(.zero, F3(3, 3, 3)), color: Self.white, self.surface(), self.view()) }
            XCTAssertTrue(used.begin(view, width: 64, height: 64))
            fill(used)
            used.finish()
            XCTAssertEqual(used.pixels, fresh.pixels)
        }
    }

    func testARoughMetalReflectsByTheFormulaOfTheMetalShader() {
        let sun = light(.directional, direction: F3(0, 0, -1))
        var view = view()
        view.lighting = SceneLighting3D([sun, light(.ambient, intensity: 0.2)])
        let surface = RasterSurface3D(material: 2, roughness: 204, metalness: 255)
        let raster = draw(view) { $0.add(Primitives.box(), self.place(.zero, F3(2, 2, 2)), color: 0xFF00_0080, surface, view) }
        let base = Float(128) / 255, shine = exp2(Float(3))
        let expected = base * ((shine + 8) / 25 + 0.2 * 0.5)
        XCTAssertEqual(Float(pixel(raster, 32, 32).x), expected * 255, accuracy: 2)
    }

    func testFogReachesItsColorAtTheFarDistance() {
        XCTAssertEqual(brightness([], kind: 0, fog: (20, 30)), Pixel(255, 255, 255, 255))
        let half = brightness([], kind: 0, fog: (4, 14))
        XCTAssertEqual(half.x, 128, accuracy: 1)
        XCTAssertEqual(half.z, 255)
        XCTAssertEqual(brightness([], kind: 0, fog: (2, 8)), Pixel(0, 0, 255, 255))
    }

    func testABackgroundWithAlphaIsPremultipliedAndEdgesAreSmooth() {
        var view = view()
        view.background = 0x8000_00FF
        let raster = draw(view) { $0.add(Primitives.box(), self.place(F3(0.03, 0, 0), F3(2, 2, 2)), color: Self.green, self.surface(), view) }
        XCTAssertEqual(pixel(raster, 0, 0), Pixel(128, 0, 0, 128))
        XCTAssertEqual(pixel(raster, 32, 32), Pixel(0, 255, 0, 255))
        XCTAssertEqual(pixel(raster, 16, 32), Pixel(64, 128, 0, 192))
    }

    func testDegenerateHugeAndInvalidTrianglesAreSafe() {
        let view = perspective(from: F3(0, 0, 5))
        let empty = draw(view) { raster in
            for mesh in [self.triangle(.zero, .zero, .zero), self.triangle(F3(-1, 0, 0), .zero, F3(1, 0, 0)),
                         self.triangle(F3(.nan, 0, 0), F3(1, 0, 0), F3(0, 1, 0)), self.triangle(F3(0, .infinity, 0), F3(-1, 0, 0), F3(1, 0, 0))] {
                raster.add(mesh, M3D.identity, color: Self.red, self.surface(), view)
            }
            raster.add(Primitives.box(), M3D.trs(F3(.nan, 0, 0), .zero, F3(1, 1, 1)), color: Self.red, self.surface(), view)
            var broken = self.triangle(F3(-1, -1, 0), F3(1, -1, 0), F3(0, 1, 0))
            broken.indices = [0, 1, 9, 0, 1]
            raster.add(broken, M3D.identity, color: Self.red, self.surface(), view)
        }
        XCTAssertEqual(covered(empty), 0)
        for reach in [Float(1e2), 1e5, 1e8] {
            let huge = draw(view) { $0.add(self.triangle(F3(-reach, -reach, 0), F3(reach, -reach, 0), F3(0, reach, 0)), M3D.identity, color: Self.red, self.surface(), view) }
            XCTAssertEqual(covered(huge), 4096, "\(reach)")
        }
        var lit = view
        lit.lighting = SceneLighting3D([light(.directional, direction: F3(0, 0, -1)), light(.point, at: F3(0, 0, 1))])
        lit.fog = (1, 1)
        for kind: UInt8 in 0...2 {
            for reach in [Float(1e18), 1e30, 1e37] {
                let vast = draw(lit) { $0.add(self.triangle(F3(-reach, -reach, 0), F3(reach, -reach, 0), F3(0, reach, -reach)), M3D.identity, color: Self.red, self.surface(kind), lit) }
                XCTAssertEqual(vast.pixels.count, 64 * 64 * 4)
            }
        }
    }

    func testEmptyAndOversizedPicturesAreRefused() {
        let raster = SceneRaster3D()
        for (width, height) in [(0, 10), (10, 0), (-1, 5), (SceneRaster3D.maxSide + 1, 1)] { XCTAssertFalse(raster.begin(view(), width: width, height: height)) }
        XCTAssertEqual(covered(draw(view(), width: 1, height: 1) { _ in }), 0)
    }

    func testNeighbouringTrianglesNeitherOverlapNorLeaveAGap() {
        let view = perspective(fov: 70, from: F3(1, 3, 4))
        var mesh = Primitives.cardGrid(16)
        for i in mesh.indices.indices { mesh.vertices[Int(mesh.indices[i])].color = Self.white }
        var random = Random(state: 11)
        for _ in 0..<8 {
            let raster = draw(view, width: 160, height: 160) {
                $0.add(mesh, self.place(F3(0, 0, 1), F3(60, 60, 1), turn: F3(random.signed(20) - 20, random.signed(20), random.signed(90))), color: Self.white, self.surface(), view)
            }
            for y in 40..<120 { for x in 40..<120 where pixel(raster, x, y).w != 255 { return XCTFail("a gap at \(x), \(y)") } }
        }
    }

    func testSmallAndLargePicturesAgreeOnEveryLane() {
        let view = perspective(from: F3(1, 2, 5))
        func scene(_ side: Int) -> SceneRaster3D {
            draw(view, width: side, height: side) { $0.add(Primitives.sphere(), self.place(.zero, F3(3, 3, 3)), color: Self.red, self.surface(1), view) }
        }
        let first = scene(400), second = scene(400)
        XCTAssertEqual(first.pixels, second.pixels)
        XCTAssertEqual(covered(first) / 160_000, covered(scene(100)) / 10_000, accuracy: 0.001)
    }

    private func cast(_ origin: SIMD3<Double>, _ direction: SIMD3<Double>, _ a: F3, _ b: F3, _ c: F3) -> Double? {
        let p = SIMD3<Double>(a), e = SIMD3<Double>(b) - p, f = SIMD3<Double>(c) - p, side = simd_cross(direction, f), scale = simd_dot(e, side)
        guard scale > 1e-12 else { return nil }
        let from = origin - p, u = simd_dot(from, side) / scale, turn = simd_cross(from, e), v = simd_dot(direction, turn) / scale
        guard u >= 0, v >= 0, u + v <= 1 else { return nil }
        let distance = simd_dot(f, turn) / scale
        return distance >= 0 && distance <= 1 ? distance : nil
    }

    func testRandomTrianglesMatchARayCaster() {
        let side = 48, eye = F3(0, 0, 4), view = perspective(from: eye)
        let samples: [(Float, Float)] = [(0.375, 0.125), (0.875, 0.375), (0.125, 0.625), (0.625, 0.875)]
        let inverse = view.viewProj.inverse
        var random = Random(state: 7), differing = 0, solid = 0
        for _ in 0..<12 {
            let triangles = (0..<20).map { _ -> (a: F3, b: F3, c: F3, color: UInt32) in
                func corner() -> F3 { F3(random.signed(3), random.signed(3), random.signed(4)) }
                return (corner(), corner(), corner(), 0xFF00_0000 | UInt32(random.next() * 16_777_215))
            }
            let raster = draw(view, width: side, height: side) { raster in
                for t in triangles { raster.add(self.triangle(t.a, t.b, t.c), M3D.identity, color: t.color, self.surface(), view) }
            }
            for y in 0..<side {
                for x in 0..<side {
                    var sum = SIMD4<Int>(repeating: 0)
                    for (dx, dy) in samples {
                        let at = SIMD2((Float(x) + dx) / Float(side) * 2 - 1, 1 - (Float(y) + dy) / Float(side) * 2)
                        let near = inverse * F4(at.x, at.y, 0, 1), far = inverse * F4(at.x, at.y, 1, 1)
                        let start = SIMD3<Double>(F3(near.x, near.y, near.z) / near.w), end = SIMD3<Double>(F3(far.x, far.y, far.z) / far.w)
                        let hit = triangles.compactMap { t in self.cast(start, end - start, t.a, t.b, t.c).map { ($0, t.color) } }.min { $0.0 < $1.0 }
                        if let color = hit?.1 { sum &+= SIMD4(Int(color & 255), Int(color >> 8 & 255), Int(color >> 16 & 255), 255) }
                    }
                    let drawn = SIMD4<Int>(truncatingIfNeeded: pixel(raster, x, y)), error = drawn &* 4 &- sum
                    if sum.w > 0 { solid += 1 }
                    if max(error.max(), 0 &- error.min()) > 8 { differing += 1 }
                }
            }
        }
        XCTAssertGreaterThan(solid, 12_000)
        XCTAssertLessThan(Double(differing) / Double(solid), 0.01)
    }
}
