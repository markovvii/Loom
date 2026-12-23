@testable import Loom3D
import LoomCompiler
@testable import LoomCore
import LoomSIMD
import XCTest

final class PortableMaterial3DTests: XCTestCase {
    private static let source = """
    shader sides \"\"\"
    LOOM_MATERIAL(sides) {
        float3 tint = surface.local.x < 0 ? float3(1, 0, 0) : loom_color(u.args[0]).rgb;
        float facing = dot(surface.localNormal, float3(0, 0, 1));
        float3 axis = surface.model * float3(1, 0, 0);
        return half4(half3(tint * facing * axis.x), 1);
    }
    \"\"\"
    Scene3D(camera: .ortho(size: 4, position: [0, 0, 10], target: [0, 0, 0]), background: "#000000") {
        Mesh(geometry: ["positions": [-1, -1, 0, -0.2, -1, 0, -0.2, 1, 0, -1, 1, 0, 0.2, -1, 0, 1, -1, 0, 1, 1, 0, 0.2, 1, 0], "indices": [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7]])
            .material(.shader("sides", args: ["#00FF00"]))
    }.frame(width: 100, height: 100)
    """

    private func draw(_ trust: LoomTrust) throws -> SceneDriver3D {
        let document = try LoomCompiler.compile(Self.source, trust: trust)
        let runtime = LoomRuntime(document: document, trust: trust)
        _ = runtime.flush()
        var container: Element? = runtime.root.kind == .scene3D ? runtime.root : nil
        runtime.root.forEachDescendant { if $0.kind == .scene3D { container = $0 } }
        let scene = try XCTUnwrap(container)
        scene.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let driver = SceneDriver3D(trust: trust, materials: SceneDriver3D.materials(in: document))
        driver.sync(scene)
        XCTAssertTrue(driver.draw(width: 100, height: 100))
        return driver
    }

    private func pixel(_ driver: SceneDriver3D, _ x: Int, _ y: Int) -> SIMD4<UInt8> {
        let at = (y * driver.width + x) * 4
        return SIMD4(driver.pixels[at], driver.pixels[at + 1], driver.pixels[at + 2], driver.pixels[at + 3])
    }

    func testLoomShaderMaterialsShadeCustomGeometryOnTheCPUAtEveryTrust() throws {
        for trust in [LoomTrust.untrusted, .user, .app] {
            let driver = try draw(trust)
            XCTAssertEqual(pixel(driver, 35, 50), SIMD4(255, 0, 0, 255), "\(trust)")
            XCTAssertEqual(pixel(driver, 65, 50), SIMD4(0, 255, 0, 255), "\(trust)")
            XCTAssertEqual(pixel(driver, 5, 5), SIMD4(0, 0, 0, 255), "\(trust)")
        }
    }

    func testCustomGeometryIsValidatedAndCached() throws {
        XCTAssertNil(CustomMesh3D.data(.record(LoomRecord(["positions": .list([.int(0), .int(0)])]))))
        XCTAssertNil(CustomMesh3D.data(.record(LoomRecord(["positions": .list((0 ..< 9).map { .int($0) }), "indices": .list([.int(0), .int(1), .int(9)])]))))
        XCTAssertNil(CustomMesh3D.data(.record(LoomRecord(["positions": .list((0 ..< 9).map { .int($0) }), "normals": .list([.int(0)])]))))
        XCTAssertNil(CustomMesh3D.data(.record(LoomRecord(["positions": .list([.double(.infinity)] + (0 ..< 8).map { .int($0) })]))))
        let triangle = Value.record(LoomRecord(["positions": .list([0, 0, 0, 1, 0, 0, 0, 1, 0].map { .int($0) }), "colors": .list([1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 1, 1].map { .int($0) })]))
        let data = try XCTUnwrap(CustomMesh3D.data(triangle))
        XCTAssertEqual(data.triangles, 1)
        XCTAssertEqual(data.vertices[0].color, 0xFF00_00FF)
        XCTAssertEqual(MeshEntry.unpackedNormal(data.vertices[0].normal).z, 1, accuracy: 0.01)
        XCTAssertTrue(MeshLibrary.custom(triangle) === MeshLibrary.custom(triangle))
    }

    func testMeshGeometryTakesOnlyItsKeys() {
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D { Mesh(geometry: [\"points\": [1]]) }"))
    }
}
