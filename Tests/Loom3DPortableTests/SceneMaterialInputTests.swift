@testable import Loom3D
import LoomCompiler
@testable import LoomCore
import class LoomUI.LoomTextureReservation
import XCTest

final class SceneMaterialInputTests: XCTestCase {
    private final class Stage {
        let runtime: LoomRuntime
        let driver: SceneDriver3D
        var image: SceneSprite3D?

        init(_ nodes: String, trust: LoomTrust = .app) throws {
            let source = #"""
            state effect = false
            state custom = false
            shader channels """
            LOOM_MATERIAL(channels) {
                half4 a = inputs.sample0(float2(0.375 + u.args[0].x, 0.5));
                half4 b = inputs.sample1(float2(0.625, 0.75));
                return half4(a.r, a.g + b.r, a.b, 1);
            }
            """
            Scene3D(camera: .ortho(size: 4, position: [0, 0, 10], target: [0, 0, 0]), shadows: false, paused: true) {
                \#(nodes)
            }.ascii(effect, cell: [8, 8], ramp: "#").frame(width: 64, height: 64)
            """#
            let document = try LoomCompiler.compile(source, trust: trust)
            runtime = LoomRuntime(document: document, trust: trust)
            driver = SceneDriver3D(trust: trust, materials: SceneDriver3D.materials(in: document))
            try sync()
        }

        func sync() throws {
            _ = runtime.flush()
            var container = runtime.root.kind == .scene3D ? runtime.root : nil
            runtime.root.forEachDescendant { if $0.kind == .scene3D { container = $0 } }
            let scene = try XCTUnwrap(container)
            scene.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
            driver.sync(scene)
        }

        func draw() -> Bool {
            driver.draw(width: 64, height: 64) { name in
                XCTAssertEqual(name, "pair")
                return self.image
            }
        }

        func pixel(_ x: Int = 32) -> SIMD4<UInt8> {
            let i = (32 * driver.width + x) * 4, p = driver.pixels
            guard p.indices.contains(i + 3) else { XCTFail("No rendered frame"); return .zero }
            return SIMD4(p[i], p[i + 1], p[i + 2], p[i + 3])
        }
    }

    func testValuesUseNearestAndNoiseUsesTheSeededTexel() throws {
        let stage = try Stage("""
        Mesh(.box).material(.shader("channels", textures: [
            ["values": [0.25, 1], "width": 2, "height": 1],
            ["noise": 7, "width": 4, "height": 2]
        ]))
        """)
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(), SIMD4(64, 92, 0, 255))
        XCTAssertFalse(stage.draw())
    }

    func testMeshesSharingAProgramKeepTheirOwnFiltersAndSlots() throws {
        let stage = try Stage("""
        Mesh(.box).position([-1, 0, 0]).material(.shader("channels", textures: [
            ["asset": "pair", "filter": "nearest"], ["values": [1], "width": 1, "height": 1]
        ]))
        Mesh(.box).position([1, 0, 0]).material(.shader("channels", textures: [["asset": "pair"]]))
        """)
        stage.image = try XCTUnwrap(SceneSprite3D(width: 2, height: 1, bgra: [0, 0, 255, 255, 255, 0, 0, 255]))
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(16), SIMD4(255, 255, 0, 255))
        XCTAssertEqual(stage.pixel(48), SIMD4(191, 0, 64, 255))
    }

    private let mesh = """
    Mesh(.box).material(.shader("channels", textures: [
        ["asset": "pair"], ["values": [1], "width": 1, "height": 1]
    ]))
    """

    func testAPausedMaterialFollowsTheHostImageAndReleasesIt() throws {
        let stage = try Stage(mesh)
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(), SIMD4(0, 255, 0, 255))
        stage.image = try XCTUnwrap(SceneSprite3D(width: 1, height: 1, bgra: [0, 0, 255, 255]))
        let first = { [weak image = stage.image] in image }
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(), SIMD4(255, 255, 0, 255))
        XCTAssertFalse(stage.draw())
        stage.image = try XCTUnwrap(SceneSprite3D(width: 1, height: 1, bgra: [255, 0, 0, 255]))
        let second = { [weak image = stage.image] in image }
        XCTAssertTrue(stage.draw())
        XCTAssertNil(first())
        XCTAssertEqual(stage.pixel(), SIMD4(0, 255, 255, 255))
        stage.image = nil
        XCTAssertTrue(stage.draw())
        XCTAssertNil(second())
        XCTAssertEqual(stage.pixel(), SIMD4(0, 255, 0, 255))
        XCTAssertFalse(stage.driver.wantsClock)
    }

    func testSwitchingToAsciiDropsTheInputsUntilNormalDrawingResumes() throws {
        let stage = try Stage(mesh)
        stage.driver.glyphMask = { _, w, h, _ in [UInt8](repeating: 255, count: w * h) }
        stage.image = try XCTUnwrap(SceneSprite3D(width: 1, height: 1, bgra: [0, 0, 255, 255]))
        let first = { [weak image = stage.image] in image }
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(), SIMD4(255, 255, 0, 255))
        stage.image = nil
        stage.runtime.set("effect", .bool(true))
        try stage.sync()
        XCTAssertTrue(stage.driver.draw(width: 64, height: 64) { _ in
            XCTFail("ASCII should not request material images")
            return nil
        })
        XCTAssertNil(first())
        XCTAssertTrue(stage.driver.scene.materialTextures.isEmpty)
        stage.runtime.set("effect", .bool(false))
        try stage.sync()
        stage.image = try XCTUnwrap(SceneSprite3D(width: 1, height: 1, bgra: [255, 0, 0, 255]))
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(), SIMD4(0, 255, 255, 255))
        let second = { [weak image = stage.image] in image }
        stage.image = nil
        stage.driver.release()
        XCTAssertNil(second())
        XCTAssertTrue(stage.driver.scene.materialTextures.isEmpty)
    }

    func testSwitchingBetweenGlossAndAShaderWithTheSameTexture() throws {
        let stage = try Stage("""
        Mesh(.box).material(custom ? .shader("channels", textures: [
            ["asset": "pair", "wrap": "clamp", "filter": "trilinear"]
        ]) : .gloss("#ffffff", texture: "pair"))
        """)
        stage.image = try XCTUnwrap(SceneSprite3D(width: 1, height: 1, bgra: [0, 0, 255, 255]))
        XCTAssertTrue(stage.draw())
        stage.runtime.set("custom", .bool(true))
        try stage.sync()
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(), SIMD4(255, 0, 0, 255))
        stage.runtime.set("custom", .bool(false))
        try stage.sync()
        XCTAssertTrue(stage.draw())
        XCTAssertFalse(stage.driver.scene.nodes.contains { $0.materialInputs is RasterMaterialInputs3D })
    }

    func testADataTextureCanBeAdmittedAfterAnotherSceneReleasesSpace() throws {
        let stage = try Stage("""
        Mesh(.box).material(.shader("channels", textures: [["noise": 7, "width": 1024, "height": 1024, "filter": "nearest"]]))
        """)
        var held = (0..<8).compactMap { _ in LoomTextureReservation(width: 1024, height: 1024) }
        if let extra = LoomTextureReservation(width: 1, height: 1) { held.append(extra) }
        XCTAssertFalse(held.isEmpty)
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(), SIMD4(0, 0, 0, 255))
        XCTAssertFalse(stage.draw())
        held.removeAll()
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(), SIMD4(163, 0, 0, 255))
        XCTAssertFalse(stage.draw())
    }

    func testAddressingAndLevels() throws {
        let pair = try XCTUnwrap(SceneSprite3D(width: 2, height: 1, bgra: [0, 0, 255, 255, 255, 0, 0, 255]))
        func inputs(_ wrap: String, _ filter: String = "nearest") throws -> RasterMaterialInputs3D {
            let value = Value.record(LoomRecord(["asset": .string("pair"), "wrap": .string(wrap), "filter": .string(filter)]))
            let inputs = try XCTUnwrap(RasterMaterialInputs3D(.list([value])) {})
            inputs.loadImages { _ in pair }
            return inputs
        }
        let red = SIMD4<Float>(1, 0, 0, 1), blue = SIMD4<Float>(0, 0, 1, 1)
        let outside = SIMD2<Float>(-0.25, 0.5)
        XCTAssertEqual(try inputs("clamp").sample(.input0, outside, nil), red)
        XCTAssertEqual(try inputs("repeat").sample(.input0, outside, nil), blue)
        XCTAssertEqual(try inputs("mirror").sample(.input0, outside, nil), red)
        XCTAssertEqual(try inputs("zero").sample(.input0, outside, nil), .zero)
        let edge = SIMD2<Float>(0, 0.5)
        XCTAssertEqual(try inputs("zero", "linear").sample(.input0, edge, nil), red * 0.5)
        XCTAssertEqual(try inputs("repeat", "linear").sample(.input0, edge, nil), (red + blue) * 0.5)
        let mip = try inputs("clamp", "trilinear")
        XCTAssertEqual(mip.sample(.input0, edge, 0.5).z, 64.0 / 255, accuracy: 1e-6)
        XCTAssertEqual(mip.sample(.input0, edge, 30).x, 128.0 / 255, accuracy: 1e-6)
        XCTAssertEqual(mip.sample(.input0, SIMD2(-.greatestFiniteMagnitude, 0), nil), red)
        XCTAssertEqual(mip.sample(.input0, SIMD2(.nan, 0), nil), .zero)
        XCTAssertEqual(mip.sample(.input1, edge, nil), .zero)
    }

    func testSingleChannelInputsKeepOpaqueBlackAtTheZeroBorder() throws {
        let shape: [String: Value] = ["width": .int(1), "height": .int(1), "wrap": .string("zero")]
        var noise = shape, values = shape
        noise["noise"] = .int(7)
        values["values"] = .list([.double(0.5)])
        let inputs = try XCTUnwrap(RasterMaterialInputs3D(.list([.record(LoomRecord(noise)), .record(LoomRecord(values))])) {})
        let outside = SIMD2<Float>(-1, 0.5), black = SIMD4<Float>(0, 0, 0, 1)
        XCTAssertEqual(inputs.sample(.input0, outside, nil), black)
        XCTAssertEqual(inputs.sample(.input0, SIMD2(0, 0.5), nil).w, 1)
        XCTAssertEqual(inputs.sample(.input1, outside, nil), black)
    }

    func testASecondMeshStartsWithZeroOffsetsForTheSameSampler() throws {
        let stage = try Stage("""
        Mesh(.box).position([-1, 0, 0]).material(.shader("channels", args: [0.5], textures: [
            ["asset": "pair", "filter": "nearest"]
        ]))
        Mesh(.box).position([1, 0, 0]).material(.shader("channels", textures: [
            ["asset": "pair", "filter": "nearest"]
        ]))
        """)
        stage.image = try XCTUnwrap(SceneSprite3D(width: 2, height: 1, bgra: [0, 0, 255, 255, 255, 0, 0, 255]))
        XCTAssertTrue(stage.draw())
        XCTAssertEqual(stage.pixel(16), SIMD4(0, 0, 255, 255))
        XCTAssertEqual(stage.pixel(48), SIMD4(255, 0, 0, 255))
    }

    func testMissingProgramsDoNotUseTheImageBudget() throws {
        let stage = try Stage("""
        Mesh(.box).material(.shader("unknown", textures: [["asset": "pair"]]))
        """)
        XCTAssertTrue(stage.driver.draw(width: 64, height: 64) { _ in
            XCTFail("The fallback material does not sample the image")
            return nil
        })
    }

    func testOnlyAppMaterialsCanReadTextures() throws {
        for trust in [LoomTrust.user, .untrusted] {
            let stage = try Stage(mesh, trust: trust)
            XCTAssertTrue(stage.driver.draw(width: 64, height: 64) { name in
                XCTFail("Unexpected request for \(name)")
                return nil
            })
            XCTAssertEqual(stage.pixel(), SIMD4(0, 0, 0, 255))
        }
    }
}
