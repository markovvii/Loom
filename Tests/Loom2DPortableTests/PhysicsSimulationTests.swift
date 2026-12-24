import Foundation
import LoomCompiler
import LoomCore
import LoomCoreAnimation
import LoomGame
import LoomGeometry
import LoomSIMD
import LoomUI
import XCTest
@testable import Loom2D

final class PhysicsSimulationTests: XCTestCase {
    private final class Measurer: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize { CGSize(width: 10 * CGFloat(element.style.text.count), height: 16) }
        func imageSize(_ element: Element) -> CGSize { .zero }
    }

    private final class Host: LoomRuntimeDelegate, LoomPhysicsHost {
        let session: LoomLayoutSession
        let trust: LoomTrust
        var effectBudget: LoomEffectBudget?
        var events: [String] = []
        var pictureChanges = 0
        var now = 0.0
        let frames = LoomFrameClockRegistry()
        private(set) lazy var physicsSimulation: LoomPhysicsSimulation? = LoomPhysicsSimulation(host: self, document: runtime.document, pointerTime: { [unowned self] in now })
        var runtime: LoomRuntime { session.runtime }
        var physics: LoomPhysicsSimulation { physicsSimulation! }

        init(_ source: String, trust: LoomTrust = .app, budget: LoomEffectBudget? = nil) throws {
            Loom2D.registerFunctions()
            self.trust = trust
            effectBudget = budget
            session = LoomLayoutSession(document: try LoomCompiler.compile(source), measurer: Measurer(), libraries: .standard, trust: trust)
            runtime.delegate = self
            physics.uptimeNanoseconds = { 0 }
            runtime.activateSources()
            update()
        }

        func update() {
            _ = session.layout(in: CGSize(width: 400, height: 600))
            physics.sync()
        }

        func run(_ seconds: Double, fps: Double = 60) {
            for _ in 0..<Int((seconds * fps).rounded()) {
                now += 1 / fps
                physics.tick(1 / fps)
                update()
            }
        }

        func set(_ name: String, _ value: Value) {
            runtime.set(name, value)
            update()
        }

        func element(withId id: String) -> Element? {
            var found: Element?
            runtime.root.forEachDescendant { if found == nil, $0.style.id == id { found = $0 } }
            return found
        }

        func place(_ id: String) throws -> CGPoint {
            guard case let .record(r) = physics.query("p2d.body", [.string(id)]) else { throw XCTSkip("no body \(id)") }
            return CGPoint(x: r["x"]?.asDouble ?? .nan, y: r["y"]?.asDouble ?? .nan)
        }

        func handlePhysics(_ name: String, _ arguments: [Value]) {
            events.append(([name] + arguments.map { $0.asString ?? "\($0.asDouble ?? .nan)" }).joined(separator: " "))
            _ = runtime.handle(name, arguments)
        }

        func physicsPoint(_ point: CGPoint, in container: Element) -> CGPoint? { CGPoint(x: point.x - container.frame.minX, y: point.y - container.frame.minY) }
        func interactiveElement(at point: CGPoint) -> Element? { nil }
        func updateNow() { update() }
        func physicsPictureChanged() { pictureChanges += 1 }
        func loomFrames(maxFps: Double, _ tick: @escaping (Double) -> Void) -> () -> Void {
            let id = frames.add(maxFps: maxFps, tick: tick)
            return { [frames] in frames.remove(id) }
        }
        func loomRuntime(_ runtime: LoomRuntime, emitted name: String, args: [Value]) {}
        func loomRuntimeNeedsFlush(_ runtime: LoomRuntime) {}
        func loomRuntimeWillScheduleActions(_ runtime: LoomRuntime) {}
    }

    private func record(_ pairs: (String, Value)...) -> Value { .record(LoomRecord(pairs: pairs)) }

    private func element(_ source: String) throws -> Element {
        try XCTUnwrap(Host("Physics { \(source).id(\"it\") }.frame(width: 400, height: 600)").element(withId: "it"))
    }

    func testContainerArgumentsStayInTheirRanges() {
        let wild = P2Configuration(record(("scale", .double(0)), ("gravity", .list([.double(.nan), .double(1e30)])), ("substeps", .double(1e30)), ("hz", .double(-4)),
                                          ("seed", .double(-1e300)), ("maxBodies", .double(1e18)), ("inertia", .double(7)), ("bounds", .bool(false)), ("paused", .bool(true))), trust: .app, budget: nil)
        XCTAssertEqual(wild.scale, 50)
        XCTAssertEqual(wild.gravity, V2(0, 1e6))
        XCTAssertEqual(wild.substeps, 8)
        XCTAssertEqual(wild.hz, 30)
        XCTAssertEqual(wild.seed, 9_007_199_254_740_991)
        XCTAssertEqual(wild.maxBodies, 4000)
        XCTAssertEqual(wild.inertia, 1)
        XCTAssertFalse(wild.bounds)
        XCTAssertTrue(wild.paused)
        let bad = P2Configuration(record(("scale", .double(.nan)), ("substeps", .double(.infinity)), ("hz", .double(.nan)), ("seed", .double(.nan)), ("maxBodies", .double(.nan)), ("gravity", .string("down"))), trust: .app, budget: nil)
        XCTAssertEqual(bad, P2Configuration())
    }

    func testTrustAndBudgetLimitTheContainer() {
        let wanted = record(("maxBodies", .int(4000)), ("hz", .int(240)), ("substeps", .int(8)), ("continuous", .bool(true)))
        XCTAssertEqual(P2Configuration(wanted, trust: .untrusted, budget: nil).maxBodies, 200)
        XCTAssertEqual(P2Configuration(wanted, trust: .user, budget: nil).maxBodies, 1000)
        XCTAssertFalse(P2Configuration(wanted, trust: .app, budget: nil).continuous)
        let run = P2Configuration(wanted, trust: .untrusted, budget: .plugin)
        XCTAssertEqual([Double(run.maxBodies), run.displayHz, Double(run.hz), Double(run.substeps)], [200, 60, 120, 4])
        let game = P2Configuration(wanted, trust: .user, budget: .pluginGame)
        XCTAssertTrue(game.continuous)
        XCTAssertEqual([Double(game.maxBodies), game.displayHz, Double(game.hz)], [320, 60, 60])
    }

    func testBodyArgumentsStayInTheirRanges() throws {
        let e = try element("Rect().frame(width: 40, height: 20)")
        func plan(_ pairs: (String, Value)...) -> P2BodyPlan { P2BodyPlan(e, LoomRecord(pairs: pairs), at: CGPoint(x: 100, y: 50), scale: 50, bits: { _ in nil }) }
        let wild = plan(("density", .double(1e30)), ("friction", .double(-1)), ("restitution", .double(9)), ("velocity", .list([.double(1e30), .double(.nan)])), ("spin", .double(1e9)), ("linearDamping", .double(.nan)))
        XCTAssertEqual(wild.type, .dynamic)
        XCTAssertEqual(wild.shape.density, 1000)
        XCTAssertEqual(wild.shape.friction, 0)
        XCTAssertEqual(wild.shape.restitution, 1.5)
        XCTAssertEqual(wild.body.linearVelocity, V2(400, 0))
        XCTAssertEqual(wild.body.angularVelocity, 7200 * .pi / 180, accuracy: 1e-3)
        XCTAssertEqual(wild.body.linearDamping, 0)
        XCTAssertEqual(wild.body.position, V2(2, 1))
        let ice = plan(("material", .string("ice")), ("friction", .double(0.5)))
        XCTAssertEqual([ice.shape.density, ice.shape.friction, ice.shape.restitution], [0.92, 0.5, 0.08])
        XCTAssertTrue(plan(("type", .string("sensor"))).shape.sensor)
        XCTAssertEqual(plan(("type", .string("breakable"))).breakImpulse, 1)
        XCTAssertFalse(plan(("oneWay", .bool(true))).shape.oneWay)
        XCTAssertTrue(plan(("type", .string("static")), ("oneWay", .bool(true))).shape.oneWay)
        XCTAssertEqual(plan(("collide", .bool(false))).shape.maskBits, 0)
        XCTAssertTrue(plan(("type", .string("platformer"))).body.fixedRotation)
    }

    func testShapesComeFromFramesAndCorners() throws {
        func shape(_ source: String, _ pairs: (String, Value)...) throws -> P2Geometry { P2BodyPlan.geometry(try element(source), LoomRecord(pairs: pairs), scale: 10) }
        guard case let .circle(_, radius) = try shape("Circle().frame(width: 40, height: 60)") else { return XCTFail("circle") }
        XCTAssertEqual(radius, 2)
        guard case let .box(w, h, _, _, rounding) = try shape("Rect().frame(width: 40, height: 20)") else { return XCTFail("box") }
        XCTAssertEqual([w, h, rounding], [2, 1, 0])
        guard case let .box(rw, rh, _, _, corner) = try shape("Rect().frame(width: 40, height: 20).cornerRadius(5)") else { return XCTFail("rounded") }
        XCTAssertEqual([rw, rh, corner], [1.5, 0.5, 0.5])
        guard case let .capsule(a, b, thickness) = try shape("Rect().frame(width: 20, height: 60)", ("shape", .string("capsule"))) else { return XCTFail("capsule") }
        XCTAssertEqual([a.y, b.y, thickness], [-2, 2, 1])
        guard case let .circle(_, least) = try shape("Rect().frame(width: 20, height: 60)", ("shape", .string("circle")), ("radius", .double(-5))) else { return XCTFail("radius") }
        XCTAssertEqual(least, 0.001)
    }

    func testTheClockStepsAtItsRateAndDropsWhatIsLate() throws {
        let host = try Host("Physics(gravity: [0, 0], hz: 60) { Rect().frame(width: 20, height: 20).offset(x: 50, y: 50).body(.dynamic, velocity: [60, 0]).id(\"a\") }.frame(width: 400, height: 600)")
        host.physics.tick(1.0 / 120)
        XCTAssertEqual(host.physics.stats.steps, 0)
        host.physics.tick(1.0 / 120)
        XCTAssertEqual(host.physics.stats.steps, 1)
        host.physics.tick(5)
        XCTAssertEqual(host.physics.stats.steps, 5)
        host.physics.tick(.nan)
        host.physics.tick(-1)
        XCTAssertEqual(host.physics.stats.steps, 5)
        let slow = try Host("Physics(gravity: [0, 0], hz: 60, timeScale: 0.5) { Rect().frame(width: 20, height: 20).body(.dynamic, velocity: [60, 0]) }.frame(width: 400, height: 600)")
        slow.run(1)
        XCTAssertEqual(slow.physics.stats.steps, 30)
    }

    func testEventsAreCappedAndKeepTheirOrder() throws {
        let host = try Host("""
        on collide(a, b, speed) {}
        on physicsContactBegin(a, b, impulse) {}
        on settle() {}
        on physicsSleep(id) {}
        Physics(bounds: false) {
            for i in range(20) key i { Rect().frame(width: 10, height: 10).offset(x: i * 20, y: 80).body(.dynamic).id("r\\(i)") }
            Rect().frame(width: 400, height: 20).offset(x: 0, y: 100).body(.static).id("floor")
        }.frame(width: 400, height: 600)
        """)
        while host.events.isEmpty, host.now < 2 { host.run(1.0 / 60) }
        let first = host.events
        XCTAssertEqual(first.filter { $0.hasPrefix("collide") }.count, 16)
        XCTAssertEqual(first.filter { $0.hasPrefix("physicsContactBegin") }.count, 16)
        XCTAssertTrue(first.prefix(16).allSatisfy { $0.hasPrefix("collide") })
        host.events = []
        host.run(3)
        XCTAssertEqual(host.events.last, "settle")
        XCTAssertTrue(host.frames.isEmpty)
        XCTAssertFalse(host.physics.stats.running)
    }

    func testThePointerDragsThrowsAndReports() throws {
        let host = try Host("""
        on drag(id, x, y) {}
        on drop(id, x, y, vx, vy) {}
        Physics(gravity: [0, 0]) {
            Rect().frame(width: 40, height: 40).offset(x: 80, y: 80).body(.dynamic, drag: true).id("card")
            Rect().frame(width: 40, height: 40).offset(x: 300, y: 80).body(.dynamic).id("other")
        }.frame(width: 400, height: 600)
        """)
        XCTAssertTrue(host.physics.pointerDown(at: CGPoint(x: 100, y: 96)))
        XCTAssertTrue(host.physics.holdsPointer)
        for i in 1...12 {
            XCTAssertTrue(host.physics.pointerDragged(to: CGPoint(x: 100 + i * 8, y: 96)))
            host.run(1.0 / 60)
        }
        XCTAssertGreaterThan(try host.place("card").x, 150)
        XCTAssertTrue(host.physics.pointerUp(at: CGPoint(x: 196, y: 96)))
        XCTAssertFalse(host.physics.holdsPointer)
        XCTAssertEqual(host.events.first, "drag card 108.0 96.0")
        XCTAssertTrue(host.events.last?.hasPrefix("drop card 196.0 96.0") == true)
        let released = try host.place("card").x
        host.run(0.2)
        XCTAssertGreaterThan(try host.place("card").x, released + 30)
        XCTAssertFalse(host.physics.pointerDragged(to: .zero))
        XCTAssertFalse(host.physics.pointerUp(at: .zero))
        XCTAssertFalse(host.physics.pointerDown(at: CGPoint(x: 500, y: 100)))
    }

    func testAnUntrustedDocumentGetsItsLimits() throws {
        let host = try Host("""
        Physics(gravity: [0, 0]) {
            for i in range(300) key i { Rect().frame(width: 4, height: 4).offset(x: (i % 60) * 6, y: (i / 60) * 6).body(.dynamic).joint(kind: .spring) }
        }.frame(width: 400, height: 600)
        """, trust: .untrusted)
        XCTAssertEqual(host.physics.bodies.count, 200)
        XCTAssertEqual(host.physics.stats.joints, 100)
        var clock: UInt64 = 0
        host.physics.uptimeNanoseconds = { clock += 5_000_000; return clock }
        host.run(29.0 / 60)
        XCTAssertFalse(host.physics.stats.paused)
        host.run(1.0 / 60)
        XCTAssertTrue(host.physics.stats.paused)
        XCTAssertTrue(host.frames.isEmpty)
    }

    func testABudgetIsSharedByTheContainers() throws {
        var budget = LoomEffectBudget.plugin
        (budget.bodies, budget.containers) = (3, 2)
        let host = try Host("VStack { for i in range(3) key i { Physics { Rect().frame(width: 9, height: 9).body(.dynamic) Rect().frame(width: 9, height: 9).body(.dynamic) }.frame(width: 90, height: 90) } }", budget: budget)
        XCTAssertEqual(host.physics.worlds.map(\.bodies.count), [2, 1])
        XCTAssertEqual(host.physics.worlds[1].stats.refusedBodies, 1)
    }

    func testTheSameStepsGiveTheSamePlaces() throws {
        func places() throws -> [CGPoint] {
            let host = try Host("""
            Physics(seed: 7) {
                for i in range(12) key i { Rect().frame(width: 20, height: 14).offset(x: 40 + i * 9, y: i * 24).rotation(i * 11).body(.dynamic, restitution: 0.4).id("b\\(i)") }
            }.frame(width: 300, height: 400)
            """)
            host.run(0.5)
            host.physics.perform("p2d.shake", [.int(900)])
            host.physics.perform("p2d.toss", [.string("b3")])
            host.run(1)
            return try (0..<12).map { try host.place("b\($0)") }
        }
        XCTAssertEqual(try places(), try places())
    }

    func testActionsQueriesAndSources() throws {
        let host = try Host("""
        import p2d
        state at = [0, 0] from p2d.position("a", 0)
        state tilt = 0 from p2d.angle("a", 0)
        state all = [:] from p2d.positions(0)
        on arrive(id) {}
        Physics(gravity: [0, 0]) {
            Rect().frame(width: 40, height: 40).offset(x: 80, y: 80).body(.dynamic).id("a")
            Rect().frame(width: 40, height: 40).offset(x: 280, y: 80).body(.kinematic).id("lift")
        }.frame(width: 400, height: 600)
        """)
        let p = host.physics
        p.perform("p2d.velocity", [.string("a"), .int(120), .int(0)])
        p.perform("p2d.spin", [.string("a"), .int(90)])
        p.perform("p2d.glide", [.string("lift"), .int(300), .int(200), .double(0.5)])
        host.run(0.5)
        XCTAssertEqual(try host.place("a").x, 160, accuracy: 1)
        XCTAssertEqual(try host.place("lift"), CGPoint(x: 300, y: 200))
        XCTAssertEqual(host.events, ["arrive lift"])
        XCTAssertEqual(host.runtime.value(of: "at")?.asList?.first?.asDouble ?? 0, 160, accuracy: 1)
        XCTAssertEqual(host.runtime.value(of: "tilt")?.asDouble ?? 0, 44, accuracy: 1.5)
        guard case let .record(all) = host.runtime.value(of: "all") else { return XCTFail("positions") }
        XCTAssertEqual(all["lift"]?.asList?.count, 3)
        XCTAssertEqual(p.query("p2d.pointQuery", [.int(300), .int(200)]), .string("lift"))
        XCTAssertEqual(p.query("p2d.pointQuery", [.int(20), .int(500)]), .null)
        guard case let .record(ray) = p.query("p2d.raycast", [.int(300), .int(400), .int(300), .int(100)]) else { return XCTFail("raycast") }
        XCTAssertEqual(ray["id"], .string("lift"))
        XCTAssertEqual(ray["y"]?.asDouble ?? 0, 220, accuracy: 0.5)
        XCTAssertEqual(p.query("p2d.regionQuery", [.int(0), .int(0), .int(400), .int(600)]), .list([.string("a"), .string("lift")]))
        p.perform("p2d.place", [.string("a"), .int(60), .int(70), .int(30)])
        XCTAssertEqual(try host.place("a"), CGPoint(x: 60, y: 70))
        p.perform("p2d.reset", [])
        XCTAssertEqual(try host.place("a"), CGPoint(x: 100, y: 100))
        for bad: [Value] in [[], [.string("a")], [.string("a"), .double(.nan), .double(.nan)], [.string("nobody"), .int(1), .int(1)], [.null, .null, .null]] {
            for f in LoomStandardLibrary.p2d.functions where f.name != "p2d.reset" {
                p.perform(f.name, bad)
                _ = p.query(f.name, bad)
            }
        }
        host.run(0.2)
        XCTAssertTrue(try host.place("lift").x.isFinite)
    }

    func testJointsHoldFollowAndBreak() throws {
        let host = try Host("""
        state x = 100
        on physicsBreak(id, kind, amount) {}
        Physics {
            HStack(spacing: 0) {
                Rect().frame(width: x, height: 20)
                Circle().frame(width: 20, height: 20).body(.dynamic, gravityScale: 0).joint(kind: .spring, hertz: 4).id("held")
            }
            Circle().frame(width: 20, height: 20).offset(x: 250, y: 100).body(.dynamic).joint(kind: .rope, anchor: [260, 40], max: 80, links: 6).id("chain")
            Circle().frame(width: 20, height: 20).offset(x: 350, y: 100).body(.dynamic).joint(kind: .distance, anchor: [360, 60], breakImpulse: 0.0001).id("weak")
        }.frame(width: 400, height: 600)
        """)
        XCTAssertEqual(host.physics.stats.joints, 10)
        host.run(1)
        XCTAssertTrue(host.events.contains { $0.hasPrefix("physicsBreak weak joint") })
        XCTAssertEqual(host.physics.stats.joints, 9)
        XCTAssertLessThan(try host.place("chain").y, 135)
        let container = try XCTUnwrap(host.physics.container)
        XCTAssertEqual(host.physics.chainLines(in: container).first?.points.count, 7)
        host.set("x", .int(160))
        host.run(2)
        XCTAssertEqual(try host.place("held").x, 170, accuracy: 2)
    }

    func testExtrasStayViewsWithoutABodyOnAPortableHost() throws {
        let host = try Host("""
        import p2d
        Physics {
            Circle().frame(width: 40, height: 40).body(.soft).id("soft")
            Rect().frame(width: 40, height: 40).body(.cloth, pinned: true).id("cloth")
            Text("hop").letters().id("word")
            Rect().frame(width: 10, height: 10).body(.dynamic).id("box")
        }.frame(width: 200, height: 200)
        """)
        XCTAssertEqual(host.physics.bodies.map(\.element.style.id), ["box"])
        for id in ["soft", "cloth", "word"] { XCTAssertNil(host.physics.pose(of: try XCTUnwrap(host.element(withId: id)))) }
        host.physics.perform("p2d.jump", [.string("word")])
        host.physics.perform("p2d.burst", [.int(1), .int(1)])
        host.run(2)
        XCTAssertTrue(host.frames.isEmpty)
    }

    func testRemovingTheContainerEmptiesTheWorld() throws {
        let host = try Host("state on = true\nVStack { if on { Physics { Rect().frame(width: 10, height: 10).body(.dynamic) }.frame(width: 90, height: 90) } }")
        weak var old = host.physics.world
        XCTAssertEqual(host.physics.world.bodyCount, 2)
        XCTAssertEqual(host.frames.count, 1)
        host.set("on", .bool(false))
        XCTAssertNil(old)
        XCTAssertEqual(host.physics.world.bodyCount, 0)
        XCTAssertTrue(host.frames.isEmpty)
        host.set("on", .bool(true))
        XCTAssertEqual(host.physics.world.bodyCount, 2)
        XCTAssertEqual(host.frames.count, 1)
    }

    private static let art = """
    import p2d
    pixels heroArt(palette: ["r": "#ff0000", "b": "#0000ff"], size: [4, 2], data: "rrbb rrbb")
    pixels tiles(palette: ["g": "#00ff00", "w": "#ffffff"], size: [4, 2], data: "gwww gggg")
    spritesheet hero(image: "heroArt", frame: 2, clips: [
        "idle": ["frames": [0], "fps": 0],
        "walk": ["frames": [0, 1], "fps": 10, "events": ["1": "step"]],
        "hop": ["frames": [1], "fps": 10, "loop": false]
    ])

    """

    private func shown(_ host: Host, _ id: String) throws -> LoomSpritePicture { try XCTUnwrap(host.physics.sprite(of: try XCTUnwrap(host.element(withId: id)))) }

    private func texel(_ pixels: LoomGamePixels?, _ x: Int, _ y: Int) throws -> [UInt8] {
        let pixels = try XCTUnwrap(pixels), at = (y * pixels.width + x) * 4
        return Array(pixels.bytes[at..<at + 4])
    }

    func testTheCameraFollowsItsTargetAndMovesThePointer() throws {
        let host = try Host("""
        import p2d
        state on = true
        state camera = true
        VStack { if on {
            Physics(gravity: [0, 0], bounds: false, camera: camera ? .follow("hero", zoom: 2, smoothing: 0) : null) {
                Rect().frame(width: 10, height: 10).offset(x: 295, y: 195).body(.dynamic, drag: true).id("hero")
            }.frame(width: 100, height: 80).id("world")
        } }
        """)
        let world = try XCTUnwrap(host.element(withId: "world"))
        let camera = try XCTUnwrap(host.physics.camera(of: world))
        XCTAssertEqual(camera.zoom, 2)
        XCTAssertEqual(camera.offset, CGPoint(x: 50 - 300 * 2, y: 40 - 200 * 2))
        XCTAssertNil(host.physics.camera(of: host.runtime.root))
        guard case let .record(view) = host.physics.query("p2d.camera", []) else { return XCTFail("no camera") }
        XCTAssertEqual([view["x"], view["y"], view["w"], view["h"]].map { $0?.asDouble }, [275, 180, 50, 40])
        XCTAssertTrue(host.physics.pointerDown(at: CGPoint(x: world.frame.minX + 50, y: world.frame.minY + 40)))
        XCTAssertTrue(host.physics.holdsPointer)
        host.physics.pointerCancelled()
        host.physics.perform("p2d.velocity", [.string("hero"), .int(60), .int(0)])
        host.run(0.5)
        XCTAssertEqual(try host.place("hero").x, 330, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(host.physics.camera(of: world)).offset.x, CGFloat(50 - 2 * (try host.place("hero").x)), accuracy: 3)
        host.set("on", .bool(false))
        host.set("on", .bool(true))
        XCTAssertNotNil(host.physics.camera(of: try XCTUnwrap(host.element(withId: "world"))))
        host.set("camera", .bool(false))
        XCTAssertNil(host.physics.camera(of: try XCTUnwrap(host.element(withId: "world"))))
        XCTAssertEqual(host.physics.query("p2d.camera", []), .null)
    }

    func testAStillCameraMovesWithItsPointAndLetsTheClockRest() throws {
        let host = try Host("""
        import p2d
        state x = 100
        VStack { Physics(bounds: false, paused: true, camera: .fixed(at: [x, 50])) { Rect().frame(width: 10, height: 10).body(.dynamic) }.frame(width: 100, height: 100).id("world") }
        """)
        let world = try XCTUnwrap(host.element(withId: "world"))
        XCTAssertEqual(host.physics.camera(of: world)?.offset, CGPoint(x: -50, y: 0))
        host.set("x", .int(300))
        XCTAssertEqual(host.physics.camera(of: world)?.offset, CGPoint(x: -250, y: 0))
        XCTAssertTrue(host.frames.isEmpty)
    }

    func testSpritesPlayTheirClipsAndLetTheClockRest() throws {
        let host = try Host(Self.art + """
        state clip = "idle"
        state shown = true
        on spriteEvent(name, id, clip) {}
        on spriteEnd(id, clip) {}
        VStack {
            if shown { Sprite("hero", clip: clip, scale: 3).id("free") }
            Physics(gravity: [0, 0], bounds: false) { Sprite("hero", flip: true).id("still") }.frame(width: 100, height: 100)
        }
        """)
        XCTAssertEqual(host.element(withId: "free")?.frame.size, CGSize(width: 6, height: 6))
        XCTAssertTrue(host.frames.isEmpty)
        let free = try shown(host, "free")
        XCTAssertEqual(free.part, LoomPixelRect(x: 0, y: 0, width: 2, height: 2))
        XCTAssertFalse(free.flipped)
        XCTAssertTrue(try shown(host, "still").flipped)
        XCTAssertEqual(try texel(free.atlas.pixels(), 0, 0), [255, 0, 0, 255])
        XCTAssertEqual(try texel(free.atlas.pixels(), 3, 1), [0, 0, 255, 255])

        host.set("clip", .string("walk"))
        XCTAssertEqual(host.frames.count, 1)
        host.run(0.15)
        XCTAssertEqual(try shown(host, "free").part.x, 2)
        XCTAssertEqual(host.events, ["spriteEvent step free walk"])
        host.run(0.1)
        XCTAssertEqual(try shown(host, "free").part.x, 0)

        host.set("clip", .string("idle"))
        host.run(0.1)
        XCTAssertTrue(host.frames.isEmpty)
        host.events = []
        host.pictureChanges = 0
        host.physics.perform("p2d.play", [.string("free"), .string("hop")])
        XCTAssertEqual(try shown(host, "free").part.x, 2)
        XCTAssertEqual(host.pictureChanges, 1)
        host.run(0.3)
        XCTAssertEqual(host.events, ["spriteEnd free hop"])
        XCTAssertTrue(host.frames.isEmpty)

        let gone = try XCTUnwrap(host.element(withId: "free"))
        host.set("shown", .bool(false))
        XCTAssertNil(host.physics.sprite(of: gone))
        XCTAssertNotNil(try shown(host, "still"))
    }

    func testASpriteFacesTheWayItsBodyWalks() throws {
        let host = try Host(Self.art + """
        Physics(gravity: [0, 0], bounds: false) { Sprite("hero").offset(x: 80, y: 40).body(.dynamic).id("cow") }.frame(width: 100, height: 100)
        """)
        XCTAssertFalse(try shown(host, "cow").flipped)
        host.physics.perform("p2d.steer", [.string("cow"), .int(20), .int(40), .int(60)])
        host.run(0.15)
        XCTAssertTrue(try shown(host, "cow").flipped)
        XCTAssertEqual(try shown(host, "cow").part.x, 2)
    }

    private static let level = art + """
    tilemap level(tileset: "tiles", tile: 2, legend: ["#": 0, "^": 1], collision: ["#": .solid], triggers: ["^": "spikes"], markers: ["@": "spawn"], data: \"\"\"
    ....................
    @...................
    .........^..........
    ########################################
    \"\"\")

    """

    func testTilemapsCollideAnswerAndFollowSetTile() throws {
        let host = try Host(Self.level + """
        on sensor(a, b) {}
        VStack {
            Physics(gravity: [0, 600], bounds: false) {
                Tilemap("level", scale: 5).id("map")
                Rect().frame(width: 8, height: 8).offset(x: 91, y: 0).body(.dynamic).id("box")
            }.frame(width: 200, height: 100)
        }
        """)
        let physics = host.physics
        XCTAssertEqual(host.element(withId: "map")?.frame.size, CGSize(width: 400, height: 40))
        host.run(1.5)
        XCTAssertEqual(try host.place("box").y, 26, accuracy: 0.6)
        XCTAssertEqual(host.events, ["sensor spikes box"])
        XCTAssertTrue(host.frames.isEmpty)
        XCTAssertEqual(physics.query("p2d.tile", [.int(95), .int(35)]), .int(1))
        XCTAssertEqual(physics.query("p2d.objects", [.string("spawn")]).asList?.count, 1)
        XCTAssertNotEqual(physics.query("p2d.path", [.int(5), .int(5), .int(150), .int(25)]), .null)
        guard case let .record(ray) = physics.query("p2d.raycast", [.int(15), .int(0), .int(15), .int(90)]) else { return XCTFail("no hit") }
        XCTAssertEqual(try XCTUnwrap(ray["y"]?.asDouble), 30, accuracy: 0.5)

        let map = try XCTUnwrap(host.element(withId: "map")), before = try XCTUnwrap(physics.tilemap(of: map))
        XCTAssertEqual(before.chunks.map(\.index), [0, 1])
        XCTAssertEqual(before.chunks.map(\.frame), [CGRect(x: 0, y: 0, width: 160, height: 160), CGRect(x: 160, y: 0, width: 160, height: 160)])
        for tile in 8...10 { physics.perform("p2d.setTile", [.int(tile * 10 + 5), .int(35), .int(0)]) }
        XCTAssertEqual(host.pictureChanges, 3)
        let after = try XCTUnwrap(physics.tilemap(of: map))
        XCTAssertGreaterThan(after.chunks[0].change, before.chunks[0].change)
        XCTAssertEqual(after.chunks[1].change, before.chunks[1].change)
        XCTAssertEqual(physics.query("p2d.tile", [.int(95), .int(35)]), .int(0))
        host.run(0.5)
        XCTAssertGreaterThan(try host.place("box").y, 60)
    }

    func testAMapThatComesBackIsANewPicture() throws {
        let host = try Host(Self.level + """
        state on = true
        state shown = true
        VStack { if on { Physics(bounds: false) { if shown { Tilemap("level").id("map") } }.frame(width: 100, height: 100) } }
        """)
        func change() throws -> Int { try XCTUnwrap(host.physics.tilemap(of: try XCTUnwrap(host.element(withId: "map")))?.chunks.first).change }
        var changes = [try change()]
        for name in ["shown", "on"] {
            host.set(name, .bool(false))
            XCTAssertTrue(host.physics.game.tilemaps.isEmpty)
            XCTAssertTrue(host.physics.game.tileBodies.isEmpty)
            XCTAssertEqual(host.physics.world.bodyCount, 0)
            host.set(name, .bool(true))
            changes.append(try change())
            XCTAssertGreaterThan(host.physics.world.bodyCount, 0)
        }
        XCTAssertEqual(changes, Array(Set(changes)).sorted())
    }

    func testOnlyTheChunksUnderTheCameraAreShown() throws {
        let rows = Array(repeating: String(repeating: "#", count: 80), count: 60).joined(separator: "\n")
        let host = try Host(Self.art + """
        tilemap board(tileset: "tiles", tile: 2, legend: ["#": 0], data: \"\"\"
        \(rows)
        \"\"\")
        state x = 0
        VStack { Physics(paused: true, bounds: false, camera: .fixed(at: [x, 0])) { Tilemap("board", scale: 4).id("map") }.frame(width: 100, height: 100) }
        """)
        func chunks() throws -> [Int] { try XCTUnwrap(host.physics.tilemap(of: try XCTUnwrap(host.element(withId: "map")))).chunks.map(\.index) }
        XCTAssertEqual(try chunks(), [0])
        host.set("x", .int(300))
        XCTAssertEqual(try chunks(), [1, 2, 3])
        host.set("x", .int(5000))
        XCTAssertEqual(try chunks(), [])
    }

    func testTilesKeepTheirTurnsOrderAndOpacityAtEverySize() throws {
        let turns = (0..<8).map { ($0 & 1 != 0 ? LoomTilemap.flipHorizontal : 0) | ($0 & 2 != 0 ? LoomTilemap.flipVertical : 0) | ($0 & 4 != 0 ? LoomTilemap.flipDiagonal : 0) }
        let gids = turns.map { String($0 | 1) }.joined(separator: ","), over = turns.map { _ in "2" }.joined(separator: ",")
        let host = try Host("""
        import p2d
        pixels four(palette: ["r": "#ff0000", "g": "#00ff00", "b": "#0000ff", "w": "#ffffff"], size: [4, 2], data: "rgw. bw..")
        tilemap board(tiled: \"\"\"
        {"width":8,"height":1,"tilewidth":2,"tileheight":2,"orientation":"orthogonal",
         "tilesets":[{"firstgid":1,"image":"four","imagewidth":4,"imageheight":2,"tilewidth":2,"tileheight":2,"columns":2,"tilecount":2}],
         "layers":[{"type":"tilelayer","name":"ground","width":8,"height":1,"data":[\(gids)]},{"type":"tilelayer","name":"over","opacity":0.5,"width":8,"height":1,"data":[\(over)]}]}
        \"\"\")
        Physics(bounds: false) { Tilemap("board").id("map") }.frame(width: 100, height: 100)
        """)
        let map = try XCTUnwrap(host.physics.tilemap(of: try XCTUnwrap(host.element(withId: "map")))), chunk = try XCTUnwrap(map.chunks.first)
        XCTAssertEqual([map.chunkWidth, map.chunkHeight], [32, 32])
        let atlases = map.atlases.map { $0.pixels() }, whole = LoomPixelRect(x: 0, y: 0, width: 32, height: 32)
        let native = try XCTUnwrap(map.pixels(of: chunk, whole, width: 32, height: 32, atlases: atlases))
        let r: [UInt8] = [255, 0, 0, 255], g: [UInt8] = [0, 255, 0, 255], b: [UInt8] = [0, 0, 255, 255], w: [UInt8] = [255, 255, 255, 255]
        let faces = [[r, g, b, w], [g, r, w, b], [b, w, r, g], [w, b, g, r], [r, b, g, w], [b, r, w, g], [g, w, r, b], [w, g, b, r]]
        for (tile, face) in faces.enumerated() {
            let lit = face[0].map { (channel: UInt8) -> UInt8 in channel == 255 ? 255 : 128 }
            XCTAssertEqual(try texel(native, tile * 2, 0), lit, "\(tile)")
            XCTAssertEqual([try texel(native, tile * 2 + 1, 0), try texel(native, tile * 2, 1), try texel(native, tile * 2 + 1, 1)], Array(face[1...]), "\(tile)")
        }
        XCTAssertEqual(try texel(native, 16, 0), [0, 0, 0, 0])
        XCTAssertEqual(try texel(native, 0, 2), [0, 0, 0, 0])
        for (part, width, height) in [(whole, 96, 64), (whole, 47, 71), (LoomPixelRect(x: 0, y: 0, width: 16, height: 2), 9, 1), (LoomPixelRect(x: 3, y: 0, width: 10, height: 2), 33, 7), (LoomPixelRect(x: 5, y: 1, width: 1, height: 1), 4, 4)] {
            XCTAssertEqual(map.pixels(of: chunk, part, width: width, height: height, atlases: atlases)?.bytes, native.scaled(part, width: width, height: height)?.bytes, "\(part) \(width) \(height)")
        }
        XCTAssertNil(map.pixels(of: chunk, LoomPixelRect(x: 0, y: 8, width: 32, height: 8), width: 32, height: 8, atlases: atlases))
        XCTAssertNil(map.pixels(of: chunk, whole, width: 32, height: 32, atlases: [nil]))
    }

    func testAPictureIsEnlargedByWholePixels() throws {
        let pixels = try XCTUnwrap(LoomGamePixels(width: 3, height: 1, bytes: [1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3]))
        func columns(_ part: LoomPixelRect, _ width: Int, flipped: Bool = false) -> [UInt8]? {
            guard let made = pixels.scaled(part, width: width, height: 2, flipped: flipped) else { return nil }
            return (0..<width).map { (column: Int) -> UInt8 in made.bytes[(width + column) * 4] }
        }
        let whole = LoomPixelRect(x: 0, y: 0, width: 3, height: 1)
        XCTAssertEqual(columns(whole, 6), [1, 1, 2, 2, 3, 3])
        XCTAssertEqual(columns(whole, 6, flipped: true), [3, 3, 2, 2, 1, 1])
        XCTAssertEqual(columns(whole, 4), [1, 2, 2, 3])
        XCTAssertEqual(columns(LoomPixelRect(x: 1, y: 0, width: 2, height: 1), 4), [2, 2, 3, 3])
        XCTAssertNil(columns(LoomPixelRect(x: 2, y: 0, width: 2, height: 1), 4))
        XCTAssertNil(columns(whole, 0))
        XCTAssertNil(LoomGamePixels(width: 2, height: 2, bytes: [0]))
    }
}
