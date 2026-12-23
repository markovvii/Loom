@testable import Loom3D
import LoomCompiler
@testable import LoomCore
import LoomModelPayload
import XCTest

final class DirectionalShadow3DTests: XCTestCase {
    private let driver = SceneDriver3D(trust: .app)

    private func stage(_ caster: String = "Mesh(.box).size([0.8, 1, 0.8]).position([boxX, 1, 0]).color(\"#e5484d\").castShadow(casts)") throws -> LoomRuntime {
        let document = try LoomCompiler.compile("""
        state sunX = 1.0
        state boxX = 0.0
        state shadowsOn = true
        state sunShadows = true
        state casts = true
        state receives = true
        state linearLight = false
        state strength = 0.65
        state ambient = 1.0
        Scene3D(camera: .ortho(size: 4, position: [0, 8, 0]), shadows: shadowsOn, linear: linearLight,
                shadowStrength: strength, shadowAmbient: ambient) {
            Light(.ambient, intensity: 0.2)
            Light(.directional, intensity: 0.9, direction: [sunX, -1, 0], shadow: sunShadows)
            Mesh(.plane).size([4, 1, 4]).material(.lambert("#ffffff")).castShadow(false).receiveShadow(receives)
            \(caster)
        }.frame(width: 100, height: 100)
        """)
        return LoomRuntime(document: document, trust: .app)
    }

    private func draw(_ runtime: LoomRuntime) throws {
        _ = runtime.flush()
        var scene = runtime.root.kind == .scene3D ? runtime.root : nil
        runtime.root.forEachDescendant { if $0.kind == .scene3D { scene = $0 } }
        let container = try XCTUnwrap(scene)
        container.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        driver.sync(container)
        XCTAssertTrue(driver.draw(width: 100, height: 100))
    }

    private func brightness(_ x: Int, _ y: Int = 50) -> Int {
        Int(driver.pixels[(y * driver.width + x) * 4])
    }

    func testReversingTheSunMovesTheShadowAcrossThePlane() throws {
        let runtime = try stage()
        try draw(runtime)
        let lit = brightness(25), shaded = brightness(75)
        XCTAssertGreaterThan(lit - shaded, 60)
        XCTAssertEqual(brightness(75, 35), lit, accuracy: 1)
        runtime.set("sunX", .double(-1))
        try draw(runtime)
        XCTAssertEqual(brightness(25), shaded, accuracy: 1)
        XCTAssertEqual(brightness(75), lit, accuracy: 1)
        XCTAssertFalse(driver.wantsClock)
        XCTAssertFalse(driver.draw(width: 100, height: 100))
    }

    func testShadowSwitchesClearTheShadowAndRestoreIt() throws {
        let runtime = try stage()
        try draw(runtime)
        let shaded = brightness(75)
        for flag in ["shadowsOn", "sunShadows", "casts", "receives", "linearLight"] {
            let offValue = flag == "linearLight"
            runtime.set(flag, .bool(offValue))
            try draw(runtime)
            XCTAssertEqual(brightness(75), brightness(25), accuracy: 1, flag)
            XCTAssertGreaterThan(brightness(75) - shaded, 60, flag)
            runtime.set(flag, .bool(!offValue))
            try draw(runtime)
            XCTAssertEqual(brightness(75), shaded, accuracy: 1, flag)
        }
    }

    func testStrengthAndAmbientAffectOnlyTheShadowOnThePlane() throws {
        let runtime = try stage()
        runtime.set("strength", .double(1))
        try draw(runtime)
        XCTAssertEqual(brightness(75), 51, accuracy: 1)
        let lit = brightness(25)
        runtime.set("ambient", .double(0.5))
        try draw(runtime)
        XCTAssertEqual(brightness(75), 26, accuracy: 1)
        XCTAssertEqual(brightness(25), lit)
    }

    func testAPlaneWithNoCastersNeedsNoDepthMap() throws {
        let runtime = try stage("")
        try draw(runtime)
        XCTAssertLessThan(driver.bufferBytes, 4 << 20)
        let image = driver.pixels
        runtime.set("shadowsOn", .bool(false))
        try draw(runtime)
        XCTAssertEqual(driver.pixels, image)
    }

    func testVisibleGeometryGetsTheTriangleBudgetBeforeOffscreenCasters() throws {
        driver.scene.limits.triangles = 12
        let runtime = LoomRuntime(document: try LoomCompiler.compile("""
        Scene3D(camera: .ortho(size: 4, position: [0, 0, 8])) {
            Mesh(.box).position([3, 0, 0])
            Mesh(.box).color("#ffffff")
        }.frame(width: 100, height: 100)
        """), trust: .app)
        try draw(runtime)
        XCTAssertGreaterThan(brightness(50), 90)
    }

    func testModelCardsCastTowardsTheLightInsteadOfTheCamera() throws {
        let mesh = ModelPreviewPayload.Mesh(positions: Array(repeating: [Float(0), 1, 0], count: 4).flatMap { $0 },
                                            normals: Array(repeating: [Float(0), 1, 0], count: 4).flatMap { $0 },
                                            texcoords: [], indices: [0, 1, 2, 0, 2, 3], material: 0,
                                            cards: [-0.4, -0.4, 0.4, -0.4, 0.4, 0.4, -0.4, 0.4])
        let material = ModelPreviewPayload.Material(color: SIMD4(1, 1, 1, 1), metalness: 0, roughness: 1, texture: -1, lighting: .constant, isDoubleSided: false)
        let asset = try Model3DAsset(id: "card", payload: ModelPreviewPayload(meshes: [mesh], materials: [material], textures: []))
        driver.scene.modelResolver = { _, _ in asset }
        try draw(stage("Model(\"card\")"))
        XCTAssertLessThan(brightness(87), brightness(25) - 60)
        XCTAssertEqual(brightness(92), brightness(25), accuracy: 1)
    }

    func testMovingTheBoxJustOutsideTheViewStillCastsOntoThePlane() throws {
        let runtime = try stage()
        try draw(runtime)
        let lit = brightness(10), shaded = brightness(75)
        runtime.set("boxX", .double(-2.6))
        try draw(runtime)
        XCTAssertLessThan(brightness(10), lit - 60)
        XCTAssertEqual(brightness(75), lit, accuracy: 1)
        XCTAssertEqual(brightness(10), shaded, accuracy: 1)
        driver.release()
        XCTAssertLessThan(driver.bufferBytes, 1000)
    }

    func testLookupsThatAgreeSkipTheFilterWithoutChangingIt() {
        let side = SceneShadows3D.mapSize
        let depth = (0..<side * side).map { i -> Float in
            let block = i / side / 5 * 31 + i % side / 7 * 17
            return Float(block % 4) / 4 + (block % 3 == 0 ? Float(i % 8) / 64 : 0)
        }
        var lit = 0, shaded = 0, mixed = 0
        for step in 0..<40_000 {
            let edge = step % 4 == 0
            let x = edge ? Float(step % 60) / 8 : Float(step * 37 % (side * 8)) / 8, y = Float(step * 101 % (side * 8)) / 8
            let z = Float(step % 9) / 8
            for (x, y) in [(x, y), (Float(side) - x, y), (y, x)] {
                let share = RasterShadow3D.filtered(depth, x, y, z)
                switch RasterShadow3D.evenly(depth, x - 1.25, y - 1.25, z) {
                case true?:
                    XCTAssertEqual(share, 1)
                    lit += 1
                case false?:
                    XCTAssertEqual(share, 0)
                    shaded += 1
                case nil:
                    mixed += 1
                }
            }
        }
        XCTAssertGreaterThan(min(lit, shaded, mixed), 1000)
    }
}
