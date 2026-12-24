@testable import Loom3D
import LoomCompiler
import LoomCore
import LoomSIMD
import XCTest

final class Emitter3DTests: XCTestCase {
    private func stage(_ arguments: String, states: String = "", placed: String = "", trust: LoomTrust = .app) throws -> SceneStage {
        try SceneStage(nodes: "Emitter3D(image: \"spark\", \(arguments))\(placed).id(\"sparks\")", states: states, trust: trust)
    }

    private func emitter(_ stage: SceneStage) throws -> Emitter3D { try XCTUnwrap(try stage.node("sparks").emitter) }

    func testBirthRateAndLifeSettleOnASteadyCount() throws {
        let stage = try stage("rate: 20, life: 2")
        stage.run(0.5, rate: 60)
        XCTAssertEqual(try emitter(stage).particles.count, 10)
        stage.run(4.5, rate: 60)
        XCTAssertEqual(Double(try emitter(stage).particles.count), 40, accuracy: 1)
        XCTAssertTrue(try emitter(stage).particles.allSatisfy { $0.age < $0.life })
        XCTAssertTrue(stage.scene.emittersActive)
    }

    func testWarmUpFillsTheFirstFrameWithoutAClock() throws {
        let warm = try stage("rate: 20, life: 2, warmUp: 3")
        warm.scene.update()
        XCTAssertEqual(Double(try emitter(warm).particles.count), 40, accuracy: 1)
        let count = try emitter(warm).particles.count
        warm.scene.update()
        XCTAssertEqual(try emitter(warm).particles.count, count, "an update without time moves nothing")
        let cold = try stage("rate: 20, life: 2")
        cold.scene.update()
        XCTAssertTrue(try emitter(cold).particles.isEmpty)
    }

    func testTheSameSeedRepeatsAndANewOneRestarts() throws {
        func positions(_ seed: Int) throws -> [F3] {
            let stage = try stage("rate: 30, life: [1, 3], direction: \"random\", area: [1, 1, 1], seed: \(seed)")
            stage.run(1, rate: 60)
            return try emitter(stage).particles.map(\.position)
        }
        XCTAssertEqual(try positions(1), try positions(1))
        XCTAssertNotEqual(try positions(1), try positions(2))
        let live = try stage("rate: 30, life: 5, seed: pick", states: "state pick = 1")
        live.run(1, rate: 60)
        XCTAssertEqual(try emitter(live).particles.count, 30)
        try live.set("pick", .int(2))
        XCTAssertTrue(try emitter(live).particles.isEmpty)
    }

    func testDirectionSpreadAndGravityMoveParticlesInTheScene() throws {
        let straight = try stage("rate: 10, life: 10, velocity: 2, direction: [0, 1, 0]", placed: ".position([3, 0, 0]).rotation([0, 0, 90])")
        straight.run(1, rate: 60)
        for p in try emitter(straight).particles {
            XCTAssertEqual(p.velocity.x, -2, accuracy: 1e-4)
            XCTAssertEqual(p.position.x, 3 - 2 * p.age, accuracy: 1e-3)
        }
        let cone = try stage("rate: 200, life: 10, direction: [0, 0, 2], spread: 30")
        cone.run(1, rate: 60)
        let tilts = try emitter(cone).particles.map { acos(min(1, $0.velocity.z / simd_length($0.velocity))) * 180 / .pi }
        XCTAssertLessThan(try XCTUnwrap(tilts.max()), 30.01)
        XCTAssertGreaterThan(try XCTUnwrap(tilts.max()), 20)
        XCTAssertTrue(try emitter(cone).particles.allSatisfy { abs(simd_length($0.velocity) - 2) < 1e-3 })
        let falling = try stage("rate: 1, life: 10, velocity: 0, gravity: [0, -2, 0]")
        falling.run(3, rate: 60)
        let oldest = try XCTUnwrap(try emitter(falling).particles.first)
        XCTAssertEqual(oldest.velocity.y, -2 * oldest.age, accuracy: 0.05)
    }

    func testAreaEmitsFromTheSurfaceOrTheVolume() throws {
        func inside(_ from: String) throws -> [Bool] {
            let stage = try stage("rate: 300, life: 10, velocity: 0, area: [2, 2, 2], from: \"\(from)\"")
            stage.run(1, rate: 60)
            return try emitter(stage).particles.map { max(abs($0.position.x), abs($0.position.y), abs($0.position.z)) < 0.999 }
        }
        XCTAssertFalse(try inside("surface").contains(true))
        XCTAssertGreaterThan(try inside("volume").filter { $0 }.count, 250)
    }

    func testAVortexTurnsParticlesAroundItsAxisAndARadialFieldPushesThemAway() throws {
        let vortex = try XCTUnwrap(EmitterField3D(.record(LoomRecord(["kind": .string("vortex"), "strength": .double(2), "axis": .list([.double(0), .double(1), .double(0)])]))))
        let turned = vortex.acceleration(F3(3, 0, 0))
        XCTAssertEqual(turned.x, 0, accuracy: 1e-5)
        XCTAssertEqual(turned.z, -6, accuracy: 1e-5)
        XCTAssertEqual(vortex.acceleration(.zero), .zero)
        let radial = try XCTUnwrap(EmitterField3D(.record(LoomRecord(["kind": .string("radial"), "strength": .double(4), "size": .list([.double(6), .double(6), .double(6)])]))))
        XCTAssertEqual(radial.acceleration(F3(0, 2, 0)).y, 1, accuracy: 1e-5)
        XCTAssertEqual(radial.acceleration(F3(0, 4, 0)), .zero, "outside its box a field does nothing")
        XCTAssertNil(EmitterField3D(.record(LoomRecord(["kind": .string("magnet")]))))
    }

    func testCurvesAndSheetsShapeTheDrawnInstance() throws {
        let stage = try stage("rate: 1, life: 4, size: 2, intensity: 0.5, color: \"#ffffff\", sizeCurve: [[0, 0], [0.5, 1], [1, 0]], opacityCurve: [[0, 1], [1, 0]], frames: [4, 2], fps: 3, stretch: 0.5, velocity: 2")
        let emitter = try emitter(stage)
        func instance(_ age: Float) -> EmitterInstance3D {
            emitter.spec.instance(EmitterParticle3D(position: F3(1, 2, 3), velocity: F3(0, 2, 0), color: F4(1, 1, 1, 1), age: age, life: 4, size: 2, intensity: 0.5, angle: 0))
        }
        XCTAssertEqual(instance(1).place, F4(1, 2, 3, 1))
        XCTAssertEqual(instance(2).place.w, 2, accuracy: 1e-5)
        XCTAssertEqual(instance(1).color, F4(0.5, 0.5, 0.5, 0.75))
        XCTAssertEqual(instance(1).motion.y, 1, accuracy: 1e-5)
        XCTAssertEqual(instance(0.5).extra, F4(1.5, 4, 2, 0))
        XCTAssertEqual(instance(3).extra.x, 1, accuracy: 1e-4, "the sheet starts again after its last cell")
    }

    func testAPictureSlidesByItself() throws {
        func slide(_ fields: [String: Value]) throws -> GlossSlide3D { try XCTUnwrap(GlossSlide3D(.record(LoomRecord(fields)))) }
        let by = Value.list([.double(-1.6), .double(0.8)])
        let shine = try slide(["by": by, "wait": .double(0.6), "span": .double(0.9), "every": .double(3), "power": .double(2)])
        XCTAssertEqual(shine.offset(at: 0.5), .zero)
        XCTAssertEqual(shine.offset(at: 1.05).x, -1.2, accuracy: 1e-5)
        XCTAssertEqual(shine.offset(at: 2.9), SIMD2(-1.6, 0.8))
        XCTAssertEqual(shine.offset(at: 3.1), .zero)
        let sway = try slide(["by": by, "span": .double(4), "back": .bool(true), "from": .double(2)])
        XCTAssertEqual(sway.offset(at: 0).x, -0.8, accuracy: 1e-5)
        XCTAssertEqual(sway.offset(at: 2).x, -1.6, accuracy: 1e-5)
        XCTAssertEqual(sway.offset(at: 4).y, 0.4, accuracy: 1e-5)
        let hostile = try slide(["by": .string("x"), "wait": .double(.nan), "span": .double(0), "every": .double(-.infinity), "power": .double(1e9), "from": .double(.infinity)])
        XCTAssertEqual(hostile.offset(at: 1e9), .zero)
        XCTAssertNil(GlossSlide3D(.string("left")))
    }

    func testVariationStaysInRange() {
        let base = SceneLight3D.linear(UInt32.max)
        XCTAssertEqual(SceneLight3D.varied(base, by: F4(0, 0, 0, -5)).w, 0)
        XCTAssertEqual(SceneLight3D.varied(base, by: F4(0, 0, 0, 5)).w, 1)
        let turned = SceneLight3D.varied(F4(1, 0, 0, 1), by: F4(1.0 / 3, 0, 0, 0))
        XCTAssertEqual(turned.y, 1, accuracy: 1e-4)
        XCTAssertEqual(turned.x, 0, accuracy: 1e-4)
    }

    func testShowingAnEmitterAgainSharesTheBudgetWithExistingParticles() throws {
        let crowd = try SceneStage(nodes: """
        Emitter3D(image: "spark", rate: 1000, life: 60, warmUp: 2).visible(shown).id("first")
        Emitter3D(image: "spark", rate: 1000, life: 60, warmUp: 2).id("second")
        """, states: "state shown = false", trust: .untrusted)
        crowd.scene.update()
        let limit = EmitterSpec3D.budget(.untrusted)
        XCTAssertEqual(try crowd.node("second").emitter?.particles.count, limit)
        try crowd.set("shown", true)
        crowd.scene.update()
        XCTAssertEqual(try crowd.node("first").emitter?.particles.count, limit)
        XCTAssertEqual(try crowd.node("second").emitter?.particles.count, 0)
    }

    func testBudgetsAndHostileValuesStayBounded() throws {
        let greedy = try stage("rate: 10000, life: 60, warmUp: 30", trust: .untrusted)
        greedy.scene.update()
        XCTAssertEqual(try emitter(greedy).particles.count, EmitterSpec3D.budget(.untrusted))
        let many = (0..<20).map { "Emitter3D(image: \"spark\", rate: 1000, life: 60, warmUp: 2, seed: \($0))" }.joined(separator: "\n")
        let crowd = try SceneStage(nodes: many, trust: .user)
        crowd.scene.update()
        XCTAssertEqual(crowd.scene.emitterNodes.count, EmitterSpec3D.maxEmitters)
        XCTAssertEqual(crowd.scene.emitterNodes.reduce(0) { $0 + ($1.emitter?.particles.count ?? 0) }, EmitterSpec3D.budget(.user))
        let hostile = EmitterSpec3D(.record(LoomRecord([
            "image": .string(String(repeating: "x", count: 900)), "rate": .double(.infinity), "life": .double(-4), "warmUp": .double(1e9), "speed": .double(.nan),
            "frames": .list([.double(-3), .double(1e9)]), "area": .list([.double(-5), .double(.nan), .double(1e12)]), "sizeCurve": .list([.string("no"), .list([.double(2)])]),
            "colorCurve": .list((0..<40).map { .list([.double(Double($0)), .string("#ffffff")]) }), "fields": .list([.null, .record(LoomRecord(["kind": .string("vortex"), "axis": .list([.double(0), .double(0), .double(0)])]))]),
        ])))
        XCTAssertEqual(hostile.image.count, 200)
        XCTAssertTrue(hostile.rate.isFinite && hostile.rate <= 10_000 && hostile.speed.isFinite && hostile.warmUp <= EmitterSpec3D.maxWarmUp)
        XCTAssertGreaterThan(hostile.life.x, 0)
        XCTAssertEqual(hostile.columns, 1)
        XCTAssertEqual(hostile.rows, 64)
        XCTAssertNil(hostile.sizeCurve)
        XCTAssertEqual(hostile.colorCurve?.times.count, EmitterCurve3D.maxKeys)
        let emitter = Emitter3D(hostile)
        emitter.advance(0.1, world: matrix_identity_float4x4, budget: 100)
        XCTAssertLessThanOrEqual(emitter.particles.count, 100)
        XCTAssertTrue(emitter.particles.allSatisfy { $0.position.x.isFinite && $0.position.y.isFinite && $0.position.z.isFinite })
    }

    func testTheCompilerChecksEmittersAndGloss() {
        func error(_ node: String) -> String? {
            do { _ = try LoomCompiler.compile("Scene3D(camera: .perspective, linear: true) { \(node) }"); return nil } catch { return "\(error)" }
        }
        XCTAssertNil(error("Emitter3D(image: \"spark\", blend: .additive, from: .volume, direction: \"random\")"))
        for bad in ["Emitter3D(rate: 3)", "Emitter3D(image: \"a\", mass: 2)", "Emitter3D(image: \"a\", blend: \"screen\")", "Emitter3D(image: \"a\", spread: 270)", "Emitter3D(image: \"a\", direction: \"up\")",
                    "Emitter3D(image: \"a\", fields: [[\"kind\": \"magnet\"]])", "Mesh(.box).material(.gloss(\"#fff\", shine: 1))", "Mesh(.box).material(.gloss(\"#fff\", roughness: 3))",
                    "Mesh(.box).material(.gloss(\"#fff\", texture: [\"asset\": \"a\", \"tile\": 2]))", "Mesh(.box).material(.gloss(\"#fff\", texture: [\"asset\": \"a\", \"slide\": [\"speed\": 2]]))"] {
            XCTAssertNotNil(error(bad), bad)
        }
        XCTAssertNil(error("Mesh(.box).material(.gloss(\"#fff\", texture: \"a\", emissive: [\"asset\": \"b\", \"offset\": [0, 1]], clearcoat: 0.5))"))
    }

    func testLightsAreSortedForALinearScene() throws {
        let stage = try SceneStage("""
        Scene3D(camera: .perspective, linear: true) {
            Light(.ambient, intensity: 0.5)
            Light(.directional, color: "#808080", intensity: 2, direction: [0, -1, 0])
            for i in range(6) key i { Light(.point, intensity: 200, range: 9).position([i, 0, 0]) }
        }.frame(height: 100)
        """)
        stage.scene.linear = true
        stage.scene.update()
        let lights = SceneLights3D(stage.scene.authoredNodes)
        XCTAssertEqual(lights.ambient.x, 0.5, accuracy: 1e-5)
        XCTAssertEqual(lights.sun.x, 2 * 0.21586, accuracy: 1e-3)
        XCTAssertEqual(lights.points.count, SceneLights3D.maxPoints)
        XCTAssertGreaterThan(SceneLights3D([]).sun.x, 0, "a scene without lights still shows its objects")
    }
}
