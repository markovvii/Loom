@testable import Loom3D
import LoomModelPayload
import LoomSIMD
import XCTest

final class AsciiBuffer3DTests: XCTestCase {
    private func view(eye: F3 = F3(0, 0, 8), width: Float = 4, height: Float = 4) -> SceneView3D {
        var view = SceneView3D()
        view.eye = eye
        view.ascii = true
        view.viewProj = M3D.ortho(halfWidth: width / 2, halfHeight: height / 2, near: 1, far: 17) * M3D.lookAt(eye: eye, target: .zero)
        return view
    }

    private func triangle(_ side: Float, _ z: Float) -> MeshData {
        var mesh = MeshData()
        mesh.vertices = [F3(-side, -side, z), F3(side, -side, z), F3(0, side, z)].map { Vertex3D($0, F3(0, 0, 1), 0xFFFF_FFFF) }
        mesh.indices = [0, 1, 2]
        return mesh
    }

    func testOneCenterSampleControlsColorDepthAndMetadata() {
        var view = SceneView3D()
        view.ascii = true
        view.eye = F3(0, 0, 8.25)
        view.background = 0x8000_00FF
        let raster = SceneRaster3D()
        let far = RasterSurface3D(material: 0, roughness: 0, metalness: 0)
        var near = far
        near.asciiStyle = 3
        let tiny = triangle(0.125, 0.25)
        for nearFirst in [false, true] {
            XCTAssertTrue(raster.begin(view, width: 1, height: 1))
            if nearFirst { raster.add(tiny, M3D.identity, color: 0xFF00_FF00, near, view) }
            raster.add(triangle(1, 0.75), M3D.identity, color: 0xFF00_00FF, far, view)
            if !nearFirst { raster.add(tiny, M3D.identity, color: 0xFF00_FF00, near, view) }
            raster.add(tiny, M3D.identity, color: 0xFFFF_0000, far, view)
            raster.finish()
            XCTAssertEqual(raster.pixels, [0, 255, 0, 255])
            XCTAssertEqual(raster.asciiDepth, [0.25])
            XCTAssertEqual(raster.asciiInfo, [SIMD4(128, 3, 0, 189)])
        }
        XCTAssertTrue(raster.begin(view, width: 1, height: 1))
        raster.finish()
        XCTAssertEqual(raster.pixels, [128, 0, 0, 255])
        XCTAssertEqual(raster.asciiDepth, [1])
        XCTAssertEqual(raster.asciiInfo, [SIMD4(255, 0, 0, 128)])
        view.ascii = false
        XCTAssertTrue(raster.begin(view, width: 1, height: 1))
        raster.add(tiny, M3D.identity, color: 0xFF00_FF00, near, view)
        raster.finish()
        XCTAssertEqual(raster.pixels, [128, 0, 0, 128])
    }

    func testPerspectiveCorrectDistanceAndNormalWithLinearScreenDepth() {
        var view = SceneView3D()
        view.ascii = true
        view.viewProj = M4(columns: (F4(1, 0, 0, 0), F4(0, 1, 0, 0), F4(0, 0, -1, -1), F4(0, 0, -1, 0)))
        var mesh = MeshData()
        mesh.vertices = [Vertex3D(F3(-2, -2, -2), F3(1, 0, 0), 0xFFFF_FFFF),
                         Vertex3D(F3(2, -2, -2), F3(1, 0, 0), 0xFFFF_FFFF),
                         Vertex3D(F3(0, 8, -8), F3(0, 1, 0), 0xFFFF_FFFF)]
        mesh.indices = [0, 1, 2]
        let raster = SceneRaster3D()
        XCTAssertTrue(raster.begin(view, width: 1, height: 1))
        raster.add(mesh, M3D.identity, color: 0xFFFF_FFFF, RasterSurface3D(material: 0, roughness: 0, metalness: 0), view)
        raster.finish()
        XCTAssertEqual(raster.asciiDepth, [0.6875])
        XCTAssertEqual(raster.asciiInfo, [SIMD4(73, 0, 0, 197)])
    }

    func testMeshesVoxelsAndDoubleSidedModelsShareNodeSets() throws {
        let mesh = ModelPreviewPayload.Mesh(positions: [-0.5, -0.5, 0, 0, 0.5, 0, 0.5, -0.5, 0],
                                            normals: [0, 0, 1, 0, 0, 1, 0, 0, 1], texcoords: [], indices: [0, 1, 2], material: 0)
        let material = ModelPreviewPayload.Material(color: F4(1, 1, 1, 1), metalness: 0, roughness: 1, texture: -1, lighting: .constant, isDoubleSided: true)
        let asset = try Model3DAsset(id: "asciiSign", payload: .init(meshes: [mesh], materials: [material], textures: []))
        let settings = "exposure: 0.75, fill: 0.5, edges: false, detail: 4, tint: \"#FF0000\", tintMix: 0.25"
        let stage = try SceneStage(nodes: """
            Model("asciiSign").position([1.25, 0, 0]).ascii(.water, fill: 0.25)
            Mesh(.box).position([-1.25, 0, 0]).material(.glyphs("#ffffff")).ascii(.hero, \(settings))
            Voxels(palette: ["r": "#ff0000"], size: [1, 1, 1], data: "r", scale: 1).position([0, -0.5, 0]).ascii(.glow, \(settings))
            """)
        stage.scene.modelResolver = { _, _ in asset }
        XCTAssertTrue(stage.scene.refreshPendingModels())
        stage.step(0)
        let raster = SceneRaster3D()
        XCTAssertTrue(raster.draw(stage.scene, view(), width: 64, height: 64))
        let row = 32 * 64
        let box = raster.asciiInfo[row + 12], voxel = raster.asciiInfo[row + 32], model = raster.asciiInfo[row + 52]
        XCTAssertEqual([box.y, voxel.y, model.y], [6, 3, 1])
        XCTAssertEqual([box.z, voxel.z, model.z], [1, 1, 2])
        XCTAssertEqual(model.w, 189)
        XCTAssertEqual(raster.asciiSets.count, 8)
        XCTAssertEqual(raster.asciiTints.count, 8)
        XCTAssertEqual(raster.asciiSets[1], F4(0.75, 0.5, 1, 4))
        XCTAssertEqual(raster.asciiTints[1], F4(AsciiColor.oklab(F3(1, 0, 0)), 0.25))
        XCTAssertEqual(raster.asciiSets[2], F4(1, 0.25, 0, 1))
        XCTAssertEqual(raster.asciiTints[2], .zero)
    }

    func testPackedTerrainStylesReachTheGBuffer() throws {
        for style in ["smooth", "blocks"] {
            let stage = try SceneStage(nodes: """
                Terrain(size: [32, 32], height: .flat(1), style: .\(style)).ascii(.grass, exposure: 0.5, edges: false)
                """)
            stage.step(0)
            let raster = SceneRaster3D()
            XCTAssertTrue(raster.draw(stage.scene, view(eye: F3(0, 8, 0)), width: 32, height: 32))
            let i = 16 * 32 + 16
            XCTAssertLessThan(raster.asciiDepth[i], 1)
            XCTAssertEqual(raster.asciiInfo[i].y, 2)
            XCTAssertEqual(raster.asciiInfo[i].z, 1)
            XCTAssertEqual(raster.asciiInfo[i].w, 230, accuracy: 1)
            XCTAssertEqual(raster.asciiSets[1], F4(0.5, 0, 1, 1))
        }
    }

    func testSetLimitAcrossBandsAndReleasingTheBuffers() throws {
        let fills = [1, 2, 3, 4, 5, 6, 7, 8, 2]
        let stage = try SceneStage(nodes: fills.enumerated().map { i, fill in
            "Mesh(.box).position([0, \(4 - i), 0]).ascii(.water, fill: 0.\(fill))"
        }.joined(separator: "\n"))
        stage.step(0)
        let raster = SceneRaster3D()
        var view = view(width: 1, height: 9)
        let width = 257, height = 279
        XCTAssertTrue(raster.draw(stage.scene, view, width: width, height: height))
        let centers = fills.indices.map { ($0 * 31 + 15) * width + width / 2 }
        XCTAssertEqual(centers.map { raster.asciiInfo[$0].z }, [1, 2, 3, 4, 5, 6, 7, 0, 2])
        XCTAssertEqual(raster.asciiInfo.last?.z, 2)
        XCTAssertEqual(raster.asciiDepth.last, 0.40625)
        XCTAssertGreaterThanOrEqual(raster.bytes, width * height * 12)
        XCTAssertTrue(raster.begin(view, width: width, height: height))
        raster.finish()
        XCTAssertTrue(raster.asciiDepth.allSatisfy { $0 == 1 })
        XCTAssertTrue(raster.asciiInfo.allSatisfy { $0 == SIMD4(255, 0, 0, 128) })
        XCTAssertEqual(raster.asciiSets, Array(repeating: AsciiNodeSets.defaults, count: 8))
        XCTAssertEqual(raster.asciiTints, Array(repeating: .zero, count: 8))
        view.ascii = false
        XCTAssertTrue(raster.draw(stage.scene, view, width: width, height: height))
        XCTAssertEqual(raster.asciiInfo.capacity + raster.asciiDepth.capacity + raster.asciiSets.capacity + raster.asciiTints.capacity, 0)
        view.ascii = true
        XCTAssertTrue(raster.draw(stage.scene, view, width: width, height: height))
        raster.release()
        XCTAssertEqual(raster.bytes, 0)
        XCTAssertTrue(raster.asciiDepth.isEmpty && raster.asciiInfo.isEmpty && raster.asciiSets.isEmpty && raster.asciiTints.isEmpty)
    }
}
