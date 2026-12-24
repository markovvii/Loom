import Foundation
import LoomCore
import LoomDeformables
import LoomGame
import LoomSIMD
import LoomUI

public struct LoomBodyPose: Equatable {
    public var dx: CGFloat
    public var dy: CGFloat
    public var cos: CGFloat
    public var sin: CGFloat
}

public struct LoomChainLine {
    public let points: [CGPoint]
    public let width: CGFloat
    public let color: Value?
}

public class LoomPhysicsSimulation {
    typealias Config = P2Configuration

    struct Steering {
        var target: V2
        var speed: Float
        var acceleration: Float
    }

    struct Body {
        var id: Int32
        let element: Element
        var spec: Value
        var size: CGSize
        var layoutCenter: CGPoint
        var layoutStart = CGPoint.zero
        var dynamic: Bool
        var drag: Bool
        var shown: Bool
        var joint: Value = .null
        var jointsBuilt = true
        var plain = true
        var drive: Drive?
        var category: UInt32 = 1
        var mask: UInt32 = .max
        var gravityScale: Float = 1
        var breakImpulse: Float = 0
        var awakeLast = true
        var brokenJoints: Set<Int> = []
        var steering: Steering?
        var facing: Float = 1
        var walking = false
    }

    struct Drive {
        var destination: V2
        var steps: Int
    }

    struct JointRecord {
        var owner: Int32
        var target: Int32
        var anchorId: String
        var follows: Bool
        var origin: V2
        var joints: [Int32]
        var links: [Int32] = []
        var linkHalf: Float = 0
        var linkWidth: Float = 0
        var color: Value?
        var drawing: P2RopeDrawing?
        var localA: V2 = .zero
        var base: V2 = .zero
        var breakImpulse: Float = 0
        var coupling: P2Coupling?
        var slot: Int = 0
        var count: Int { joints.count + (coupling == nil ? 0 : 1) }
    }

    struct Watcher {
        var name: String
        var id: String
        var everyMs: Double
        var last: Double
        var emit: (Value) -> Void
    }

    static let frameBudgetMs: [LoomTrust: Double] = [.untrusted: 4, .user: 8, .app: 12]
    static let slowFramesToPause = 30
    static let maxStepsPerFrame = 4
    static let maxEventsPerFrame = 16

    public static func applies(to document: Document) -> Bool {
        document.nodes.contains { n in n.props.contains { $0.key == .physics || $0.key == .game } }
    }

    weak var host: LoomPhysicsHost?
    public private(set) var world = P2World()
    private let rules: LoomGameRules2D
    var game: LoomGameRules2D { rules }
    var config = Config()
    var configValue: Value = .null
    public internal(set) weak var container: Element?
    var containerSize = CGSize.zero
    var boundsBody: Int32 = -1
    var bodies: [Body] = []
    var index: [ObjectIdentifier: Int] = [:]
    var byBody: [Int32: Int] = [:]
    var fields: [LoomPhysicsField] = []
    var eventPairs: [(UInt32, UInt32)] = []
    var brokenBodies: [ObjectIdentifier: Value] = [:]
    var pendingPhysicsNotes: [(String, [Value])] = []
    var stopFrames: (() -> Void)?
    var mouseJoint: Int32 = -1
    var pressed: (element: Element, start: CGPoint, moved: Bool)?
    var dragSamples: (CGPoint, Double, CGPoint, Double)?
    var pointerActions: UInt64 = 0
    weak var pressedWorld: LoomPhysicsSimulation?
    var rng: UInt64 = 1
    let handlers: Set<String>
    let ticking: Bool
    let usesJoints: Bool
    let usesBodies: Bool
    let usesGame: Bool
    var wasAwake = false
    var slowFrames = 0
    var records: [JointRecord] = []
    var pendingJoints = false
    var hasBreakableJoints = false
    var hasBreakableBodies = false
    var hasCouplings = false
    var anchors: [String: CGPoint] = [:]
    var watchers: [Int: Watcher] = [:]
    var watcherOrder: [Int] = []
    var nextWatcher = 0
    var clock: Double = 0
    var lastTick: Double = 0
    var driveCount = 0
    var steerCount = 0
    var movingCount = 0
    var arrivals: [String] = []
    var scrollOffsets: [ObjectIdentifier: CGPoint] = [:]
    var heldKeyNames: [UInt16: String] = [:]
    private var shownAlpha: Float = 1
    private var tilemapSeen = Set<ObjectIdentifier>()
    weak var owner: LoomPhysicsSimulation?
    var followers: [LoomPhysicsSimulation] = []
    var assigned: Element?
    var containerOrder: [ObjectIdentifier] = []
    var appliedBudget: LoomEffectBudget?
    var uptimeNanoseconds: () -> UInt64 = LoomTraceClock.uptimeNanoseconds
    var pointerTime: () -> Double = LoomTraceClock.uptime
    public var drivesDocumentClock: Bool {
        worlds.contains { world in
            world.stopFrames != nil && (world.ticking || world.game.fixedTicking && world.game.clock.timeScale > 0)
        }
    }

    public internal(set) var stats = LoomPhysicsStats()
    public var onFrame: ((LoomPhysicsStats) -> Void)?

    public convenience init(host: LoomPhysicsHost, document: Document, pointerTime: @escaping () -> Double) {
        self.init(host: host, document: document, rules: LoomGameRules2D())
        self.pointerTime = pointerTime
    }

    init(host: LoomPhysicsHost, document: Document, rules: LoomGameRules2D) {
        func uses(_ key: PropKey) -> Bool { document.nodes.contains { n in n.props.contains { $0.key == key } } }
        self.host = host
        self.rules = rules
        handlers = Set(document.handlers.map { $0.name })
        ticking = handlers.contains("tick")
        usesJoints = uses(.joint)
        usesBodies = uses(.body)
        usesGame = uses(.game)
        world.def.enableSleep = true
    }

    deinit { stopFrames?() }

    func makeSecondary(_ host: LoomPhysicsHost) -> LoomPhysicsSimulation {
        let made = LoomPhysicsSimulation(host: host, document: host.runtime.document, rules: LoomGameRules2D())
        made.pointerTime = pointerTime
        made.uptimeNanoseconds = uptimeNanoseconds
        return made
    }

    var hasExtras: Bool { false }
    var extraBodies: Int { 0 }
    func admitRun() -> Bool { true }
    func admitsFrame() -> Bool { true }
    func budgetChanged() {}
    func configurationChanges(to next: Config) {}
    func containerFound(_ c: Element) {}
    func spriteDrawing() -> P2GameDrawing? { nil }
    func tilemapDrawing() -> P2GameDrawing? { nil }
    func showSprite(_ i: Int) {}
    func showTilemap(_ i: Int) {}
    func loadAtlas(_ key: String, _ image: String, _ pixels: LoomPixelArt?) { game.arts[key] = pixels }
    @discardableResult func showCamera(_ view: P2CameraView?) -> Bool { true }
    func takesExtraBody(_ e: Element, spec: LoomRecord, parent: CGPoint, at origin: CGPoint, changed: inout Bool) -> Bool {
        P2BodyPlan.isLetters(e.style.body) || spec["type"]?.asString.flatMap(ParticleKind.init(rawValue:)) != nil
    }
    func finishSync() { if cameraView == nil { applyCamera(1) } }
    func restingFrameChanged() { applyCamera(1) }
    func isPlain(_ e: Element) -> Bool { true }
    func bodyAdded(_ e: Element) {}
    func bodyReleased(_ b: Body) {}
    func bodyPlaced(_ e: Element) {}
    func hideBrokenBody(_ e: Element) {}
    func willStart() {}
    func didStop() {}
    func stopExtras() {}
    func releaseExtras() {}
    func detachExtras() {}
    func wakeExtras() {}
    func advanceExtras(_ elapsed: Double) -> [(String, [Value])] { [] }
    func accountsFrame(_ ms: Double, dt: Double, steps: Int) -> Bool { overBudget(ms, trust: host?.trust ?? .untrusted) }
    func accountsHandlers(_ ms: () -> Double, dt: Double) -> Bool { false }
    func didRest(stopped: Bool) {}
    func contentPoint(_ q: CGPoint) -> CGPoint { cameraView?.content(q) ?? q }
    func pressPoint(_ p: CGPoint) -> CGPoint? {
        guard let c = container, let q = host?.physicsPoint(p, in: c), CGRect(origin: .zero, size: c.frame.size).contains(q) else { return nil }
        return contentPoint(q)
    }
    func pointerWillPress() {}
    func grabsExtra(at q: CGPoint) -> Bool { false }
    func dragExtra(to q: CGPoint) {}
    func releaseExtra() {}
    func knowsExtra(_ id: String) -> Bool { game.sprites.contains { $0.element.style.id == id } }
    func extraTargets(_ id: String) -> [Int32]? { nil }
    func performExtra(_ name: String, _ args: [Value]) -> Bool { performGame(name, args) }
    func queryExtra(_ name: String, _ args: [Value]) -> Value? { queryGame(name, args) }
    func appendExtraIDs(from a: V2, to b: V2, into result: inout [String]) {}
    func nearestExtra(from a: V2, to b: V2, mask: UInt32, within fraction: Float) -> (fraction: Float, normal: V2, id: String)? { nil }
    func ropeDrawing(_ record: JointRecord) -> P2RopeDrawing? { nil }
    func ropeReleased(_ rope: P2RopeDrawing) {}

    func beginSync() {
        tilemapSeen.removeAll(keepingCapacity: true)
        guard usesGame, let host else { return }
        if owner == nil {
            syncSprites(host.runtime.root, skipping: Set(followers.compactMap { $0.assigned.map(ObjectIdentifier.init) }))
        } else if let c = assigned {
            syncSprites(c)
        }
    }

    func finishElements() {
        if !game.tilemaps.isEmpty { pruneTilemaps(tilemapSeen) }
    }

    func stepExtras(_ h: Double) {
        if !game.sprites.isEmpty { stepSprites(h) }
        if game.camera != nil { stepCamera(Float(h)) }
    }

    func scaleChanged() {
        for i in game.tilemaps.indices {
            game.tilemaps[i].spec = .null
            game.tilemaps[i].scale = 0
        }
    }

    func tileOwner(_ body: Int32) -> String? {
        guard let t = game.tileBodies[body], t < game.tilemaps.count else { return nil }
        return game.tilemaps[t].element?.style.id ?? ""
    }

    func tileSensorID(_ shape: Int32, _ body: Int32) -> String? {
        guard let i = game.tileBodies[body], i < game.tilemaps.count else { return nil }
        let u = Int(world.shapeUserData(shape))
        if u > 0, u <= game.tilemaps[i].triggers.count { return game.tilemaps[i].triggers[u - 1] }
        return game.tilemaps[i].element?.style.id
    }

    func containerLeft() {
        scrollOffsets.removeAll()
        pruneTilemaps([])
        if !game.sprites.isEmpty { startIfNeeded() }
        guard world.bodyCount > 0 else { return }
        let gravity = world.gravity
        world = P2World()
        world.def.enableSleep = true
        world.gravity = gravity
        boundsBody = -1
        containerSize = .zero
    }

    func showBodies(moved: Bool, settling: Bool, alpha: Float) -> Int {
        shownAlpha = settling ? 1 : alpha
        applyCamera(alpha)
        guard moved || settling else { return 0 }
        return bodies.reduce(0) { $0 + ($1.dynamic && world.isAwake($1.id) ? 1 : 0) }
    }

    public func pose(of element: Element) -> LoomBodyPose? {
        if let i = index[ObjectIdentifier(element)] { return pose(bodies[i], alpha: shownAlpha) }
        for w in followers { if let pose = w.pose(of: element) { return pose } }
        return nil
    }

    public func chainLines(in container: Element) -> [LoomChainLine] {
        guard let w = worlds.first(where: { $0.container === container }) else { return [] }
        return w.records.compactMap { $0.links.isEmpty ? nil : LoomChainLine(points: w.linePoints($0, alpha: w.shownAlpha), width: CGFloat($0.linkWidth), color: $0.color) }
    }

    public func isBroken(_ element: Element) -> Bool {
        brokenBodies[ObjectIdentifier(element)] != nil || followers.contains { $0.isBroken(element) }
    }

    @inline(__always) func pose(_ b: Body, alpha: Float) -> LoomBodyPose {
        let xf = world.interpolatedTransform(b.id, alpha: alpha)
        let s = CGFloat(config.scale)
        return LoomBodyPose(dx: CGFloat(xf.p.x) * s - b.layoutCenter.x, dy: CGFloat(xf.p.y) * s - b.layoutCenter.y, cos: CGFloat(xf.q.x), sin: CGFloat(xf.q.y))
    }

    public func detach() {
        for s in followers {
            s.detach()
            s.removeAll()
        }
        followers.removeAll()
        stopFrames?()
        stopFrames = nil
        detachExtras()
    }

    var worlds: [LoomPhysicsSimulation] {
        if let owner { return owner.worlds }
        return followers.isEmpty ? [self] : [self] + followers
    }

    var orderedWorlds: [LoomPhysicsSimulation] {
        let all = worlds
        guard all.count > 1 else { return all }
        let order = (owner ?? self).containerOrder
        func rank(_ w: LoomPhysicsSimulation) -> Int {
            guard let c = w.container else { return Int.max }
            return order.firstIndex(of: ObjectIdentifier(c)) ?? Int.max
        }
        return all.sorted { rank($0) < rank($1) }
    }

    func physicsContainers(_ root: Element, limit: Int) -> [Element] {
        if root.style.physics != .null { return [root] }
        var found: [Element] = []
        func visit(_ e: Element) {
            for child in e.children {
                guard found.count < limit else { return }
                if child.style.physics != .null { found.append(child) } else if child.kind != .scene3D { visit(child) }
            }
        }
        visit(root)
        return found
    }

    func assignContainers(_ found: [Element], _ host: LoomPhysicsHost) {
        var free = found
        for w in [self] + followers {
            if let c = w.container, c.style.physics != .null, let k = free.firstIndex(where: { $0 === c }) {
                w.assigned = c
                free.remove(at: k)
            } else {
                w.assigned = nil
            }
        }
        if assigned == nil, !free.isEmpty { assigned = free.removeFirst() }
        for w in followers where w.assigned == nil && !free.isEmpty { w.assigned = free.removeFirst() }
        for c in free {
            let w = makeSecondary(host)
            w.owner = self
            w.assigned = c
            followers.append(w)
        }
        for w in followers where w.assigned == nil {
            w.detach()
            w.removeAll()
        }
        followers.removeAll { $0.assigned == nil }
        containerOrder = found.map(ObjectIdentifier.init)
        stats.worlds = 1 + followers.count
    }

    public func sync() {
        guard owner == nil, let host else { return }
        assignContainers(physicsContainers(host.runtime.root, limit: host.effectBudget?.containers ?? 16), host)
        for w in [self] + followers { w.syncContainer(w.assigned) }
    }

    func syncContainer(_ found: Element?) {
        beginSync()
        guard let c = found, let host else {
            removeAll()
            containerLeft()
            return
        }
        if container !== c { game.cameraShown = CGPoint(x: CGFloat.nan, y: CGFloat.nan) }
        container = c
        if c.style.physics != configValue || appliedBudget != host.effectBudget { applyConfig(c.style.physics, host) }
        containerFound(c)
        if c.frame.size != containerSize {
            containerSize = c.frame.size
            resizeCamera()
            wakeExtras()
            rebuildBounds()
        }
        var seen = Set<ObjectIdentifier>(minimumCapacity: bodies.count)
        var brokenSeen: [ObjectIdentifier: Value] = [:]
        var changed = false
        let collect = usesJoints
        if collect { anchors.removeAll(keepingCapacity: true) }
        func walk(_ e: Element, _ origin: CGPoint) {
            for child in e.children {
                let o = CGPoint(x: origin.x + child.frame.minX, y: origin.y + child.frame.minY)
                if usesGame, !child.style.hidden, child.style.body == .null, case let .record(g) = child.style.game, g["kind"]?.asString == "tilemap" {
                    if syncTilemap(child, origin: o) { tilemapSeen.insert(ObjectIdentifier(child)) }
                    continue
                }
                if child.style.body != .null {
                    guard !child.style.hidden, case let .record(spec) = child.style.body else { continue }
                    let key = ObjectIdentifier(child)
                    let existing = index[key]
                    if let i = existing, bodies[i].spec == child.style.body, bodies[i].size == child.frame.size {
                        updateBody(at: i, element: child, origin: origin)
                    } else {
                        if takesExtraBody(child, spec: spec, parent: origin, at: o, changed: &changed) { continue }
                        if brokenBodies[key] == child.style.body {
                            brokenSeen[key] = child.style.body
                            hideBrokenBody(child)
                            continue
                        }
                        if let i = existing { remove(at: i) }
                        guard addBody(child, origin: origin, spec: spec) else { continue }
                        changed = true
                    }
                    seen.insert(key)
                } else {
                    if collect, !child.style.id.isEmpty { anchors[child.style.id] = CGPoint(x: o.x + child.frame.width / 2 + child.style.offsetX, y: o.y + child.frame.height / 2 + child.style.offsetY) }
                    walk(child, o)
                }
            }
        }
        walk(c, .zero)
        finishElements()
        brokenBodies = brokenSeen
        if seen.count != bodies.count {
            var i = bodies.count - 1
            while i >= 0 {
                if !seen.contains(ObjectIdentifier(bodies[i].element)) { remove(at: i); changed = true }
                i -= 1
            }
        }
        if usesJoints && (changed || pendingJoints || !records.isEmpty) {
            if syncJoints() { changed = true }
        }
        finishSync()
        if changed || ((ticking || game.wantsClock) && stopFrames == nil) { startIfNeeded() }
        if stopFrames == nil { restingFrameChanged() }
    }

    func isAttached(_ e: Element, _ root: Element) -> Bool {
        var p: Element? = e
        while let x = p, x !== root { p = x.parent }
        return p != nil
    }

    func applyConfig(_ v: Value, _ host: LoomPhysicsHost) {
        configValue = v
        if appliedBudget != host.effectBudget {
            appliedBudget = host.effectBudget
            stop()
            budgetChanged()
            if appliedBudget != nil { removeAll() }
        }
        var record: LoomRecord?
        if case let .record(r) = v { record = r }
        fields = LoomPhysicsField.parse(record?["fields"], dimensions: 2)
        eventPairs = LoomPhysicsMaterial.pairs(record?["eventPairs"])
        let c = Config(v, trust: host.trust, budget: host.effectBudget)
        configurationChanges(to: c)
        stats.continuous = c.continuous
        let rescale = c.scale != config.scale
        if c.displayHz != config.displayHz { stop() }
        let oldWorld = game.worldSize
        let oldBounds = config.bounds
        config = c
        applyGameConfig(record, host)
        if (oldWorld != game.worldSize || oldBounds != c.bounds) && containerSize != .zero { rebuildBounds() }
        rng = c.seed
        world.gravity = c.gravity / c.scale
        if rescale {
            scaleChanged()
            rebuildAll()
        }
        for b in bodies where b.dynamic { world.wake(b.id) }
        wakeExtras()
        if !c.paused {
            startIfNeeded()
        } else {
            stopExtras()
            stop()
        }
    }

    func applyGameConfig(_ r: LoomRecord?, _ host: LoomPhysicsHost) {
        let g = game
        let declared = (r?["layers"]?.asList ?? []).prefix(29).compactMap { $0.asString }
        if declared != g.declaredLayers {
            g.declaredLayers = declared
            g.layerNames = declared
        }
        g.clock.setHz(Int(config.hz.rounded()))
        let timeScale = r?["timeScale"]?.asDouble ?? 1
        let bounded = host.trust == .untrusted || host.effectBudget != nil
        g.clock.setTimeScale(bounded ? min(1, timeScale) : timeScale)
        g.clock.maxSteps = min(host.effectBudget?.stepsPerFrame ?? 16, Self.maxStepsPerFrame * max(1, Int(g.clock.timeScale.rounded(.up))))
        let cap = Loom2D.maxTicksPerSecond[host.trust] ?? 15
        let wanted = min(r?["tickHz"]?.asDouble ?? 60, cap)
        g.tickEvery = LoomFixedClock.ticksEvery(hz: g.clock.hz, tickHz: wanted)
        g.fixedTicking = handlers.contains("fixedTick")
        g.worldSize = P2Spec.worldSize(r?["world"])
        applyCameraConfig(r?["camera"])
    }

    var boundsSize: CGSize { game.worldSize ?? containerSize }

    func rebuildBounds() {
        if boundsBody >= 0 { world.destroyBody(boundsBody); boundsBody = -1 }
        let size = boundsSize
        guard config.bounds, size.width > 0, size.height > 0 else { return }
        let s = config.scale
        let w = Float(size.width) / s, h = Float(size.height) / s
        let t: Float = 2
        let b = world.createBody(P2BodyDef(type: .static))
        world.addShape(b, .box(halfWidth: w / 2 + t, halfHeight: t / 2, center: V2(w / 2, h + t / 2), angle: 0, radius: 0))
        world.addShape(b, .box(halfWidth: w / 2 + t, halfHeight: t / 2, center: V2(w / 2, -t / 2), angle: 0, radius: 0))
        world.addShape(b, .box(halfWidth: t / 2, halfHeight: h / 2 + t, center: V2(-t / 2, h / 2), angle: 0, radius: 0))
        world.addShape(b, .box(halfWidth: t / 2, halfHeight: h / 2 + t, center: V2(w + t / 2, h / 2), angle: 0, radius: 0))
        boundsBody = b
        for b in bodies where b.dynamic { world.wake(b.id) }
        startIfNeeded()
    }

    func recordAdmissionFailure(_ name: String, _ reason: String) {
        #if DEBUG || LOOM_DIAGNOSTICS
        host?.runtime.diagnostics?.record("invalid input", name, value: .string(reason))
        #endif
    }

    func center(of e: Element, origin: CGPoint) -> (layout: CGPoint, start: CGPoint) {
        let layout = CGPoint(x: origin.x + e.frame.midX, y: origin.y + e.frame.midY)
        return (layout, CGPoint(x: layout.x + e.style.offsetX, y: layout.y + e.style.offsetY))
    }

    private func updateBody(at i: Int, element e: Element, origin: CGPoint) {
        let (layout, start) = center(of: e, origin: origin)
        if bodies[i].joint != e.style.joint {
            dropJoints(owner: bodies[i].id)
            bodies[i].joint = e.style.joint
            bodies[i].brokenJoints.removeAll()
            bodies[i].jointsBuilt = e.style.joint == .null
            if !bodies[i].jointsBuilt { pendingJoints = true }
        }
        if bodies[i].layoutCenter != layout, bodies[i].joint != .null { followLayout(bodies[i].id, start) }
        bodies[i].layoutCenter = layout
        let type = world.bodyType(bodies[i].id)
        let p = V2(Float(start.x), Float(start.y)) / config.scale
        let moved = type == .static ? world.position(bodies[i].id) != p : type == .kinematic && bodies[i].layoutStart != start && game.controllerIndex(bodies[i].id) == nil
        bodies[i].layoutStart = start
        guard moved else { return }
        world.setTransform(bodies[i].id, position: p, angle: world.angle(bodies[i].id))
        wakeExtras()
        bodyPlaced(e)
        startIfNeeded()
    }

    private func addBody(_ e: Element, origin: CGPoint, spec r: LoomRecord) -> Bool {
        guard bodies.count < config.maxBodies, e.frame.width > 0, e.frame.height > 0 else { return false }
        let key = ObjectIdentifier(e)
        let (layout, start) = center(of: e, origin: origin)
        guard admitsBody(moving: P2BodyPlan.moves(r)) else {
            stats.refusedBodies += 1
            return false
        }
        let plan = P2BodyPlan(e, r, at: start, scale: config.scale, bits: game.bits)
        let id = world.createBody(plan.body)
        guard id >= 0 else {
            recordAdmissionFailure("Physics body", world.lastAdmissionError ?? "Invalid body")
            return false
        }
        guard world.addShape(id, plan.geometry, plan.shape) >= 0 else {
            world.destroyBody(id)
            recordAdmissionFailure("Physics body", world.lastAdmissionError ?? "Invalid shape")
            return false
        }
        if plan.isPlatformer { addController(body: id, element: e, spec: r, size: e.frame.size) }
        let i = bodies.count
        bodies.append(Body(id: id, element: e, spec: e.style.body, size: e.frame.size, layoutCenter: layout, layoutStart: start, dynamic: plan.type != .static, drag: plan.drag, shown: false, joint: e.style.joint, jointsBuilt: e.style.joint == .null, plain: isPlain(e),
                           category: plan.shape.categoryBits, mask: plan.shape.maskBits, gravityScale: plan.body.gravityScale,
                           breakImpulse: plan.breakImpulse,
                           awakeLast: world.isAwake(id)))
        hasBreakableBodies = hasBreakableBodies || bodies[i].breakImpulse > 0
        if plan.type != .static { movingCount += 1 }
        stats.movingBodies = movingCount
        if e.style.joint != .null { pendingJoints = true }
        index[key] = i
        byBody[id] = i
        bodyAdded(e)
        return true
    }

    func admitsBody(moving: Bool) -> Bool {
        guard let budget = host?.effectBudget else { return true }
        let all = worlds
        guard all.count > 1 || config.continuous else { return true }
        var total = 0, movingTotal = 0
        for w in all {
            total += w.bodies.count
            movingTotal += w.movingCount
        }
        guard config.continuous, let game = budget.continuous else { return total < budget.bodies }
        guard total < max(budget.bodies, game.bodies) else { return false }
        return moving ? movingTotal < game.movingBodies : total - movingTotal < game.staticBodies
    }

    func remove(at i: Int) {
        let b = bodies[i]
        if b.drive != nil { driveCount -= 1 }
        if b.steering != nil { steerCount -= 1 }
        if b.dynamic { movingCount -= 1 }
        stats.movingBodies = movingCount
        if !records.isEmpty { dropJoints(touching: b.id) }
        if !game.controllers.isEmpty { game.removeController(b.id) }
        if mouseJoint >= 0, pressed?.element === b.element {
            world.destroyJoint(mouseJoint)
            mouseJoint = -1
        }
        world.destroyBody(b.id)
        index[ObjectIdentifier(b.element)] = nil
        byBody[b.id] = nil
        bodyReleased(b)
        let last = bodies.count - 1
        if i != last {
            bodies[i] = bodies[last]
            index[ObjectIdentifier(bodies[i].element)] = i
            byBody[bodies[i].id] = i
        }
        bodies.removeLast()
    }

    func removeAll() {
        stopExtras()
        while !bodies.isEmpty { remove(at: bodies.count - 1) }
        brokenBodies.removeAll()
        stop()
        releaseExtras()
    }

    func rebuildAll() {
        removeAll()
        containerSize = .zero
        sync()
    }

    func startIfNeeded() {
        guard stopFrames == nil, !config.paused, let host, !bodies.isEmpty || mouseJoint >= 0 || ticking || game.wantsClock || hasExtras else { return }
        guard !world.isSleeping || mouseJoint >= 0 || ticking || driveCount > 0 || steerCount > 0 || !pendingPhysicsNotes.isEmpty || game.wantsClock || hasExtras else { return }
        guard admitRun() else { return }
        stats.running = true
        willStart()
        stopFrames = host.loomFrames(maxFps: config.displayHz) { [weak self] dt in self?.tick(dt) }
    }

    func stop() {
        stopFrames?()
        stopFrames = nil
        stats.running = false
        didStop()
    }

    public func tick(_ dt: Double) {
        guard let host, !config.paused else { stopExtras(); stop(); return }
        guard admitsFrame() else { stop(); return }
        let t0 = uptimeNanoseconds()
        let h = 1 / Double(game.clock.hz)
        clock += min(max(dt, 0), 0.25)
        let due = game.clock.advance(dt)
        let scaled = min(max(dt, 0), 0.25) * game.clock.timeScale
        var steps = 0
        var begins: [(String, String, Float)] = []
        var enters: [(String, String)] = []
        var notes = pendingPhysicsNotes
        pendingPhysicsNotes.removeAll(keepingCapacity: true)
        arrivals.removeAll(keepingCapacity: true)
        while steps < due {
            if game.fixedTicking && (game.clock.steps - Int64(due - steps)) % Int64(game.tickEvery) == 0 {
                host.handlePhysics("fixedTick", [.double(Double(game.tickEvery) / Double(game.clock.hz))])
            }
            if !game.controllers.isEmpty { stepControllers(Float(h)) }
            if !fields.isEmpty { applyFields() }
            if hasCouplings { solveCouplings(Float(h)) }
            world.step(Float(h), substeps: config.substeps)
            if driveCount > 0 { stepDrives() }
            if steerCount > 0 { stepSteering(Float(h)) }
            stepExtras(h)
            steps += 1
            if handlers.contains("sensor") {
                for e in world.sensorBeginEventsList where enters.count < Self.maxEventsPerFrame {
                    let (sensor, visitor) = sensorNames(e)
                    if !sensor.isEmpty || !visitor.isEmpty { enters.append((sensor, visitor)) }
                }
            }
            if handlers.contains("collide") {
                for e in world.contactBeginEvents where begins.count < Self.maxEventsPerFrame && reportsContact(e.bodyA, e.bodyB) {
                    let a = eventID(e.bodyA), b = eventID(e.bodyB)
                    if !a.isEmpty || !b.isEmpty { begins.append((a, b, e.speed * config.scale)) }
                }
            }
            collectPhysicsNotes(&notes)
        }
        stats.drawableWaitMs = 0
        notes.append(contentsOf: advanceExtras(scaled).prefix(max(0, Self.maxEventsPerFrame - notes.count)))
        let sleeping = world.isSleeping && mouseJoint < 0 && driveCount == 0 && steerCount == 0 && !hasExtras
        let settling = sleeping && (wasAwake || !ticking)
        stats.awake = showBodies(moved: steps > 0, settling: settling, alpha: game.clock.alpha)
        stats.frames += 1
        stats.steps += steps
        stats.bodies = bodies.count + extraBodies
        func spent() -> Double { max(0, Double(uptimeNanoseconds() - t0) / 1e6 - stats.drawableWaitMs) }
        let ms = spent()
        stats.lastFrameMs = ms
        stats.maxFrameMs = max(stats.maxFrameMs, ms)
        stats.totalFrameMs += ms
        if accountsFrame(ms, dt: dt, steps: steps) { return }
        for (a, b, speed) in begins {
            host.handlePhysics("collide", [.string(a), .string(b), .double(Double(speed))])
        }
        for (sensor, visitor) in enters { host.handlePhysics("sensor", [.string(sensor), .string(visitor)]) }
        for (name, args) in notes { host.handlePhysics(name, args) }
        dispatchGameNotes(host)
        let group = owner ?? self
        if !group.watchers.isEmpty { group.readBack(final: sleeping && wasAwake) }
        if ticking { runTick(host) }
        if accountsHandlers(spent, dt: dt) { return }
        onFrame?(stats)
        if sleeping {
            let stops = !ticking && !game.wantsClock
            if stops { stop() }
            didRest(stopped: stops)
            if wasAwake, handlers.contains("settle") { host.handlePhysics("settle", []) }
            wasAwake = false
        } else {
            wasAwake = true
        }
        for id in arrivals { host.handlePhysics("arrive", [.string(id)]) }
    }

    func runTick(_ host: LoomPhysicsHost) {
        let interval = 1 / (Loom2D.maxTicksPerSecond[host.trust] ?? 15)
        guard clock - lastTick >= interval * 0.999 else { return }
        let elapsed = min(clock - lastTick, 0.25)
        lastTick = clock
        stats.ticks += 1
        host.handlePhysics("tick", [.double((elapsed * 1000).rounded() / 1000)])
    }

    func overBudget(_ ms: Double, trust: LoomTrust) -> Bool {
        guard ms > Self.frameBudgetMs[trust] ?? 4 else {
            slowFrames = 0
            return false
        }
        slowFrames += 1
        guard slowFrames >= Self.slowFramesToPause else { return false }
        config.paused = true
        stats.paused = true
        stopExtras()
        stop()
        didRest(stopped: true)
        return true
    }

    func dispatchGameNotes(_ host: LoomPhysicsHost) {
        guard !game.notes.isEmpty else { return }
        let notes = game.notes
        game.notes.removeAll(keepingCapacity: true)
        for (name, args) in notes { host.handlePhysics(name, args) }
    }

    func random() -> Float {
        rng ^= rng << 13
        rng ^= rng >> 7
        rng ^= rng << 17
        return Float(rng % 10_000) / 10_000
    }

    public func followScrolls() {
        for w in [self] + followers where w.config.inertia > 0 {
            var e = w.container?.parent
            while let x = e {
                if x.kind.isScroll { w.scrolled(x) }
                e = x.parent
            }
        }
    }

    func scrolled(_ scroll: Element) {
        guard config.inertia > 0, let c = container else { return }
        let key = ObjectIdentifier(scroll)
        let now = scroll.scrollOffset
        guard let old = scrollOffsets[key] else {
            var p: Element? = c.parent
            while let x = p, x !== scroll { p = x.parent }
            if p != nil { scrollOffsets[key] = now }
            return
        }
        scrollOffsets[key] = now
        let k = CGFloat(config.inertia)
        let dx = max(-40, min(40, (now.x - old.x) * k)), dy = max(-40, min(40, (now.y - old.y) * k))
        guard dx != 0 || dy != 0 else { return }
        let d = V2(Float(dx), Float(dy)) / config.scale
        for b in bodies where b.dynamic && b.joint != .null {
            world.setTransform(b.id, position: world.position(b.id) + d, angle: world.angle(b.id))
            world.wake(b.id)
        }
        startIfNeeded()
    }
}
