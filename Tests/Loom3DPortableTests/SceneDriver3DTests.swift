@testable import Loom3D
import LoomCompiler
@testable import LoomCore
import LoomModelPayload
import LoomSIMD
import XCTest

final class SceneDriver3DTests: XCTestCase {
    private final class Stage {
        let runtime: LoomRuntime
        let driver: SceneDriver3D
        var ticks: [Double] = []
        private var container: Element?

        init(_ source: String, ticks: Bool = false, resolver: ((String) -> Model3DAsset?)? = nil) throws {
            runtime = LoomRuntime(document: try LoomCompiler.compile(source), trust: .app)
            var report: (Double) -> Void = { _ in }
            driver = SceneDriver3D(trust: .app, tick: ticks ? { report($0) } : nil)
            if let resolver { driver.scene.modelResolver = { name, _ in resolver(name) } }
            report = { [unowned self] in self.ticks.append($0) }
            sync()
        }

        func sync() {
            _ = runtime.flush()
            if runtime.root.kind == .scene3D { container = runtime.root }
            runtime.root.forEachDescendant { if $0.kind == .scene3D { self.container = $0 } }
            container?.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
            if let container { driver.sync(container) }
        }

        func draw() -> Bool { driver.draw(width: 100, height: 100) }

        func pixel(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
            let at = (y * driver.width + x) * 4
            return SIMD4(driver.pixels[at], driver.pixels[at + 1], driver.pixels[at + 2], driver.pixels[at + 3])
        }
    }

    private func scene(_ nodes: String, _ arguments: String = "camera: .ortho(size: 4, position: [0, 0, 10], target: [0, 0, 0]), background: \"#0000ff\"") -> String {
        "Scene3D(\(arguments)) { \(nodes) }.frame(width: 100, height: 100)"
    }

    private let red = SIMD4<UInt8>(255, 0, 0, 255), blue = SIMD4<UInt8>(0, 0, 255, 255)

    func testAStillSceneIsDrawnOnce() throws {
        let stage = try Stage(scene("Mesh(.box).material(.unlit(\"#ff0000\"))"))
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(50, 50), red)
        XCTAssertEqual(stage.pixel(10, 10), blue)
        XCTAssertFalse(stage.driver.wantsClock)
        stage.sync()
        XCTAssertFalse(stage.draw())
        XCTAssertTrue(stage.driver.draw(width: 50, height: 50))
    }

    func testAStateChangeDrawsAgainAndATweenRunsToItsEnd() throws {
        let stage = try Stage("state x = 0.0\n" + scene("Mesh(.box).material(.unlit(\"#ff0000\")).position([x, 0, 0]).animation(duration: 0.5, curve: \"linear\")"))
        XCTAssertTrue(stage.draw())
        stage.runtime.set("x", .double(1.4))
        stage.sync()
        stage.driver.advance(0)
        XCTAssertTrue(stage.driver.wantsClock)
        for _ in 0..<40 where stage.driver.wantsClock {
            stage.driver.advance(1 / 60)
            XCTAssertTrue(stage.draw())
        }
        XCTAssertFalse(stage.driver.wantsClock)
        XCTAssertEqual(stage.pixel(97, 50), SIMD4(128, 0, 128, 255))
        XCTAssertEqual(stage.pixel(85, 50), red)
        XCTAssertEqual(stage.pixel(50, 50), blue)
        XCTAssertFalse(stage.draw())
    }

    func testMotionWantsTheClockUnlessPaused() throws {
        let moving = "Mesh(.box).move([1, 0, 0]).material(.unlit(\"#ff0000\"))"
        let stage = try Stage(scene(moving))
        _ = stage.draw()
        XCTAssertTrue(stage.driver.wantsClock)
        for _ in 0..<15 { stage.driver.advance(0.1) }
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(87, 50), red)
        let paused = try Stage(scene(moving, "camera: .ortho(size: 4, position: [0, 0, 10]), paused: true"))
        _ = paused.draw()
        paused.driver.advance(0.1)
        XCTAssertFalse(paused.driver.wantsClock)
        XCTAssertFalse(paused.draw())
    }

    func testSwayInTheWindMovesANode() throws {
        let stage = try Stage(scene("Mesh(.box).size(2).material(.unlit(\"#ff0000\")).sway(wind: true)"))
        XCTAssertTrue(stage.draw())
        let first = stage.driver.pixels
        XCTAssertTrue(stage.driver.wantsClock)
        for _ in 0..<20 { stage.driver.advance(1 / 20) }
        XCTAssertTrue(stage.draw())
        XCTAssertNotEqual(stage.driver.pixels, first)
    }

    func testAKickStartsASwayThatComesToRest() throws {
        let stage = try Stage("state hits = 0\n" + scene("Mesh(.box).size(2).sway(wind: false, kick: hits)"))
        _ = stage.draw()
        stage.driver.advance(1 / 60)
        XCTAssertFalse(stage.driver.wantsClock)
        stage.runtime.set("hits", .int(1))
        stage.sync()
        XCTAssertTrue(stage.driver.wantsClock)
        for _ in 0..<600 where stage.driver.wantsClock { stage.driver.advance(1 / 60) }
        XCTAssertFalse(stage.driver.wantsClock)
    }

    func testTheWindOfTheSceneReachesSpringBones() throws {
        let asset = try Model3DAsset(id: "rig", payload: DemoRig3D.payload())
        let clip = try XCTUnwrap(asset.clips.first)
        func picture(_ fields: String) throws -> [UInt8] {
            let model = "Model(\"rig\").play(\"\(clip.name)\").springBones([\"scarf_1\", \"scarf_2\", \"scarf_3\", \"scarf_4\", \"scarf_5\"], wind: true)"
            let stage = try Stage(scene(model, "camera: .ortho(size: 2, position: [10, 1, 0], target: [0, 1, 0])\(fields)"), resolver: { _ in asset })
            for _ in 0..<30 { stage.driver.advance(1 / 30) }
            XCTAssertTrue(stage.draw())
            return stage.driver.pixels
        }
        XCTAssertNotEqual(try picture(", fields: [.wind(vector: [0, 0, -30])]"), try picture(""))
    }

    func testAShaderMaterialIsDrawnAsLambert() throws {
        func picture(_ material: String) throws -> [UInt8] {
            let stage = try Stage(scene("Light(.ambient, intensity: 0.4); Light(.directional, intensity: 0.5, direction: [0, 0, -1]); Mesh(.box).size(2).color(\"#e5484d\")\(material)"))
            XCTAssertTrue(stage.draw())
            return stage.driver.pixels
        }
        XCTAssertEqual(try picture(".material(.shader(\"shine\"))"), try picture(".material(.lambert(\"#e5484d\"))"))
    }

    func testTheFollowCameraEasesToItsNodeAndSettles() throws {
        let stage = try Stage("state x = 0.0\n" + scene("Mesh(.box).position([x, 0, 0]).material(.unlit(\"#ff0000\")).id(\"hero\")", "camera: .follow(\"hero\", offset: [0, 0, 10], smoothing: 0.1, size: 4)"))
        _ = stage.draw()
        XCTAssertFalse(stage.driver.wantsClock)
        stage.runtime.set("x", .double(2))
        stage.sync()
        _ = stage.draw()
        XCTAssertTrue(stage.driver.wantsClock)
        XCTAssertEqual(stage.pixel(50, 50).w, 0)
        for _ in 0..<120 where stage.driver.wantsClock {
            stage.driver.advance(1 / 60)
            _ = stage.draw()
        }
        XCTAssertFalse(stage.driver.wantsClock)
        XCTAssertEqual(stage.pixel(50, 50), red)
    }

    func testTicksCarryTheElapsedTime() throws {
        let stage = try Stage(scene("Mesh(.box)"), ticks: true)
        XCTAssertTrue(stage.driver.wantsClock)
        stage.driver.advance(0.02)
        stage.driver.advance(0.5)
        XCTAssertEqual(stage.ticks, [0.02, 0.1])
        let still = try Stage("state runs = false\n" + scene("Mesh(.box)", "camera: .ortho(size: 4, position: [0, 0, 10]), ticks: runs"), ticks: true)
        XCTAssertFalse(still.driver.wantsClock)
        still.driver.advance(0.05)
        XCTAssertEqual(still.ticks, [])
        still.runtime.set("runs", .bool(true))
        still.sync()
        still.driver.advance(0.03)
        XCTAssertEqual(still.ticks, [0.03])
    }

    func testReleaseGivesBackTheBuffersAndTheNextFrameDrawsAgain() throws {
        let stage = try Stage(scene("Mesh(.box).material(.unlit(\"#ff0000\"))"))
        _ = stage.draw()
        XCTAssertGreaterThan(stage.driver.bufferBytes, 40_000)
        stage.driver.release()
        XCTAssertLessThan(stage.driver.bufferBytes, 1000)
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(50, 50), red)
    }

    func testTapsNameTheNodeOrTheGround() throws {
        let stage = try Stage(scene("Mesh(.box).id(\"left\").position([-1, 0, 0]); Mesh(.box).id(\"right\").position([1, 0, 0]).hoverable(false)", "camera: .perspective(fov: 60, position: [0, 3, 6], target: [0, 0, 0])"))
        _ = stage.draw()
        XCTAssertEqual(stage.driver.tapArguments(at: CGPoint(x: 35, y: 50))?.first, .string("left"))
        XCTAssertEqual(stage.driver.tapArguments(at: CGPoint(x: 65, y: 50))?.first, .string("right"))
        let ground = try XCTUnwrap(stage.driver.tapArguments(at: CGPoint(x: 50, y: 50)))
        XCTAssertEqual(ground.first, .string(""))
        XCTAssertEqual(try XCTUnwrap(ground[3].asDouble), 0, accuracy: 0.01)
        XCTAssertNil(stage.driver.tapArguments(at: CGPoint(x: 50, y: 0)))
        XCTAssertEqual(stage.driver.hoverArguments(at: CGPoint(x: 35, y: 50)).first, .string("left"))
        XCTAssertEqual(stage.driver.hoverArguments(at: CGPoint(x: 65, y: 50)).first, .string(""))
    }

    func testVoxelsKeepTheirColorsAndHiddenNodesStayOut() throws {
        let voxels = "Voxels(palette: [\"r\": \"#ff0000\", \"g\": \"#00ff00\"], size: [2, 1, 1], data: \"rg\", scale: 1).material(.unlit(\"#ffffff\")).position([0, -0.5, 0])"
        let stage = try Stage(scene(voxels + "; Mesh(.box).size(4).visible(false)"))
        _ = stage.draw()
        XCTAssertEqual(stage.pixel(37, 50), red)
        XCTAssertEqual(stage.pixel(62, 50), SIMD4(0, 255, 0, 255))
    }

    func testNodesThatAreNotSupportedAreSkipped() throws {
        let stage = try Stage(scene("Mesh(.box).size(4).material(.glyphs(\"#ffffff\")); GlyphGrass(area: [4, 4], density: 4); Panel3D(width: 3) { Text(\"a\") }; Mesh(.box).material(.unlit(\"#ff0000\"))"))
        _ = stage.draw()
        XCTAssertEqual(stage.pixel(50, 50), red)
        XCTAssertEqual(stage.pixel(20, 20), blue)
    }

    func testTerrainOfBothStylesIsDrawnFromItsPackedTiles() throws {
        for style in ["smooth", "blocks"] {
            let stage = try Stage(scene("Terrain(size: [64, 64], cell: 0.25, style: .\(style))", "camera: .ortho(size: 8, position: [0, 20, 0.01], target: [0, 0, 0])"))
            XCTAssertTrue(stage.driver.wantsClock)
            stage.driver.finishTerrain(within: 20)
            XCTAssertFalse(stage.driver.wantsClock)
            XCTAssertTrue(stage.draw())
            for (x, y) in [(5, 5), (50, 50), (95, 95), (20, 80)] { XCTAssertEqual(stage.pixel(x, y).w, 255, style) }
            let tile = try XCTUnwrap(stage.driver.scene.nodes.first { $0.mesh != nil }?.mesh), data = try XCTUnwrap(tile.rasterData)
            XCTAssertEqual(data.triangles, tile.triangles)
            XCTAssertEqual(data.lo.y, tile.lo.y, accuracy: 0.001)
            XCTAssertEqual(data.hi.y, tile.hi.y, accuracy: 0.001)
        }
    }

    func testPackedTerrainTilesMatchTheirPlainMeshes() throws {
        for style in ["smooth", "blocks"] {
            let stage = try Stage(scene("Terrain(size: [32, 32], style: .\(style))"))
            stage.driver.finishTerrain(within: 20)
            let node = try XCTUnwrap(stage.driver.scene.terrains.first?.terrain), tile = try XCTUnwrap(node.chunks.first?.mesh?.rasterData)
            let plain = TerrainTile(node.grid, chunk: 0).mesh()
            XCTAssertEqual(tile.indices, plain.indices, style)
            XCTAssertEqual(tile.vertices.map(\.position), plain.vertices.map(\.position), style)
            XCTAssertEqual(tile.vertices.map(\.color), plain.vertices.map(\.color), style)
            XCTAssertEqual(tile.vertices.map(\.normal), plain.vertices.map(\.normal), style)
        }
    }

    func testASkinnedModelFollowsItsPose() throws {
        let asset = try Model3DAsset(id: "rig", payload: DemoRig3D.payload())
        let clip = try XCTUnwrap(asset.clips.first)
        let source = scene("Model(\"rig\").play(\"\(clip.name)\")", "camera: .ortho(size: 4, position: [0, 1, 10], target: [0, 1, 0])")
        let stage = try Stage(source, resolver: { $0 == "rig" ? asset : nil })
        XCTAssertTrue(stage.draw())
        XCTAssertTrue(stage.driver.wantsClock)
        let first = stage.driver.pixels
        XCTAssertTrue(first.contains { $0 != 0 })
        for _ in 0..<4 { stage.driver.advance(0.05) }
        XCTAssertTrue(stage.draw())
        XCTAssertNotEqual(stage.driver.pixels, first)
    }

    func testAModelShowsItsTextureTheRightWayUp() throws {
        let mesh = ModelPreviewPayload.Mesh(positions: [-1, -1, 0, 1, -1, 0, 1, 1, 0, -1, 1, 0], normals: [0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1],
                                            texcoords: [0, 0, 1, 0, 1, 1, 0, 1], indices: [0, 1, 2, 0, 2, 3], material: 0)
        let material = ModelPreviewPayload.Material(color: SIMD4(1, 1, 1, 1), metalness: 0, roughness: 1, texture: 0, lighting: .physicallyBased, isDoubleSided: false)
        let pixels = Data([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 0, 255, 255, 255, 255, 255])
        let payload = ModelPreviewPayload(meshes: [mesh], materials: [material], textures: [ModelPreviewPayload.Texture(width: 2, height: 2, pixels: pixels)])
        let asset = try Model3DAsset(id: "sign", payload: payload)
        let stage = try Stage(scene("Model(\"sign\").material(.unlit(\"#ffffff\"))"), resolver: { _ in asset })
        XCTAssertTrue(stage.draw())
        XCTAssertGreaterThan(stage.pixel(37, 37).x, 240)
        XCTAssertEqual(stage.pixel(62, 37).y, 255)
        XCTAssertLessThan(max(stage.pixel(37, 62).x, stage.pixel(37, 62).y, stage.pixel(37, 62).z), 12)
        XCTAssertGreaterThan(stage.pixel(62, 62).z, 240)
        XCTAssertEqual(stage.pixel(20, 50), blue)
    }

    func testATextureRepeatsAndIsFiltered() throws {
        let pixels = Data([255, 0, 0, 255, 0, 255, 0, 255])
        let texture = try XCTUnwrap(RasterTexture3D(ModelTexture3D(ModelPreviewPayload.Texture(width: 2, height: 1, pixels: pixels))))
        XCTAssertEqual(texture.sample(SIMD2(0.25, 0.5)), F4(1, 0, 0, 0))
        XCTAssertEqual(texture.sample(SIMD2(1.75, -3)), F4(0, 1, 0, 0))
        XCTAssertEqual(texture.sample(SIMD2(0.5, 0.5)), F4(0.5, 0.5, 0, 0))
        XCTAssertEqual(texture.sample(SIMD2(.nan, 0)), F4(1, 1, 1, 1))
    }
}
