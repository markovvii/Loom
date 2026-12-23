@testable import Loom3D
import LoomCompiler
@testable import LoomCore
import XCTest

final class SceneDriverPhysicsTests: XCTestCase {
    private func attach(_ source: String, to driver: SceneDriver3D) throws -> LoomRuntime {
        let runtime = LoomRuntime(document: try LoomCompiler.compile(source), trust: .app)
        try sync(runtime, driver)
        return runtime
    }

    private func sync(_ runtime: LoomRuntime, _ driver: SceneDriver3D) throws {
        _ = runtime.flush()
        var node = runtime.root.kind == .scene3D ? runtime.root : nil
        runtime.root.forEachDescendant { if $0.kind == .scene3D { node = $0 } }
        let container = try XCTUnwrap(node)
        container.frame = CGRect(x: 0, y: 0, width: 96, height: 96)
        driver.sync(container)
    }

    private let drop = """
    Scene3D(camera: .ortho(size: 6, position: [0, 2, 10], target: [0, 2, 0]), shadows: false) {
        Mesh(.plane).size([10, 1, 10]).body3d(.static).id("floor")
        Mesh(.box).size([2, 0.2, 2]).position([0, 1.5, 0]).body3d(.static, sensor: true).visible(false).id("gate")
        Mesh(.sphere).position([0, 4, 0]).body3d(.dynamic).id("ball")
    }
    """

    func testASleepingWorldStopsSchedulingAndReawakensAfterAnImpulse() throws {
        var events: [String] = []
        let driver = SceneDriver3D(trust: .app, handlers: ["sensor3d", "collide3d", "settle3d"]) { name, args in
            events.append(name)
            if name == "sensor3d" { XCTAssertEqual(args, [.string("gate"), .string("ball")]) }
        }
        let runtime = try attach(drop, to: driver)
        let ball = try XCTUnwrap(driver.scene.node("ball"))
        XCTAssertTrue(driver.wantsClock)
        XCTAssertTrue(driver.draw(width: 96, height: 96))
        for _ in 0..<300 { driver.advance(1.0 / 60) }
        XCTAssertEqual(events.first, "sensor3d")
        XCTAssertTrue(events.contains("collide3d"))
        XCTAssertEqual(events.last, "settle3d")
        XCTAssertEqual(events.filter { $0 == "settle3d" }.count, 1)
        XCTAssertFalse(driver.wantsClock)
        XCTAssertTrue(driver.draw(width: 96, height: 96))
        let resting = ball.worldPosition.y
        XCTAssertLessThan(resting, 1)
        XCTAssertTrue(driver.perform("g3d.push", [.string("ball"), .int(0), .int(5), .int(0)]))
        XCTAssertTrue(driver.wantsClock)
        driver.advance(0.05)
        XCTAssertGreaterThan(ball.worldPosition.y, resting)
        XCTAssertTrue(driver.perform("g3d.reset", []))
        XCTAssertTrue(driver.draw(width: 96, height: 96))
        XCTAssertEqual(ball.worldPosition.y, 4, accuracy: 0.001)
        withExtendedLifetime(runtime) {}
    }

    func testInvalidCommandsDoNotWakeASleepingBody() throws {
        let driver = SceneDriver3D(trust: .app)
        let runtime = try attach(drop, to: driver)
        for _ in 0..<300 { driver.advance(1.0 / 60) }
        XCTAssertFalse(driver.wantsClock)
        XCTAssertFalse(driver.perform("g3d.push", [.string("removed"), .int(1), .int(0), .int(0)]))
        XCTAssertFalse(driver.wantsClock)
        withExtendedLifetime(runtime) {}
    }

    func testAKinematicBodyWaitsForPositionChangesInsteadOfSpinningTheClock() throws {
        let driver = SceneDriver3D(trust: .app)
        let runtime = try attach("""
        state x = 0.0
        Scene3D { Mesh(.box).position([x, 0, 0]).body3d(.kinematic).id("platform") }
        """, to: driver)
        for _ in 0..<300 { driver.advance(1.0 / 60) }
        XCTAssertFalse(driver.wantsClock)
        runtime.set("x", .double(2))
        try sync(runtime, driver)
        XCTAssertTrue(driver.wantsClock)
    }

    func testFixedTicksRespectTheDocumentClockAndTheTrustLimit() throws {
        for trust in [LoomTrust.app, .untrusted] {
            var times: [Double] = []
            let driver = SceneDriver3D(trust: trust, handlers: ["fixedTick"]) { name, args in
                if name == "fixedTick", let dt = args.first?.asDouble { times.append(dt) }
            }
            let runtime = try attach("Scene3D(timeScale: 2, tickHz: 60) { Mesh(.box) }", to: driver)
            for _ in 0..<30 { driver.advance(1.0 / 60) }
            XCTAssertEqual(times.count, trust == .app ? 60 : 15)
            XCTAssertEqual(times.reduce(0, +), trust == .app ? 1 : 0.5, accuracy: 0.00001)
            withExtendedLifetime(runtime) {}
        }
    }

    func testFixedTimeIsIndependentOfHowStepsAreGroupedIntoFrames() throws {
        func sample(_ frames: Int) throws -> [Double] {
            var samples: [Double] = []
            let driver = SceneDriver3D(trust: .app, handlers: ["fixedTick"]) { _, _ in }
            let runtime = try attach("Scene3D(tickHz: 60) { Mesh(.box) }", to: driver)
            let physics = try XCTUnwrap(driver.physics)
            physics.fixedTick = { [weak physics, weak driver] in
                guard let driver, let t = physics?.query("g3d.fixedTime", [], in: driver.scene).asDouble else { return }
                samples.append(t)
            }
            for _ in 0..<frames { driver.advance(1.0 / Double(frames)) }
            withExtendedLifetime(runtime) {}
            XCTAssertEqual(samples.count, 60)
            XCTAssertEqual(samples.last, 1)
            return samples
        }
        let reference = try sample(60)
        XCTAssertEqual(try sample(30), reference)
        XCTAssertEqual(try sample(15), reference)
    }

    func testAnElementKeepsItsBodyWhenANewDriverPicksItUp() throws {
        let runtime = LoomRuntime(document: try LoomCompiler.compile(drop), trust: .app)
        do {
            let driver = SceneDriver3D(trust: .app)
            try sync(runtime, driver)
            XCTAssertNotNil(driver.physics)
        }
        let replacement = SceneDriver3D(trust: .app)
        try sync(runtime, replacement)
        XCTAssertTrue(replacement.perform("g3d.push", [.string("ball"), .double(1), .double(0), .double(0)]))
    }

    func testNoWorldUntilNeededAndNoSteppingWhilePaused() throws {
        let still = SceneDriver3D(trust: .app)
        _ = try attach("Scene3D { Mesh(.box) }", to: still)
        XCTAssertNil(still.physics)
        for setting in ["paused: true", "timeScale: 0"] {
            let driver = SceneDriver3D(trust: .app)
            let runtime = try attach("Scene3D(\(setting)) { Mesh(.box).position([0, 3, 0]).body3d(.dynamic).id(\"box\") }", to: driver)
            driver.advance(0.1)
            XCTAssertFalse(driver.wantsClock)
            XCTAssertEqual(driver.physics?.stats.steps, 0)
            XCTAssertEqual(driver.scene.node("box")?.worldPosition.y, 3)
            withExtendedLifetime(runtime) {}
        }
    }
}
