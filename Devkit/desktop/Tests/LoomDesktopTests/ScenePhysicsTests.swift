#if os(Linux) || os(Windows)
@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class ScenePhysicsTests: XCTestCase {
    private func open(_ source: String, size: CGSize = CGSize(width: 96, height: 96), scale: Double = 1) throws -> Screen {
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        screen.clock.uptime = { 0 }
        screen.frame(size, scale: scale, time: 0)
        return screen
    }

    private func advance(_ screen: Screen, seconds: Int) {
        let start = screen.clock.advanced
        for step in 1...(60 * seconds) { screen.clock.advance(to: start + Double(step) / 60) }
        screen.frame(screen.size, scale: 1, time: screen.clock.advanced)
    }

    func testAFallingBallReportsTheSensorAndFloorThenSleepsUntilReset() throws {
        let screen = try open("""
        import g3d
        on sensor3d(sensor, other) { emit("entered", sensor, other) }
        on collide3d(a, b, speed) { emit("hit", a, b) }
        on settle3d() { emit("settled") }
        on key(code) { if code == "r" { g3d.reset() } }
        Scene3D(camera: .ortho(size: 6, position: [0, 2, 10], target: [0, 2, 0]), shadows: false) {
            Mesh(.plane).size([10, 1, 10]).body3d(.static).id("floor")
            Mesh(.box).size([2, 0.2, 2]).position([0, 1.5, 0]).body3d(.static, sensor: true).visible(false).id("gate")
            Mesh(.sphere).position([0, 4, 0]).body3d(.dynamic).id("ball")
        }.frame(width: 96, height: 96)
        """)
        var events: [String] = []
        screen.emitted = { name, args in
            events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        let scenes = try XCTUnwrap(screen.scenes)
        let initial = try XCTUnwrap(scenes.picture(0)).pixels
        XCTAssertTrue(scenes.isRunning)
        advance(screen, seconds: 5)
        XCTAssertEqual(events.first, "entered gate ball")
        XCTAssertTrue(events.contains("hit ball floor") || events.contains("hit floor ball"))
        XCTAssertEqual(events.last, "settled")
        XCTAssertEqual(events.filter { $0 == "settled" }.count, 1)
        XCTAssertFalse(scenes.isRunning)
        XCTAssertFalse(try XCTUnwrap(scenes.picture(0)).pixels == initial)
        screen.edit(0, session: 0, range: nil, text: "r", selected: nil)
        screen.frame(screen.size, scale: 1, time: screen.clock.advanced)
        XCTAssertTrue(try XCTUnwrap(scenes.picture(0)).pixels == initial)
        XCTAssertTrue(scenes.isRunning)
    }

    func testTheMotorTurnsTheBladeWhileTheHingeHoldsItsCentre() throws {
        let screen = try open("""
        Scene3D(camera: .ortho(size: 4, position: [0, 0, 10]), shadows: false) {
            Mesh(.box).size([3, 0.5, 0.5]).material(.unlit("#ff0000")).body3d(.dynamic)
                .joint3d(kind: .hinge, axis: [0, 0, 1], motor: 90, force: 500).id("blade")
        }.frame(width: 96, height: 96)
        """)
        func red(_ x: Int) throws -> UInt8 {
            let frame = try XCTUnwrap(screen.scenes?.picture(0))
            return frame.pixels[(48 * frame.width + x) * 4]
        }
        XCTAssertEqual(try red(72), 255)
        advance(screen, seconds: 1)
        XCTAssertEqual(try red(48), 255)
        XCTAssertEqual(try red(72), 0)
    }

    func testAppearanceCommandsAndFixedTicksStayWithTheRightScene() throws {
        let screen = try open("""
        import g3d
        state extra = false
        state mass = 0.0
        state elapsed = 0.0
        state x = 0.0
        state y = 0.0
        state ticks = 0
        on fixedTick(dt) {
            let b = g3d.body("pod")
            g3d.force("pod", [0, 9.81 * b.mass, 0])
            elapsed = g3d.fixedTime()
            x = b.position[0]
            y = b.position[1]
            ticks += 1
        }
        VStack(spacing: 0) {
            if extra { Scene3D { Mesh(.box) }.frame(width: 96, height: 24) }
            Scene3D(shadows: false) {
                Mesh(.sphere).position([0, 1, 0]).body3d(.custom, mass: 2).id("pod")
            }.frame(width: 96, height: 64).onAppear {
                mass = g3d.body("pod").mass
                g3d.push("pod", 3, 0, 0)
            }
        }
        """)
        XCTAssertEqual(screen.runtime.value(of: "mass")?.asDouble ?? 0, 2, accuracy: 0.001)
        for step in 1...20 {
            if step == 11 { screen.runtime.set("extra", .bool(true)) }
            screen.frame(screen.size, scale: 1, time: Double(step) / 60)
        }
        XCTAssertEqual(screen.runtime.value(of: "ticks")?.asInt, 20)
        XCTAssertEqual(screen.runtime.value(of: "elapsed")?.asDouble ?? 0, 20.0 / 60, accuracy: 0.001)
        XCTAssertGreaterThan(screen.runtime.value(of: "x")?.asDouble ?? 0, 0.7)
        XCTAssertEqual(screen.runtime.value(of: "y")?.asDouble ?? 0, 1, accuracy: 0.001)
    }

    func testTheDocumentReceivesFixedTicksOnlyOnceWithBothKindsOfPhysics() throws {
        let screen = try open("""
        state elapsed = 0.0
        state paused2d = false
        on fixedTick(dt) { elapsed += dt }
        VStack(spacing: 0) {
            Physics(paused: paused2d) {
                Circle().frame(width: 8, height: 8).body(.dynamic)
            }.frame(width: 96, height: 48)
            Scene3D(shadows: false) { Mesh(.box) }.frame(width: 96, height: 48)
        }
        """)
        for (index, paused) in [false, true, false].enumerated() {
            screen.runtime.set("paused2d", .bool(paused))
            screen.frame(screen.size, scale: 1, time: screen.clock.advanced)
            advance(screen, seconds: 1)
            XCTAssertEqual(screen.runtime.value(of: "elapsed")?.asDouble ?? 0, Double(index + 1), accuracy: 0.02)
        }
    }

    func testSpaceThrowsAPebbleInPebbleMill() throws {
        prepareDesktopText()
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
        let source = try String(contentsOf: root.appendingPathComponent("Tests/Fixtures/demos/games/pebblemill.loom"), encoding: .utf8)
        let screen = try open(source, size: CGSize(width: 640, height: 600), scale: 0.25)
        XCTAssertTrue(screen.takes("space", modifiers: 0))
        screen.frame(screen.size, scale: 0.25, time: 0)
        XCTAssertEqual(screen.runtime.value(of: "next"), .int(1))
        for _ in 0..<120 {
            let frame = try XCTUnwrap(screen.clock.next)
            screen.clock.advance(to: frame.nextUp)
            if let bumps = screen.runtime.value(of: "bumps")?.asInt, bumps > 0 { break }
        }
        XCTAssertGreaterThan(screen.runtime.value(of: "bumps")?.asInt ?? 0, 0)
        screen.edit(0, session: 0, range: nil, text: "r", selected: nil)
        screen.frame(screen.size, scale: 0.25, time: screen.clock.advanced)
        XCTAssertEqual(screen.runtime.value(of: "bumps"), .int(0))
        XCTAssertEqual(screen.runtime.value(of: "shots"), .list([]))
    }
}
#endif
