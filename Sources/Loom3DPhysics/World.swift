import LoomWorkers
import Foundation
import LoomSIMD

public enum P3BodyType: UInt8 {
    case `static` = 0
    case kinematic = 1
    case dynamic = 2
}

public struct P3BodyDef {
    public var type: P3BodyType = .dynamic
    public var position: V3 = .zero
    public var rotation: Quat = Quat(ix: 0, iy: 0, iz: 0, r: 1)
    public var linearVelocity: V3 = .zero
    public var angularVelocity: V3 = .zero
    public var linearDamping: Float = 0
    public var angularDamping: Float = 0.05
    public var gravityScale: Float = 1
    public var bullet = false
    public var fixedRotation = false
    public var awake = true
    public var sleepEnabled = true
    public var userData: Int32 = 0
    public init(type: P3BodyType = .dynamic, position: V3 = .zero, rotation: Quat = Quat(ix: 0, iy: 0, iz: 0, r: 1)) {
        self.type = type
        self.position = position
        self.rotation = rotation
    }
}

public struct P3ShapeDef {
    public var density: Float = 1
    public var friction: Float = 0.6
    public var restitution: Float = 0
    public var isSensor = false
    public var enableEvents = false
    public var category: UInt32 = 1
    public var mask: UInt32 = 0xFFFF_FFFF
    public var position: V3 = .zero
    public var rotation: Quat = Quat(ix: 0, iy: 0, iz: 0, r: 1)
    public var userData: Int32 = 0
    public init(density: Float = 1, friction: Float = 0.6, restitution: Float = 0, isSensor: Bool = false, enableEvents: Bool = false) {
        self.density = density
        self.friction = friction
        self.restitution = restitution
        self.isSensor = isSensor
        self.enableEvents = enableEvents
    }
}

public struct P3ContactEvent: Equatable {
    public var shapeA: Int32
    public var shapeB: Int32
    public var bodyA: Int32
    public var bodyB: Int32
    public var point: V3
    public var normal: V3
    public var speed: Float
}

public struct P3RayHit: Equatable {
    public var shape: Int32
    public var body: Int32
    public var point: V3
    public var normal: V3
    public var fraction: Float
}

public struct P3WorldDef {
    public var gravity = V3(0, -9.81, 0)
    public var contactHertz: Float = 30
    public var contactDampingRatio: Float = 10
    public var jointHertz: Float = 60
    public var jointDampingRatio: Float = 5
    public var contactPushMaxVelocity: Float = 3
    public var restitutionThreshold: Float = 1
    public var maxLinearSpeed: Float = 400
    public var sleepThreshold: Float = 0.05
    public var timeToSleep: Float = 0.5
    public var enableSleep = true
    public var enableContinuous = true
    public var workers = 4
    public var parallelSolveBundles = 512
    public var limits = P3Limits.app
    public init(gravity: V3 = V3(0, -9.81, 0)) { self.gravity = gravity }
}

public struct P3Profile {
    public var pairs: Double = 0
    public var collide: Double = 0
    public var solve: Double = 0
    public var finalize: Double = 0
    public var continuous: Double = 0
    public var sleep: Double = 0
    public var total: Double = 0
    public init() {}
}

struct P3BodyFlags {
    static let alive: UInt32 = 1
    static let awake: UInt32 = 2
    static let dynamic: UInt32 = 4
    static let kinematic: UInt32 = 8
    static let bullet: UInt32 = 16
    static let sleepEnabled: UInt32 = 32
    static let fixedRotation: UInt32 = 64
}

struct P3BodyState {
    var v4 = SIMD4<Float>()
    var w4 = SIMD4<Float>()
    var dp4 = SIMD4<Float>()
    var dq = SIMD4<Float>(0, 0, 0, 1)

    var v: V3 {
        @inline(__always) get { V3(v4.x, v4.y, v4.z) }
        @inline(__always) set { v4 = SIMD4(newValue.x, newValue.y, newValue.z, v4.w) }
    }
    var w: V3 {
        @inline(__always) get { V3(w4.x, w4.y, w4.z) }
        @inline(__always) set { w4 = SIMD4(newValue.x, newValue.y, newValue.z, 0) }
    }
    var dp: V3 {
        @inline(__always) get { V3(dp4.x, dp4.y, dp4.z) }
        @inline(__always) set { dp4 = SIMD4(newValue.x, newValue.y, newValue.z, 0) }
    }
    var dqQuat: Quat {
        @inline(__always) get { Quat(vector: dq) }
        @inline(__always) set { dq = newValue.vector }
    }
    var flags: UInt32 {
        @inline(__always) get { v4.w.bitPattern }
        @inline(__always) set { v4.w = Float(bitPattern: newValue) }
    }
}

struct P3BodySim {
    var c: V3 = .zero
    var q: Quat = p3Identity
    var c0: V3 = .zero
    var q0: Quat = p3Identity
    var localCenter: V3 = .zero
    var force: V3 = .zero
    var torque: V3 = .zero
    var invInertiaLocal = M3(0)
    var invInertiaWorld = M3(0)
    var mass: Float = 0
    var invMass: Float = 0
    var linearDamping: Float = 0
    var angularDamping: Float = 0
    var gravityScale: Float = 1
    var sleepTime: Float = 0
    var minExtent: Float = 0
    var maxExtent: Float = 0
    var type: P3BodyType = .static
    var firstShape: Int32 = -1
    var firstJoint: Int32 = -1
    var userData: Int32 = 0
    var generation: UInt32 = 0

    @inline(__always) var transform: P3Transform { P3Transform(p: c - rotate(q, localCenter), q: q) }
    @inline(__always) var origin: V3 { c - rotate(q, localCenter) }
}

struct P3ShapeFlags {
    static let alive: UInt8 = 1
    static let sensor: UInt8 = 2
    static let events: UInt8 = 4
    static let moved: UInt8 = 8
}

struct P3ShapeData {
    var body: Int32
    var next: Int32
    var kind: P3ShapeKind
    var flags: UInt8
    var tree: UInt8
    var poly: Int32
    var radius: Float
    var halfHeight: Float
    var local: P3Transform
    var density: Float
    var friction: Float
    var restitution: Float
    var category: UInt32
    var mask: UInt32
    var proxy: Int32
    var fat: P3AABB
    var worldTransform = P3Transform()
    var tight: P3AABB
    var userData: Int32
}

struct P3ContactFlags {
    static let touching: UInt8 = 1
    static let sensor: UInt8 = 2
    static let events: UInt8 = 4
}

struct P3Collided {
    static let processed: UInt8 = 1
    static let touching: UInt8 = 2
    static let disjoint: UInt8 = 4
}

struct P3Contact {
    var shapeA: Int32
    var shapeB: Int32
    var bodyA: Int32
    var bodyB: Int32
    var flags: UInt8
    var color: UInt8 = 0
    var friction: Float
    var restitution: Float
    var manifold: P3Manifold
    var sat = P3SatCache()
}

let p3Workers = WorkerPool(name: "Loom3DPhysics")

public final class P3World {
    public var def: P3WorldDef {
        didSet { def = def.validated }
    }
    public var profiling = false
    public private(set) var profile = P3Profile()
    var states = P3Buffer<P3BodyState>(capacity: 64)
    var sims = P3Buffer<P3BodySim>(capacity: 64)
    var freeBodies = P3Buffer<Int32>(capacity: 16)
    var shapes = P3Buffer<P3ShapeData>(capacity: 64)
    var freeShapes = P3Buffer<Int32>(capacity: 16)
    var polys = P3Buffer<P3PolyData>(capacity: 16)
    var polyLocalBox = P3Buffer<P3AABB>(capacity: 16)
    var polyVerts = ContiguousArray<V3>()
    var polyPlanes = ContiguousArray<SIMD4<Float>>()
    var polyFaces = ContiguousArray<P3Face>()
    var polyFaceVerts = ContiguousArray<Int32>()
    var polyEdges = ContiguousArray<P3Edge>()
    private var recentBox: (halfExtents: V3, poly: Int32) = (.zero, -1)
    var heightfields: [P3HeightfieldPatch?] = []
    var freeHeightfields: [Int32] = []
    var freeTrianglePolys: [Int32] = []
    private var polyUsers: [Int32] = []
    private var freeHullPolys: [SIMD4<Int32>: [Int32]] = [:]
    var triangleFaceStart: Int32 = 0
    var triangleEdgeStart: Int32 = 0
    var contacts = P3Buffer<P3Contact>(capacity: 256)
    var pairs = P3PairMap(capacity: 256)
    var staticTree = P3Tree()
    var dynamicTree = P3Tree()
    var moveBuffer = P3Buffer<Int32>(capacity: 64)
    struct VelocityStep {
        var linear: SIMD4<Float>
        var angular: SIMD4<Float>
    }
    var velocitySteps: [VelocityStep] = []
    var awake = P3Buffer<Int32>(capacity: 64)
    var fast = P3Buffer<Int32>(capacity: 16)
    var collideResults = P3Buffer<UInt8>(capacity: 256)
    var finalizeResults = P3Buffer<UInt8>(capacity: 64)
    var sweepResults = P3Buffer<Float>(capacity: 16)
    private final class WorkerScratch {
        var pairs: [SIMD2<Int32>] = []
        var stack = [Int32](repeating: 0, count: 256)
        var collision = P3Scratch()
    }

    private let workerScratch = (0..<p3Workers.maxWorkers).map { _ in WorkerScratch() }
    var bundles = P3Buffer<P3Bundle>(capacity: 64)
    var bundlePoints = P3Buffer<P3PointW>(capacity: 64)
    var bundleMeta = P3Buffer<Int32>(capacity: 64)
    var colorBits = [UInt32]()
    var colorCounts = P3Buffer<Int32>(capacity: 4)
    var colorStart = P3Buffer<Int32>(capacity: 4)
    var slots = P3Buffer<Int32>(capacity: 256)
    var joints = P3Buffer<P3Joint>(capacity: 16)
    var freeJoints = P3Buffer<Int32>(capacity: 4)
    var activeJoints = P3Buffer<Int32>(capacity: 16)
    var islandParent = P3Buffer<Int32>(capacity: 64)
    var islandMin = P3Buffer<Float>(capacity: 64)
    var islandAwake = P3Buffer<UInt8>(capacity: 64)
    var beginEvents = [P3ContactEvent]()
    var endEvents = [P3ContactEvent]()
    var sensorBeginEvents = [P3ContactEvent]()
    var sensorEndEvents = [P3ContactEvent]()
    public private(set) var stepCount = 0
    public private(set) var awakeBodyCount = 0
    public private(set) var lastAdmissionError: String?
    public private(set) var bodyCount = 0
    public internal(set) var jointCount = 0
    public var watchdog = P3Watchdog()

    public init(_ def: P3WorldDef = P3WorldDef()) {
        self.def = def.validated
        let t = P3HullBuilder.triangleTemplate()
        triangleFaceStart = Int32(polyFaces.count)
        for f in t.faces {
            polyFaces.append(P3Face(first: Int32(polyFaceVerts.count), count: Int32(f.count)))
            for v in f { polyFaceVerts.append(v) }
        }
        triangleEdgeStart = Int32(polyEdges.count)
        for e in t.edges { polyEdges.append(e) }
    }

    deinit {
        states.free(); sims.free(); freeBodies.free(); shapes.free(); freeShapes.free()
        polys.free(); polyLocalBox.free()
        contacts.free(); staticTree.free(); dynamicTree.free(); moveBuffer.free(); awake.free(); fast.free()
        collideResults.free(); finalizeResults.free(); sweepResults.free()
        bundles.free(); bundlePoints.free(); bundleMeta.free(); colorCounts.free(); colorStart.free(); slots.free()
        joints.free(); freeJoints.free(); activeJoints.free(); islandParent.free(); islandMin.free(); islandAwake.free()
    }

    public var memoryReport: [(String, Int)] {
        var counted = Set<ObjectIdentifier>()
        var fieldBytes = heightfields.capacity * MemoryLayout<P3HeightfieldPatch?>.stride + freeHeightfields.capacity * MemoryLayout<Int32>.stride
        for case let patch? in heightfields where counted.insert(ObjectIdentifier(patch.samples)).inserted {
            fieldBytes += patch.samples.heights.capacity * MemoryLayout<Float>.stride
        }
        return [
            ("heightfields", fieldBytes),
            ("states", states.bytes), ("sims", sims.bytes), ("shapes", shapes.bytes),
            ("polys", polys.bytes + polyLocalBox.bytes + polyVerts.capacity * MemoryLayout<V3>.stride + polyPlanes.capacity * MemoryLayout<SIMD4<Float>>.stride + polyFaces.capacity * MemoryLayout<P3Face>.stride + polyFaceVerts.capacity * MemoryLayout<Int32>.stride + polyEdges.capacity * MemoryLayout<P3Edge>.stride),
            ("contacts", contacts.bytes), ("pairs", pairs.bytes), ("staticTree", staticTree.bytes), ("dynamicTree", dynamicTree.bytes),
            ("velocitySteps", velocitySteps.capacity * MemoryLayout<VelocityStep>.stride),
            ("moveBuffer", moveBuffer.bytes), ("awake", awake.bytes), ("fast", fast.bytes),
            ("collideResults", collideResults.bytes), ("finalizeResults", finalizeResults.bytes), ("sweepResults", sweepResults.bytes),
            ("pairOut", workerScratch.reduce(0) { $0 + $1.pairs.capacity * MemoryLayout<SIMD2<Int32>>.stride + $1.stack.capacity * MemoryLayout<Int32>.stride }),
            ("bundles", bundles.bytes), ("bundlePoints", bundlePoints.bytes), ("bundleMeta", bundleMeta.bytes),
            ("colorBits", colorBits.capacity * MemoryLayout<UInt32>.stride), ("slots", slots.bytes),
            ("joints", joints.bytes + activeJoints.bytes), ("islands", islandParent.bytes + islandMin.bytes + islandAwake.bytes),
            ("events", beginEvents.capacity * MemoryLayout<P3ContactEvent>.stride + endEvents.capacity * MemoryLayout<P3ContactEvent>.stride + sensorBeginEvents.capacity * MemoryLayout<P3ContactEvent>.stride + sensorEndEvents.capacity * MemoryLayout<P3ContactEvent>.stride),
        ]
    }

    public var memoryBytes: Int { memoryReport.reduce(0) { $0 + $1.1 } }

    public var contactCount: Int { contacts.count }
    public var touchingContactCount: Int {
        var n = 0
        for i in 0..<contacts.count where contacts[i].flags & (P3ContactFlags.touching | P3ContactFlags.sensor) == P3ContactFlags.touching { n += 1 }
        return n
    }

    @inline(never) func rejectAdmission(_ description: String) -> Int32 {
        lastAdmissionError = description
        return -1
    }

    // MARK: bodies

    @discardableResult
    public func createBody(_ d: P3BodyDef) -> Int32 {
        guard bodyCount < def.limits.maxBodies else { return rejectAdmission("Invalid body definition or body limit reached") }
        guard p3Valid(d.position), p3Valid(d.linearVelocity), p3Valid(d.angularVelocity),
              p3Valid(d.rotation), p3Valid(d.linearDamping), p3Valid(d.angularDamping), p3Valid(d.gravityScale) else { return rejectAdmission("Invalid body definition or body limit reached") }
        var flags = P3BodyFlags.alive
        if d.type == .dynamic { flags |= P3BodyFlags.dynamic }
        if d.type == .kinematic { flags |= P3BodyFlags.kinematic }
        if d.awake && d.type != .static { flags |= P3BodyFlags.awake }
        if d.bullet { flags |= P3BodyFlags.bullet }
        if d.sleepEnabled { flags |= P3BodyFlags.sleepEnabled }
        if d.fixedRotation { flags |= P3BodyFlags.fixedRotation }
        let rot = simd_length(d.rotation.vector) > 1e-6 ? simd_normalize(d.rotation) : p3Identity
        var st = P3BodyState()
        st.v = d.type == .static ? .zero : clampSpeed(d.linearVelocity)
        st.w = d.type == .static || d.fixedRotation ? .zero : d.angularVelocity
        st.flags = flags
        var sim = P3BodySim()
        sim.c = d.position
        sim.q = rot
        sim.c0 = d.position
        sim.q0 = rot
        sim.linearDamping = max(0, d.linearDamping)
        sim.angularDamping = max(0, d.angularDamping)
        sim.gravityScale = d.gravityScale.isFinite ? d.gravityScale : 1
        sim.type = d.type
        sim.userData = d.userData
        let index: Int32
        if freeBodies.count > 0 {
            index = freeBodies[freeBodies.count - 1]
            freeBodies.removeLast()
            sim.generation = sims[index].generation &+ 1
            states[index] = st
            sims[index] = sim
        } else {
            index = Int32(sims.count)
            states.append(st)
            sims.append(sim)
        }
        bodyCount += 1
        return index
    }

    @inline(__always) func finite(_ v: V3) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }

    @inline(__always) func clampSpeed(_ v: V3) -> V3 {
        let l = len3(v)
        return l > def.maxLinearSpeed ? v * (def.maxLinearSpeed / l) : v
    }

    public func isValid(_ body: Int32) -> Bool { body >= 0 && Int(body) < sims.count && states[body].flags & P3BodyFlags.alive != 0 }

    public func destroyBody(_ body: Int32) {
        guard isValid(body) else { return }
        var j = sims[body].firstJoint
        while j != -1 {
            let jt = joints[j]
            let next = jt.bodyA == body ? jt.nextA : jt.nextB
            destroyJoint(j)
            j = next
        }
        var i = contacts.count - 1
        while i >= 0 {
            let c = contacts[i]
            if c.bodyA == body || c.bodyB == body {
                let other = c.bodyA == body ? c.bodyB : c.bodyA
                if c.flags & P3ContactFlags.touching != 0 { wake(other) }
                destroyContact(i, report: false)
            }
            i -= 1
        }
        var s = sims[body].firstShape
        while s != -1 {
            let next = shapes[s].next
            if shapes[s].tree == 0 { staticTree.remove(shapes[s].proxy) } else { dynamicTree.remove(shapes[s].proxy) }
            if shapes[s].kind == .heightfield {
                let slot = shapes[s].poly
                heightfields[Int(slot)] = nil
                freeHeightfields.append(slot)
            } else if shapes[s].kind == .triangle {
                freeTrianglePolys.append(shapes[s].poly)
            } else if shapes[s].kind == .poly {
                releaseHull(shapes[s].poly)
            }
            shapes[s].flags &= P3ShapeFlags.moved
            freeShapes.append(s)
            s = next
        }
        sims[body].firstShape = -1
        states[body].flags = 0
        states[body].v = .zero
        states[body].w = .zero
        freeBodies.append(body)
        bodyCount -= 1
    }

    @inline(__always) func inRange(_ body: Int32) -> Bool { UInt32(bitPattern: body) < UInt32(truncatingIfNeeded: sims.count) }

    public func bodyType(_ body: Int32) -> P3BodyType { inRange(body) ? sims[body].type : .static }
    public func userData(_ body: Int32) -> Int32 { inRange(body) ? sims[body].userData : 0 }
    public func transform(_ body: Int32) -> P3Transform { inRange(body) ? sims[body].transform : P3Transform() }
    public func position(_ body: Int32) -> V3 { inRange(body) ? sims[body].origin : .zero }
    public func rotation(_ body: Int32) -> Quat { inRange(body) ? sims[body].q : p3Identity }
    public func center(_ body: Int32) -> V3 { inRange(body) ? sims[body].c : .zero }
    public func mass(_ body: Int32) -> Float { inRange(body) ? sims[body].mass : 0 }
    public func linearVelocity(_ body: Int32) -> V3 { inRange(body) ? states[body].v : .zero }
    public func angularVelocity(_ body: Int32) -> V3 { inRange(body) ? states[body].w : .zero }
    public func isAwake(_ body: Int32) -> Bool { inRange(body) && states[body].flags & P3BodyFlags.awake != 0 }

    public func interpolatedTransform(_ body: Int32, alpha: Float) -> P3Transform {
        guard inRange(body) else { return P3Transform() }
        let s = sims[body]
        let a = max(0, min(1, alpha))
        let q = simd_slerp(s.q0, s.q, a)
        let c = s.c0 + (s.c - s.c0) * a
        return P3Transform(p: c - rotate(q, s.localCenter), q: q)
    }

    public func setLinearVelocity(_ body: Int32, _ v: V3) {
        guard isValid(body), sims[body].type != .static, p3Valid(v) else { return }
        let velocity = clampSpeed(v)
        wakeOnMotion(body, velocity)
        states[body].v = velocity
        wake(body)
    }

    public func setAngularVelocity(_ body: Int32, _ w: V3) {
        guard isValid(body), sims[body].type != .static, p3Valid(w), states[body].flags & P3BodyFlags.fixedRotation == 0 else { return }
        wakeOnMotion(body, w)
        states[body].w = w
        wake(body)
    }

    public func applyLinearImpulse(_ body: Int32, _ impulse: V3, at point: V3? = nil) {
        guard isValid(body), sims[body].type == .dynamic, p3Valid(impulse), point.map({ p3Valid($0) }) ?? true else { return }
        let s = sims[body]
        states[body].v = clampSpeed(states[body].v + s.invMass * impulse)
        if let p = point {
            states[body].w += worldInertia(s.q, s.invInertiaLocal) * cross3(p - s.c, impulse)
        }
        wake(body)
    }

    public func inverseAngularMass(_ body: Int32, along axis: V3) -> Float {
        guard isValid(body), sims[body].type == .dynamic, p3Valid(axis) else { return 0 }
        let sim = sims[body]
        return dot3(axis, worldInertia(sim.q, sim.invInertiaLocal) * axis)
    }

    public func applyAngularImpulse(_ body: Int32, _ impulse: V3) {
        guard isValid(body), sims[body].type == .dynamic, p3Valid(impulse) else { return }
        let s = sims[body]
        states[body].w += worldInertia(s.q, s.invInertiaLocal) * impulse
        wake(body)
    }

    public func applyForce(_ body: Int32, _ force: V3, at point: V3? = nil) {
        guard isValid(body), sims[body].type == .dynamic, p3Valid(force), point.map({ p3Valid($0) }) ?? true else { return }
        sims[body].force += force
        if let p = point { sims[body].torque += cross3(p - sims[body].c, force) }
        wake(body)
    }

    public func applyTorque(_ body: Int32, _ torque: V3) {
        guard isValid(body), sims[body].type == .dynamic, p3Valid(torque) else { return }
        sims[body].torque += torque
        wake(body)
    }

    public func setTransform(_ body: Int32, position: V3, rotation: Quat) {
        guard isValid(body), p3Valid(position), p3Valid(rotation) else { return }
        let requested = simd_length(rotation.vector) > 1e-6 ? simd_normalize(rotation) : p3Identity
        let previous = sims[body].q.vector
        let aligned = simd_dot(requested.vector, previous) < 0 ? -requested.vector : requested.vector
        let turned = simd_length(aligned - previous) > 1e-6
        let q = turned ? requested : Quat(vector: aligned)
        let c = position + rotate(q, sims[body].localCenter)
        let moved = sims[body].c != c || sims[body].q.vector != q.vector
        if moved { wakeDependents(of: body) }
        sims[body].c = c
        sims[body].q = q
        sims[body].c0 = c
        sims[body].q0 = q
        if turned { resetHingeTurns(of: body) }
        updateBodyAABBs(body, force: true)
        if moved { wakeDependents(of: body) }
        if sims[body].type != .static { wake(body) }
    }

    private func wakeOnMotion(_ body: Int32, _ velocity: V3) {
        guard sims[body].type == .kinematic, velocity != .zero,
              states[body].v == .zero, states[body].w == .zero else { return }
        wakeDependents(of: body)
    }

    private func wakeDependents(of body: Int32) {
        var joint = sims[body].firstJoint
        while joint != -1 {
            let link = joints[joint]
            wake(link.bodyA == body ? link.bodyB : link.bodyA)
            joint = link.bodyA == body ? link.nextA : link.nextB
        }
        var shape = sims[body].firstShape
        while shape != -1 {
            let support = shapes[shape]
            if support.flags & P3ShapeFlags.sensor == 0 || sims[body].type == .static {
                let box = support.tight.inflated(p3SpeculativeDistance)
                dynamicTree.visit(box, stack: &workerScratch[0].stack) { id in
                    let other = shapes[id]
                    guard other.flags & P3ShapeFlags.sensor == 0, box.overlaps(other.tight), shouldCollide(shape, id) else { return }
                    wake(other.body)
                }
            }
            shape = support.next
        }
    }

    public func wake(_ body: Int32) {
        guard isValid(body), sims[body].type != .static else { return }
        if states[body].flags & P3BodyFlags.awake == 0 {
            states[body].flags |= P3BodyFlags.awake
            awakeBodyCount += 1
        }
        sims[body].sleepTime = 0
    }

    public func sleep(_ body: Int32) {
        guard isValid(body) else { return }
        states[body].flags &= ~P3BodyFlags.awake
        states[body].v = .zero
        states[body].w = .zero
        states[body].dp = .zero
        states[body].dqQuat = p3Identity
    }

    // MARK: shapes

    @discardableResult
    public func addShape(_ body: Int32, _ geometry: P3Geometry, _ d: P3ShapeDef = P3ShapeDef()) -> Int32 {
        guard isValid(body), canInsertShapes(1), validShapeDefinition(d) else { return rejectAdmission("Invalid shape geometry, reference or capacity") }
        let local = P3Transform(p: d.position, q: simd_length(d.rotation.vector) > 1e-6 ? simd_normalize(d.rotation) : p3Identity)
        let lim = def.limits
        switch geometry {
        case let .sphere(r):
            guard r.isFinite, r > 0 else { return rejectAdmission("Invalid shape geometry, reference or capacity") }
            return insertShape(body, kind: .sphere, poly: -1, radius: min(r, lim.maxExtent), halfHeight: 0, local: local, d)
        case let .capsule(hh, r):
            guard r.isFinite, hh.isFinite, r > 0, hh >= 0 else { return rejectAdmission("Invalid shape geometry, reference or capacity") }
            return insertShape(body, kind: .capsule, poly: -1, radius: min(r, lim.maxExtent), halfHeight: min(hh, lim.maxExtent), local: local, d)
        case let .box(h):
            guard finite(h), h.x > 0, h.y > 0, h.z > 0 else { return rejectAdmission("Invalid shape geometry, reference or capacity") }
            let half = simd_min(h, V3(repeating: lim.maxExtent))
            let poly: Int32
            if recentBox.poly >= 0 && recentBox.halfExtents == half {
                poly = recentBox.poly
            } else {
                poly = addPoly(P3HullBuilder.box(half), isBox: true)
                guard poly >= 0 else { return rejectAdmission("Invalid shape geometry, reference or capacity") }
                recentBox = (half, poly)
            }
            return insertShape(body, kind: .poly, poly: poly, radius: 0, halfHeight: 0, local: local, d)
        case let .hull(points):
            guard points.count <= lim.maxHullPoints, points.allSatisfy({ p3Valid($0) }), let build = P3HullBuilder.hull(points.map { simd_clamp($0, V3(repeating: -lim.maxExtent), V3(repeating: lim.maxExtent)) }) else { return rejectAdmission("Invalid shape geometry, reference or capacity") }
            let p = addPoly(build)
            guard p >= 0 else { return rejectAdmission("Invalid shape geometry, reference or capacity") }
            return insertShape(body, kind: .poly, poly: p, radius: 0, halfHeight: 0, local: local, d)
        case let .mesh(vertices, indices):
            guard sims[body].type == .static, !indices.isEmpty, indices.count % 3 == 0, indices.count / 3 <= lim.maxTriangles,
                  vertices.count <= P3Limits.app.maxTriangles * 3, canInsertShapes(indices.count / 3),
                  vertices.allSatisfy({ p3Valid($0) }),
                  indices.allSatisfy({ $0 >= 0 && Int($0) < vertices.count }) else { return rejectAdmission("Invalid shape geometry, reference or capacity") }
            var first: Int32 = -1
            for t in stride(from: 0, to: indices.count, by: 3) {
                let i0 = Int(indices[t]), i1 = Int(indices[t + 1]), i2 = Int(indices[t + 2])
                let s = addTriangle(body, local.apply(vertices[i0]), local.apply(vertices[i1]), local.apply(vertices[i2]), d)
                if first == -1 { first = s }
            }
            return first >= 0 ? first : rejectAdmission("Mesh has no usable triangles")
        case let .heightfield(heights, rows, columns, cell):
            guard sims[body].type == .static, rows >= 2, columns >= 2, rows <= heights.count / columns, rows - 1 <= lim.maxTriangles / 2 / (columns - 1), p3Valid(cell) else { return rejectAdmission("Invalid shape geometry, reference or capacity") }
            let count = rows * columns
            guard heights.count == count else { return rejectAdmission("Invalid shape geometry, reference or capacity") }
            let samples = P3HeightSamples(heights, columns: columns, rows: rows)
            guard let shape = addHeightfield(body, samples: samples, cell: cell, definition: d).first else {
                return rejectAdmission("Heightfield cell size or patch capacity is invalid")
            }
            return shape
        }
    }

    func addPoly(_ b: P3HullBuild, isBox: Bool = false) -> Int32 {
        guard b.verts.count >= 3, b.verts.count <= p3MaxPolyVertices, !b.faces.isEmpty,
              b.faces.count <= p3MaxPolyFaces, b.planes.count == b.faces.count,
              b.faces.allSatisfy({ (3...b.verts.count).contains($0.count) && $0.allSatisfy { b.verts.indices.contains(Int($0)) } }),
              b.edges.count <= 4 * p3MaxPolyVertices,
              b.edges.allSatisfy({ b.verts.indices.contains(Int($0.v1)) && b.verts.indices.contains(Int($0.v2))
                  && b.faces.indices.contains(Int($0.f1)) && b.faces.indices.contains(Int($0.f2)) }) else { return -1 }
        let faceVerts = b.faces.flatMap { $0 }
        let reused = freeHullPolys[SIMD4(Int32(b.verts.count), Int32(b.faces.count), Int32(faceVerts.count), Int32(b.edges.count))]?.popLast()
        if reused == nil {
            guard polys.count < p3MaxGeometryRows, polyVerts.count <= p3MaxGeometryRows - p3MaxPolyVertices,
                  polyPlanes.count <= p3MaxGeometryRows - p3MaxPolyFaces,
                  polyEdges.count <= p3MaxGeometryRows - 4 * p3MaxPolyVertices,
                  polyFaces.count <= p3MaxGeometryRows - b.faces.count,
                  polyFaceVerts.count <= p3MaxGeometryRows - faceVerts.count else { return -1 }
        }
        let old = reused.map { polys[$0] }
        let vStart = old?.vStart ?? Int32(polyVerts.count)
        let planeStart = old?.planeStart ?? Int32(polyPlanes.count)
        let faceStart = old?.faceStart ?? Int32(polyFaces.count)
        let eStart = old?.eStart ?? Int32(polyEdges.count)
        var first = old.map { polyFaces[Int($0.faceStart)].first } ?? Int32(polyFaceVerts.count)
        write(faceVerts, into: &polyFaceVerts, at: first)
        var faces: [P3Face] = []
        for f in b.faces {
            faces.append(P3Face(first: first, count: Int32(f.count)))
            first += Int32(f.count)
        }
        write(b.verts, into: &polyVerts, at: vStart)
        write(b.planes, into: &polyPlanes, at: planeStart)
        write(faces, into: &polyFaces, at: faceStart)
        write(b.edges, into: &polyEdges, at: eStart)
        var lo = b.verts[0], hi = b.verts[0]
        for v in b.verts { lo = vmin3(lo, v); hi = vmax3(hi, v) }
        let centroid = b.verts.reduce(V3.zero, +) / Float(b.verts.count)
        let interiorRadius = b.planes.reduce(Float.infinity) { radius, plane in
            min(radius, plane.w - dot3(centroid, V3(plane.x, plane.y, plane.z)))
        }
        let data = P3PolyData(vStart: vStart, vCount: Int32(b.verts.count), planeStart: planeStart, fCount: Int32(b.faces.count), faceStart: faceStart, eStart: eStart, eCount: Int32(b.edges.count), flat: false, isBox: isBox, centerAndRadius: SIMD4(centroid, interiorRadius))
        let box = P3AABB(lower: lo, upper: hi)
        if let reused {
            polys[reused] = data
            polyLocalBox[reused] = box
            return reused
        }
        polys.append(data)
        polyLocalBox.append(box)
        polyUsers.append(0)
        return Int32(polys.count - 1)
    }

    private func write<T>(_ rows: [T], into storage: inout ContiguousArray<T>, at start: Int32) {
        storage.replaceSubrange(Int(start)..<min(Int(start) + rows.count, storage.count), with: rows)
    }

    private func releaseHull(_ poly: Int32) {
        polyUsers[Int(poly)] -= 1
        guard polyUsers[Int(poly)] == 0 else { return }
        if recentBox.poly == poly { recentBox = (.zero, -1) }
        let data = polys[poly]
        let faces = polyFaces[Int(data.faceStart)..<Int(data.faceStart + data.fCount)]
        let layout = SIMD4(data.vCount, data.fCount, faces.reduce(0) { $0 + $1.count }, data.eCount)
        freeHullPolys[layout, default: []].append(poly)
    }

    func addTriangle(_ body: Int32, _ a: V3, _ b: V3, _ c: V3, _ d: P3ShapeDef) -> Int32 {
        guard isValid(body), canInsertShapes(1), p3Valid(a), p3Valid(b), p3Valid(c) else { return -1 }
        let n = cross3(b - a, c - a)
        let l = len3(n)
        guard l.isFinite, l > 1e-9 else { return -1 }
        let nn = n / l
        let dd = dot3(nn, a)
        let front = SIMD4(nn.x, nn.y, nn.z, dd)
        let box = P3AABB(lower: vmin3(a, vmin3(b, c)), upper: vmax3(a, vmax3(b, c)))
        let centroid = (a + b + c) / 3
        let index: Int32
        if let recycled = freeTrianglePolys.popLast() {
            index = recycled
            let data = polys[index]
            polyVerts[Int(data.vStart)] = a
            polyVerts[Int(data.vStart) + 1] = b
            polyVerts[Int(data.vStart) + 2] = c
            polyPlanes[Int(data.planeStart)] = front
            polyPlanes[Int(data.planeStart) + 1] = -front
            polys[index].centerAndRadius = SIMD4(centroid, 0)
            polyLocalBox[index] = box
        } else {
            guard polys.count < p3MaxGeometryRows, polyVerts.count <= p3MaxGeometryRows - 3,
                  polyPlanes.count <= p3MaxGeometryRows - 2 else { return -1 }
            index = Int32(polys.count)
            let vStart = Int32(polyVerts.count)
            polyVerts.append(a); polyVerts.append(b); polyVerts.append(c)
            let planeStart = Int32(polyPlanes.count)
            polyPlanes.append(front); polyPlanes.append(-front)
            polys.append(P3PolyData(vStart: vStart, vCount: 3, planeStart: planeStart, fCount: 2, faceStart: triangleFaceStart, eStart: triangleEdgeStart, eCount: 3, flat: true, centerAndRadius: SIMD4(centroid, 0)))
            polyLocalBox.append(box)
            polyUsers.append(0)
        }
        return insertShape(body, kind: .triangle, poly: index, radius: 0, halfHeight: 0, local: P3Transform(), d)
    }

    func canInsertShapes(_ count: Int) -> Bool {
        count <= p3MaxShapes - shapes.count + freeShapes.count
    }

    func validShapeDefinition(_ d: P3ShapeDef) -> Bool {
        p3Valid(d.position) && p3Valid(d.rotation) && p3Valid(d.density) && p3Valid(d.friction) && p3Valid(d.restitution)
    }

    @inline(__always) func isLiveShape(_ shape: Int32) -> Bool {
        shape >= 0 && Int(shape) < shapes.count && shapes[shape].flags & P3ShapeFlags.alive != 0
    }

    func insertShape(_ body: Int32, kind: P3ShapeKind, poly: Int32, radius: Float, halfHeight: Float, local: P3Transform, _ d: P3ShapeDef) -> Int32 {
        var flags = P3ShapeFlags.alive
        if d.isSensor { flags |= P3ShapeFlags.sensor }
        if d.enableEvents || d.isSensor { flags |= P3ShapeFlags.events }
        let isStatic = sims[body].type == .static
        let lim = def.limits
        var data = P3ShapeData(body: body, next: sims[body].firstShape, kind: kind, flags: flags, tree: isStatic ? 0 : 1, poly: poly, radius: radius, halfHeight: halfHeight, local: local,
                               density: clampF(d.density, 0.001, 1000), friction: clampF(d.friction, 0, 10), restitution: clampF(d.restitution, 0, lim.maxRestitution),
                               category: d.category, mask: d.mask, proxy: -1, fat: P3AABB(lower: .zero, upper: .zero),
                               tight: P3AABB(lower: .zero, upper: .zero), userData: d.userData)
        if kind == .poly { polyUsers[Int(poly)] += 1 }
        let index: Int32
        if freeShapes.count > 0 {
            index = freeShapes[freeShapes.count - 1]
            freeShapes.removeLast()
            data.flags |= shapes[index].flags & P3ShapeFlags.moved
            shapes[index] = data
        } else {
            index = Int32(shapes.count)
            shapes.append(data)
        }
        sims[body].firstShape = index
        let box = refreshBounds(index, sims[body].transform)
        let fat = isStatic ? box : box.inflated(p3AABBMargin)
        shapes[index].fat = fat
        if isStatic {
            shapes[index].proxy = staticTree.insert(fat, data: index)
        } else {
            shapes[index].proxy = dynamicTree.insert(fat, data: index)
        }
        if kind == .heightfield {
            wakeHeightfieldOverlaps(in: box)
        } else {
            markMoved(index)
            if isStatic || d.isSensor { wakeOverlaps(of: index, in: box) }
        }
        if kind != .triangle && kind != .heightfield { updateMass(body) }
        return index
    }

    private func wakeOverlaps(of shape: Int32, in box: P3AABB) {
        dynamicTree.visit(box) { id in
            guard shouldCollide(shape, id), box.overlaps(shapes[id].tight) else { return }
            wake(shapes[id].body)
        }
    }

    @inline(__always) func clampF(_ x: Float, _ lo: Float, _ hi: Float) -> Float { x.isFinite ? min(max(x, lo), hi) : lo }

    func markMoved(_ s: Int32) {
        if shapes[s].flags & P3ShapeFlags.moved == 0 {
            shapes[s].flags |= P3ShapeFlags.moved
            moveBuffer.append(s)
        }
    }

    public func shapeUserData(_ shape: Int32) -> Int32 { isLiveShape(shape) ? shapes[shape].userData : 0 }
    public func shapeBody(_ shape: Int32) -> Int32 { isLiveShape(shape) ? shapes[shape].body : -1 }
    public func isSensor(_ shape: Int32) -> Bool { isLiveShape(shape) && shapes[shape].flags & P3ShapeFlags.sensor != 0 }

    func shapeMass(_ s: Int32) -> P3MassData {
        let sh = shapes[s]
        let m: P3MassData
        switch sh.kind {
        case .sphere: m = P3Mass.sphere(sh.radius, density: sh.density)
        case .capsule: m = P3Mass.capsule(halfHeight: sh.halfHeight, radius: sh.radius, density: sh.density)
        case .poly:
            let p = polys[sh.poly]
            var faces: [[Int32]] = []
            for f in 0..<Int(p.fCount) {
                let face = polyFaces[Int(p.faceStart) + f]
                faces.append((0..<Int(face.count)).map { polyFaceVerts[Int(face.first) + $0] })
            }
            let verts = (0..<Int(p.vCount)).map { polyVerts[Int(p.vStart) + $0] }
            m = P3HullBuilder.mass(P3HullBuild(verts: verts, faces: faces, planes: [], edges: []), density: sh.density)
        case .triangle, .heightfield: m = P3MassData(mass: 0, center: .zero, inertia: M3(0))
        }
        return P3Mass.transformed(m, sh.local)
    }

    func updateMass(_ body: Int32) {
        var sim = sims[body]
        sim.mass = 0
        sim.invMass = 0
        sim.invInertiaLocal = M3(0)
        sim.minExtent = p3Huge
        sim.maxExtent = 0
        var s = sim.firstShape
        var totalMass: Float = 0
        var center = V3.zero
        var parts: [P3MassData] = []
        while s != -1 {
            let md = shapeMass(s)
            if shapes[s].flags & P3ShapeFlags.sensor == 0 {
                parts.append(md)
                totalMass += md.mass
                center += md.mass * md.center
            }
            s = shapes[s].next
        }
        let oldWorldCenter = sim.c
        if sim.type == .dynamic && totalMass.isFinite && totalMass >= Float.leastNormalMagnitude {
            center /= totalMass
            var inertia = M3(0)
            for p in parts { inertia += P3Mass.shift(p.inertia, mass: p.mass, offset: p.center - center) }
            sim.mass = totalMass
            sim.invMass = 1 / totalMass
            if states[body].flags & P3BodyFlags.fixedRotation == 0 {
                let scale = 1 / (inertia[0][0] + inertia[1][1] + inertia[2][2])
                let unit = inertia * scale
                let determinant = unit.determinant
                if determinant.isFinite && determinant > 1e-12 {
                    let inverse = unit.inverse * scale
                    if (inverse[0][0] + inverse[1][1] + inverse[2][2]).isFinite { sim.invInertiaLocal = inverse }
                }
            }
        } else if sim.type == .dynamic {
            center = .zero
            sim.mass = 1
            sim.invMass = 1
        }
        let origin = sim.c - rotate(sim.q, sim.localCenter)
        sim.localCenter = sim.type == .dynamic ? center : .zero
        sim.c = origin + rotate(sim.q, sim.localCenter)
        sim.c0 = sim.c
        if sim.type == .dynamic {
            states[body].v += cross3(states[body].w, sim.c - oldWorldCenter)
        }
        s = sim.firstShape
        let transform = sim.transform
        while s != -1 {
            let e = shapeExtent(s, sim.localCenter)
            sim.minExtent = min(sim.minExtent, e.0)
            sim.maxExtent = max(sim.maxExtent, e.1)
            refreshBounds(s, transform)
            s = shapes[s].next
        }
        if sim.minExtent == p3Huge { sim.minExtent = 0 }
        sims[body] = sim
    }

    func shapeExtent(_ s: Int32, _ center: V3) -> (Float, Float) {
        let sh = shapes[s]
        switch sh.kind {
        case .sphere:
            return (sh.radius, len3(sh.local.p - center) + sh.radius)
        case .capsule:
            let a = sh.local.apply(V3(0, sh.halfHeight, 0)), b = sh.local.apply(V3(0, -sh.halfHeight, 0))
            return (sh.radius, max(len3(a - center), len3(b - center)) + sh.radius)
        case .heightfield:
            guard let box = heightfieldPatch(sh.poly)?.bounds else { return (0, 0) }
            return (0, len3(sh.local.apply(box.center) - center) + len3(box.extents))
        case .poly, .triangle:
            let p = polys[sh.poly]
            let box = polyLocalBox[sh.poly]
            let e = box.extents
            var far: Float = 0
            for i in 0..<Int(p.vCount) { far = max(far, len3(sh.local.apply(polyVerts[Int(p.vStart) + i]) - center)) }
            return (min(e.x, min(e.y, e.z)), far)
        }
    }

    @inline(__always) func heightfieldPatch(_ index: Int32) -> P3HeightfieldPatch? {
        let i = Int(index)
        guard i >= 0, i < heightfields.count else { return nil }
        return heightfields[i]
    }

    @inline(__always) func localBounds(kind: P3ShapeKind, poly: Int32) -> P3AABB {
        if kind == .heightfield {
            return heightfieldPatch(poly)?.bounds ?? P3AABB(lower: .zero, upper: .zero)
        }
        return polyLocalBox[poly]
    }

    @inline(__always) func shapeTransform(_ s: Int32, _ bodyXf: P3Transform) -> P3Transform {
        bodyXf.mul(shapes[s].local)
    }

    @inline(__always) func shapeAABB(_ s: Int32, _ bodyXf: P3Transform) -> P3AABB {
        bounds(shapes[s], shapeTransform(s, bodyXf))
    }

    @discardableResult
    @inline(__always) func refreshBounds(_ s: Int32, _ bodyXf: P3Transform) -> P3AABB {
        let xf = shapeTransform(s, bodyXf)
        let box = bounds(shapes[s], xf)
        shapes[s].worldTransform = xf
        shapes[s].tight = box
        return box
    }

    @inline(__always) private func bounds(_ sh: P3ShapeData, _ xf: P3Transform) -> P3AABB {
        switch sh.kind {
        case .sphere:
            let r = V3(repeating: sh.radius)
            return P3AABB(lower: xf.p - r, upper: xf.p + r)
        case .capsule:
            let axis = rotate(xf.q, V3(0, sh.halfHeight, 0))
            let a = xf.p + axis, b = xf.p - axis
            let r = V3(repeating: sh.radius)
            return P3AABB(lower: vmin3(a, b) - r, upper: vmax3(a, b) + r)
        case .poly, .triangle, .heightfield:
            let box = localBounds(kind: sh.kind, poly: sh.poly)
            let c = xf.apply(box.center)
            let e = box.extents
            let m = M3(xf.q)
            let ext = simd_abs(m.columns.0) * e.x + simd_abs(m.columns.1) * e.y + simd_abs(m.columns.2) * e.z
            return P3AABB(lower: c - ext, upper: c + ext)
        }
    }

    var geometryRows: P3GeometryRows {
        P3GeometryRows(verts: polyVerts, planes: polyPlanes, faces: polyFaces, faceVerts: polyFaceVerts, edges: polyEdges)
    }

    @inline(__always) func polyView(_ p: Int32) -> P3PolyView { geometryRows.view(polys[p]) }

    public func contactImpulse(_ event: P3ContactEvent) -> Float {
        guard isLiveShape(event.shapeA), isLiveShape(event.shapeB) else { return 0 }
        let i = pairs.find(pairKey(event.shapeA, event.shapeB))
        guard i >= 0, Int(i) < contacts.count else { return 0 }
        let m = contacts[Int(i)].manifold
        var impulse: Float = 0
        for j in 0..<Int(m.count) { impulse += m.point(j).maxNormalImpulse }
        return impulse
    }

    public func visitContactImpulses(_ visit: (Int32, Int32, Float) -> Void) {
        var i = 0
        while i < contacts.count {
            let c = contacts[i]
            i += 1
            guard c.flags & (P3ContactFlags.touching | P3ContactFlags.sensor) == P3ContactFlags.touching else { continue }
            guard isAwake(c.bodyA) || isAwake(c.bodyB) else { continue }
            var impulse: Float = 0
            for j in 0..<Int(c.manifold.count) { impulse += c.manifold.point(j).maxNormalImpulse }
            if impulse > 0 { visit(c.bodyA, c.bodyB, impulse) }
        }
    }

    public func setMass(_ body: Int32, mass: Float?, inertia: V3?) {
        guard isValid(body), sims[body].type == .dynamic else { return }
        var sim = sims[body]
        if let m = mass, p3Valid(m), m >= 1e-9, sim.mass > 0 {
            let k = m / sim.mass
            sim.mass = m
            sim.invMass = 1 / m
            sim.invInertiaLocal = sim.invInertiaLocal * (1 / k)
        }
        if let i = inertia, p3Valid(i), i.x >= 1e-9, i.y >= 1e-9, i.z >= 1e-9,
           states[body].flags & P3BodyFlags.fixedRotation == 0 {
            sim.invInertiaLocal = M3(diagonal: 1 / i)
        }
        sims[body] = sim
    }

    public func visitTouching(_ body: Int32, _ visit: (Int32, V3, V3, Float) -> Void) {
        guard isValid(body) else { return }
        var i = 0
        while i < contacts.count {
            let c = contacts[i]
            i += 1
            guard c.flags & (P3ContactFlags.touching | P3ContactFlags.sensor) == P3ContactFlags.touching,
                  c.bodyA == body || c.bodyB == body, c.manifold.count > 0 else { continue }
            var impulse: Float = 0
            var anchor = V3.zero
            for j in 0..<Int(c.manifold.count) {
                let pt = c.manifold.point(j)
                impulse += pt.maxNormalImpulse
                anchor += pt.anchorA
            }
            anchor /= Float(c.manifold.count)
            let point = sims[c.bodyA].c + anchor
            let n = c.manifold.normal
            if c.bodyA == body { visit(c.bodyB, -n, point, impulse) } else { visit(c.bodyA, n, point, impulse) }
        }
    }

    public var beginContactEvents: [P3ContactEvent] { beginEvents }
    public var endContactEvents: [P3ContactEvent] { endEvents }
    public var sensorBeginEventsList: [P3ContactEvent] { sensorBeginEvents }
    public var sensorEndEventsList: [P3ContactEvent] { sensorEndEvents }

    // MARK: step

    @inline(__always) func now() -> UInt64 { profiling ? DispatchTime.now().uptimeNanoseconds : 0 }

    public func step(_ dt: Float, substeps: Int = 4) {
        beginEvents.removeAll(keepingCapacity: true)
        endEvents.removeAll(keepingCapacity: true)
        sensorBeginEvents.removeAll(keepingCapacity: true)
        sensorEndEvents.removeAll(keepingCapacity: true)
        guard dt >= 1e-7, dt <= 1, !watchdog.paused else { return }
        let start = watchdog.enabled ? DispatchTime.now().uptimeNanoseconds : 0
        stepCount += 1
        let t0 = now()
        updatePairs()
        let t1 = now()
        collide()
        let t2 = now()
        awake.removeAll()
        for i in 0..<sims.count where states[i].flags & (P3BodyFlags.awake | P3BodyFlags.alive) == (P3BodyFlags.awake | P3BodyFlags.alive) {
            awake.append(Int32(i))
        }
        awakeBodyCount = awake.count
        if awake.count > 0 {
            solve(dt, max(1, min(substeps, 16)))
            let t3 = now()
            finalize(dt)
            let t4 = now()
            if fast.count > 0 { continuous() }
            let t5 = now()
            if def.enableSleep { sleepIslands(dt) }
            let t6 = now()
            if profiling {
                profile.pairs = Double(t1 - t0) / 1e6; profile.collide = Double(t2 - t1) / 1e6; profile.solve = Double(t3 - t2) / 1e6
                profile.finalize = Double(t4 - t3) / 1e6; profile.continuous = Double(t5 - t4) / 1e6; profile.sleep = Double(t6 - t5) / 1e6; profile.total = Double(t6 - t0) / 1e6
            }
        } else if profiling {
            profile = P3Profile()
            profile.pairs = Double(t1 - t0) / 1e6; profile.collide = Double(t2 - t1) / 1e6; profile.total = Double(t2 - t0) / 1e6
        }
        if watchdog.enabled { watchdog.record(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6, budget: def.limits.stepBudgetMs, steps: def.limits.watchdogSteps) }
    }

    @inline(__always) func shouldCollide(_ a: Int32, _ b: Int32) -> Bool {
        let sa = shapes[a], sb = shapes[b]
        if sa.body == sb.body { return false }
        if sa.category & sb.mask == 0 || sb.category & sa.mask == 0 { return false }
        let ta = sims[sa.body].type, tb = sims[sb.body].type
        if sa.flags & P3ShapeFlags.sensor != 0 && sb.flags & P3ShapeFlags.sensor != 0 { return false }
        if ta != .dynamic && tb != .dynamic {
            guard (sa.flags | sb.flags) & P3ShapeFlags.sensor != 0, ta == .kinematic || tb == .kinematic else { return false }
        }
        var j = sims[sa.body].firstJoint
        while j != -1 {
            let jt = joints[j]
            if !jt.collideConnected && ((jt.bodyA == sa.body && jt.bodyB == sb.body) || (jt.bodyB == sa.body && jt.bodyA == sb.body)) { return false }
            j = jt.bodyA == sa.body ? jt.nextA : jt.nextB
        }
        return true
    }

    func updatePairs() {
        let n = moveBuffer.count
        guard n > 0 else { return }
        let workers = n >= 256 ? max(1, min(def.workers, p3Workers.maxWorkers)) : 1
        let blocks = workers
        let moves = moveBuffer
        let sh = shapes
        let sm = sims
        let blockSize = (n + blocks - 1) / blocks
        let existing = pairs
        @inline(__always) func collect(_ lo: Int, _ hi: Int, _ output: inout [SIMD2<Int32>], _ stack: inout [Int32]) {
            output.removeAll(keepingCapacity: true)
            for m in lo..<hi {
                let s = moves[m]
                guard sh[Int(s)].flags & P3ShapeFlags.alive != 0 else { continue }
                let box = sh[Int(s)].fat
                @inline(__always) func candidate(_ t: Int32) {
                    if t == s { return }
                    if sh[Int(t)].flags & P3ShapeFlags.moved != 0 && t < s && sh[Int(t)].tree == 1 { return }
                    if existing.find(pairKey(s, t)) != -1 { return }
                    guard self.shouldCollide(s, t) else { return }
                    if output.count < p3MaxContacts { output.append(SIMD2(s, t)) }
                }
                dynamicTree.visit(box, stack: &stack) { candidate($0) }
                if sh[Int(s)].tree != 0 && sm[Int(sh[Int(s)].body)].type != .static { staticTree.visit(box, stack: &stack) { candidate($0) } }
            }
        }
        @inline(__always) func find(_ lo: Int, _ hi: Int) {
            let scratch = workerScratch[lo / blockSize]
            collect(lo, hi, &scratch.pairs, &scratch.stack)
        }
        if workers > 1 {
            p3Workers.run(workers: workers) { worker, sync in
                let r = StageRunner(sync: sync, worker: worker, workers: workers)
                r.distribute(n, block: blockSize) { lo, hi in find(lo, hi) }
            }
        } else {
            find(0, n)
        }
        for m in 0..<n { shapes[moves[m]].flags &= ~P3ShapeFlags.moved }
        for b in 0..<blocks {
            for p in workerScratch[b].pairs {
                let key = pairKey(p.x, p.y)
                if pairs.find(key) != -1 { continue }
                createContact(p.x, p.y, key)
            }
        }
        moveBuffer.removeAll()
    }

    func createContact(_ s: Int32, _ t: Int32, _ key: UInt64) {
        guard contacts.count < p3MaxContacts else { return }
        var a = s, b = t
        if shapes[a].kind.rawValue > shapes[b].kind.rawValue { swap(&a, &b) }
        let sa = shapes[a], sb = shapes[b]
        var flags: UInt8 = 0
        if sa.flags & P3ShapeFlags.sensor != 0 || sb.flags & P3ShapeFlags.sensor != 0 { flags |= P3ContactFlags.sensor }
        if sa.flags & P3ShapeFlags.events != 0 || sb.flags & P3ShapeFlags.events != 0 { flags |= P3ContactFlags.events }
        let c = P3Contact(shapeA: a, shapeB: b, bodyA: sa.body, bodyB: sb.body, flags: flags, color: 0, friction: (sa.friction * sb.friction).squareRoot(), restitution: max(sa.restitution, sb.restitution), manifold: P3Manifold())
        pairs.insert(key, Int32(contacts.count))
        contacts.append(c)
    }

    func destroyContact(_ i: Int, report: Bool) {
        let c = contacts[i]
        if report && c.flags & P3ContactFlags.touching != 0 && c.flags & P3ContactFlags.events != 0 {
            let e = P3ContactEvent(shapeA: c.shapeA, shapeB: c.shapeB, bodyA: c.bodyA, bodyB: c.bodyB, point: sims[c.bodyA].c + c.manifold.p0.anchorA, normal: c.manifold.normal, speed: 0)
            let cap = def.limits.maxEventsPerStep
            if c.flags & P3ContactFlags.sensor != 0 {
                if sensorEndEvents.count < cap { sensorEndEvents.append(e) }
            } else if endEvents.count < cap { endEvents.append(e) }
        }
        pairs.remove(pairKey(c.shapeA, c.shapeB))
        let last = contacts.count - 1
        if i != last {
            let moved = contacts[last]
            pairs.update(pairKey(moved.shapeA, moved.shapeB), Int32(i))
        }
        contacts.swapRemove(i)
    }

    func localManifold(_ a: Int32, _ xfA: P3Transform, _ b: Int32, _ xfB: P3Transform, _ world: P3ContactRows, _ scratch: inout P3Scratch, _ cache: inout P3SatCache) -> P3LocalManifold {
        let sa = world.shapes[a], sb = world.shapes[b]
        let polys = world.polys, rows = world.geometry
        let xf = xfA.invMul(xfB)
        switch (sa.kind, sb.kind) {
        case (_, .heightfield):
            guard let patch = heightfieldPatch(sb.poly) else { return P3LocalManifold() }
            return heightfieldManifold(a, patch, xf, xfB.invMul(xfA), rows, &scratch)
        case (.sphere, .sphere):
            return P3Collide.spheres(sa.radius, xf.p, sb.radius)
        case (.sphere, .capsule):
            let axis = rotate(xf.q, V3(0, sb.halfHeight, 0))
            return P3Collide.sphereSegment(sa.radius, xf.p + axis, xf.p - axis, sb.radius)
        case (.sphere, .poly), (.sphere, .triangle):
            let hull = rows.view(polys[sb.poly])
            let proxy = P3Proxy(verts: hull.verts, count: hull.vCount, radius: 0)
            return P3Collide.spherePoly(sa.radius, proxy, xf, hull.fCount) { hull.planes[$0] }
        case (.capsule, .capsule):
            let axis = rotate(xf.q, V3(0, sb.halfHeight, 0))
            let ha = V3(0, sa.halfHeight, 0)
            return P3Collide.segments(ha, -ha, sa.radius, xf.p + axis, xf.p - axis, sb.radius)
        case (.capsule, .poly), (.capsule, .triangle):
            let ha = V3(0, sa.halfHeight, 0)
            return P3Collide.segmentPoly(ha, -ha, sa.radius, rows.view(polys[sb.poly]), xf, &scratch)
        case (.poly, .poly), (.poly, .triangle):
            return P3Collide.polys(polys[sa.poly], polys[sb.poly], rows, xf, &scratch, &cache)
        default:
            return P3LocalManifold()
        }
    }

    func updateContact(_ i: Int, _ world: P3ContactRows, _ scratch: inout P3Scratch) -> UInt8 {
        let contacts = world.contacts
        let c = contacts[i]
        let sh = world.shapes
        if !sh[Int(c.shapeA)].fat.overlaps(sh[Int(c.shapeB)].fat) { return P3Collided.processed | P3Collided.disjoint }
        let sm = world.sims
        let near = sh[Int(c.shapeA)].tight.inflated(p3SpeculativeDistance).overlaps(sh[Int(c.shapeB)].tight)
        guard near else {
            if c.manifold.count != 0 { contacts[i].manifold = P3Manifold() }
            return P3Collided.processed
        }
        let xfA = sh[c.shapeA].worldTransform
        let xfB = sh[c.shapeB].worldTransform
        let lm = localManifold(c.shapeA, xfA, c.shapeB, xfB, world, &scratch, &contacts[i].sat)
        if lm.count == 0 && c.manifold.count == 0 { return P3Collided.processed }
        if c.flags & P3ContactFlags.sensor != 0 {
            var touching = false
            for k in 0..<lm.count where lm.point(k).separation <= 0 { touching = true }
            return P3Collided.processed | (touching ? P3Collided.touching : 0)
        }
        let cA = sm[Int(c.bodyA)].c, cB = sm[Int(c.bodyB)].c
        let old = c.manifold
        var m = P3Manifold()
        m.count = Int32(lm.count)
        if lm.count > 0 {
            m.normal = rotate(xfA.q, lm.normal)
            var matched = false
            for k in 0..<lm.count {
                let lp = lm.point(k)
                let wp = xfA.apply(lp.p)
                var mp = P3ManifoldPoint()
                mp.anchorA = wp - cA
                mp.anchorB = wp - cB
                mp.separation = lp.separation
                mp.id = lp.id
                var best: Float = 0.0025
                var hit = -1
                for o in 0..<Int(old.count) {
                    let op = old.point(o)
                    if op.id == lp.id { hit = o; break }
                    let d = lenSq3(op.anchorA - mp.anchorA)
                    if d < best { best = d; hit = o }
                }
                if hit >= 0 {
                    mp.normalImpulse = old.point(hit).normalImpulse
                    matched = true
                }
                m.setPoint(k, mp)
            }
            if matched && old.count > 0 {
                let f = old.frictionImpulse
                m.frictionImpulse = f - dot3(f, m.normal) * m.normal
                m.twistImpulse = old.twistImpulse
            }
        }
        contacts[i].manifold = m
        return P3Collided.processed | (m.count > 0 ? P3Collided.touching : 0)
    }

    func collide() {
        let count = contacts.count
        collideResults.resize(count, 0)
        let results = collideResults
        let world = P3ContactRows(contacts: contacts, shapes: shapes, sims: sims, polys: polys, geometry: geometryRows)
        @inline(__always) func run(_ lo: Int, _ hi: Int, _ scratch: inout P3Scratch) {
            let cs = world.contacts, st = states
            for i in lo..<hi {
                let flags = st[cs[i].bodyA].flags | st[cs[i].bodyB].flags
                results[i] = flags & P3BodyFlags.awake == 0 ? 0 : updateContact(i, world, &scratch)
            }
        }
        let workers = count >= 256 ? max(1, min(def.workers, p3Workers.maxWorkers)) : 1
        if workers > 1 {
            let scratches = workerScratch
            p3Workers.run(workers: workers) { worker, sync in
                if worker == workers - 1 { self.dynamicTree.rebuild() }
                let sc = scratches[worker]
                let r = StageRunner(sync: sync, worker: worker, workers: workers)
                r.distribute(count, block: 32) { lo, hi in
                    run(lo, hi, &sc.collision)
                }
            }
        } else {
            dynamicTree.rebuild()
            run(0, count, &workerScratch[0].collision)
        }
        var i = count - 1
        while i >= 0 {
            defer { i -= 1 }
            let result = results[i]
            guard result & P3Collided.processed != 0 else { continue }
            if result & P3Collided.disjoint != 0 {
                destroyContact(i, report: true)
                continue
            }
            let c = contacts[i]
            let fa = states[c.bodyA].flags, fb = states[c.bodyB].flags
            let wasTouching = c.flags & P3ContactFlags.touching != 0
            let touching = result & P3Collided.touching != 0
            if touching { contacts[i].flags |= P3ContactFlags.touching } else { contacts[i].flags &= ~P3ContactFlags.touching }
            if touching != wasTouching {
                if touching {
                    if fa & P3BodyFlags.awake == 0 { wake(c.bodyA) }
                    if fb & P3BodyFlags.awake == 0 { wake(c.bodyB) }
                }
                if c.flags & P3ContactFlags.events != 0 {
                    let m = c.manifold
                    var speed: Float = 0
                    if touching && c.flags & P3ContactFlags.sensor == 0 {
                        let rA = m.p0.anchorA, rB = m.p0.anchorB
                        let dv = states[c.bodyB].v + cross3(states[c.bodyB].w, rB) - states[c.bodyA].v - cross3(states[c.bodyA].w, rA)
                        speed = -dot3(dv, m.normal)
                    }
                    let point = c.flags & P3ContactFlags.sensor != 0 ? sims[c.bodyB].c : sims[c.bodyA].c + m.p0.anchorA
                    let e = P3ContactEvent(shapeA: c.shapeA, shapeB: c.shapeB, bodyA: c.bodyA, bodyB: c.bodyB, point: point, normal: m.normal, speed: speed)
                    let cap = def.limits.maxEventsPerStep
                    if c.flags & P3ContactFlags.sensor != 0 {
                        if touching { if sensorBeginEvents.count < cap { sensorBeginEvents.append(e) } } else if sensorEndEvents.count < cap { sensorEndEvents.append(e) }
                    } else {
                        if touching { if beginEvents.count < cap { beginEvents.append(e) } } else if endEvents.count < cap { endEvents.append(e) }
                    }
                }
            }
        }
    }

    // MARK: finalize, continuous, sleep

    func finalize(_ dt: Float) {
        let st = states
        let sm = sims
        let sh = shapes
        let threshold = def.sleepThreshold
        let continuousOn = def.enableContinuous
        let awakeList = awake
        let count = awake.count
        finalizeResults.resize(count, 0)
        let results = finalizeResults
        @inline(__always) func run(_ lo: Int, _ hi: Int) {
            for k in lo..<hi {
                let i = Int(awakeList[k])
                let state = st[i]
                sm[i].c = sm[i].c0 + state.dp
                sm[i].q = simd_normalize(state.dqQuat * sm[i].q0)
                sm[i].force = .zero
                sm[i].torque = .zero
                let v = state.v, w = state.w
                let maxExtent = sm[i].maxExtent
                let travels = state.flags & P3BodyFlags.kinematic != 0
                    && ((v != .zero && sm[i].c != sm[i].c0) || (w != .zero && sm[i].q.vector != simd_normalize(sm[i].q0).vector))
                if travels || state.flags & P3BodyFlags.sleepEnabled == 0 || lenSq3(v) > threshold * threshold || lenSq3(w) * maxExtent * maxExtent > threshold * threshold {
                    sm[i].sleepTime = 0
                } else {
                    sm[i].sleepTime += dt
                }
                if continuousOn && state.flags & P3BodyFlags.dynamic != 0 {
                    let travel = len3(state.dp) + len3(w) * dt * maxExtent
                    if sm[i].minExtent * 0.5 < travel || (state.flags & P3BodyFlags.bullet != 0 && sm[i].minExtent < travel * 2) {
                        results[k] = 2
                        continue
                    }
                }
                let xf = sm[i].transform
                var moved: UInt8 = 0
                var s = sm[i].firstShape
                while s != -1 {
                    let box = refreshBounds(s, xf)
                    if !sh[Int(s)].fat.contains(box) { moved = 1 }
                    s = sh[Int(s)].next
                }
                results[k] = moved
            }
        }
        let workers = count >= 4096 ? max(1, min(def.workers, p3Workers.maxWorkers)) : 1
        if workers > 1 {
            p3Workers.run(workers: workers) { worker, sync in
                let r = StageRunner(sync: sync, worker: worker, workers: workers)
                r.distribute(count, block: 128) { lo, hi in run(lo, hi) }
            }
        } else {
            run(0, count)
        }
        fast.removeAll()
        for k in 0..<count {
            let result = results[k]
            if result == 2 {
                fast.append(awakeList[k])
            } else if result == 1 {
                updateBodyAABBs(awakeList[k], dt: dt, reuseTight: true)
            }
        }
    }

    func updateBodyAABBs(_ body: Int32, dt: Float = 0, force: Bool = false, reuseTight: Bool = false) {
        let xf = sims[body].transform
        let d = 2 * dt * states[body].v
        let isStatic = sims[body].type == .static
        var s = sims[body].firstShape
        while s != -1 {
            let box = reuseTight ? shapes[s].tight : refreshBounds(s, xf)
            if force || !shapes[s].fat.contains(box) {
                if isStatic {
                    shapes[s].fat = box
                    staticTree.move(shapes[s].proxy, box)
                } else {
                    var fat = box.inflated(p3AABBMargin)
                    fat.lower += vmin3(d, .zero)
                    fat.upper += vmax3(d, .zero)
                    shapes[s].fat = fat
                    if force { dynamicTree.move(shapes[s].proxy, fat) } else { dynamicTree.enlarge(shapes[s].proxy, fat) }
                }
                markMoved(s)
            }
            s = shapes[s].next
        }
    }

    func shapeProxy(_ s: Int32) -> P3Proxy {
        let sh = shapes[s]
        switch sh.kind {
        case .heightfield: preconditionFailure("A heightfield has one convex proxy per visited triangle")
        case .sphere: return P3Proxy(point: .zero, radius: sh.radius)
        case .capsule: return P3Proxy(segment: V3(0, sh.halfHeight, 0), V3(0, -sh.halfHeight, 0), radius: sh.radius)
        case .poly, .triangle:
            let p = polys[sh.poly]
            return P3Proxy(verts: P3Rows(polyVerts, from: p.vStart), count: Int(p.vCount), radius: 0)
        }
    }

    func sweep(_ body: Int32, stack: inout [Int32]) -> Float {
        let isBullet = states[body].flags & P3BodyFlags.bullet != 0
        let s0 = sims[body]
        let xf1 = P3Transform(p: s0.c0 - rotate(s0.q0, s0.localCenter), q: s0.q0)
        let xf2 = s0.transform
        var box = P3AABB(lower: V3(repeating: p3Huge), upper: V3(repeating: -p3Huge))
        var any = false
        var s = s0.firstShape
        while s != -1 {
            if shapes[s].flags & P3ShapeFlags.sensor == 0 {
                box = box.union(shapeAABB(s, xf1).union(shapeAABB(s, xf2)))
                any = true
            }
            s = shapes[s].next
        }
        guard any else { return 1 }
        var tMin: Float = 1
        @inline(__always) func visit(_ other: Int32) {
            let ob = shapes[other].body
            if ob == body || shapes[other].flags & P3ShapeFlags.sensor != 0 { return }
            if sims[ob].type == .dynamic && (states[ob].flags & P3BodyFlags.bullet != 0) { return }
            if !shapes[other].fat.overlaps(box) { return }
            let oxf = shapeTransform(other, sims[ob].transform)
            var s = s0.firstShape
            while s != -1 {
                if shapes[s].flags & P3ShapeFlags.sensor == 0 && shouldCollide(s, other) {
                    let t = timeOfImpact(s, s0, other, oxf, tMax: tMin)
                    if t < tMin { tMin = t }
                }
                s = shapes[s].next
            }
        }
        staticTree.visit(box, stack: &stack) { visit($0) }
        if isBullet { dynamicTree.visit(box, stack: &stack) { visit($0) } }
        return tMin
    }

    func continuous() {
        let count = fast.count
        sweepResults.resize(count, 0)
        let results = sweepResults
        let list = fast
        let workers = count >= 32 ? max(1, min(def.workers, p3Workers.maxWorkers)) : 1
        if workers > 1 {
            p3Workers.run(workers: workers) { worker, sync in
                let r = StageRunner(sync: sync, worker: worker, workers: workers)
                r.distribute(count, block: 8) { lo, hi in
                    for k in lo..<hi { results[k] = self.sweep(list[k], stack: &self.workerScratch[worker].stack) }
                }
            }
        } else {
            for k in 0..<count { results[k] = sweep(list[k], stack: &workerScratch[0].stack) }
        }
        for k in 0..<count {
            let body = list[k]
            let tMin = results[k]
            if tMin < 1 {
                let s0 = sims[body]
                sims[body].q = simd_slerp(s0.q0, s0.q, tMin)
                sims[body].c = s0.c0 + (s0.c - s0.c0) * tMin
            }
            updateBodyAABBs(body)
        }
    }

    func timeOfImpact(_ s: Int32, _ sim: P3BodySim, _ other: Int32, _ oxf: P3Transform, tMax: Float) -> Float {
        let target = p3LinearSlop
        let tolerance = 0.25 * p3LinearSlop
        let pa = shapeProxy(s)
        let dq = sim.q * sim.q0.conjugate
        let dAngle = len3(quatAxisAngle(dq))
        let dCenter = len3(sim.c - sim.c0)
        let extent = len3(shapes[s].local.p - sim.localCenter) + shapeExtent(s, shapes[s].local.p).1
        let bound = dCenter + dAngle * extent
        guard bound > 1e-9 else { return 1 }
        func advance(_ pb: P3Proxy, limit: Float) -> Float {
            var t: Float = 0
            for iter in 0..<30 {
                let q = simd_slerp(sim.q0, sim.q, t)
                let c = sim.c0 + (sim.c - sim.c0) * t
                let bxf = P3Transform(p: c - rotate(q, sim.localCenter), q: q)
                let xf = bxf.mul(shapes[s].local)
                let out = p3Distance(pa, pb, xf.invMul(oxf))
                let d = out.overlap ? -1 : out.distance
                if d <= target + tolerance {
                    if iter == 0 { return 1 }
                    return t
                }
                t += (d - target) / bound
                if t >= limit { return 1 }
            }
            return t
        }
        guard shapes[other].kind == .heightfield else { return advance(shapeProxy(other), limit: tMax) }
        let start = P3Transform(p: sim.c0 - rotate(sim.q0, sim.localCenter), q: sim.q0).mul(shapes[s].local)
        let box = pa.bounds(in: oxf.invMul(start)).inflated(dAngle * extent + target + tolerance)
        var earliest = tMax
        visitProxies(other, bounds: box, translation: invRotate(oxf.q, sim.c - sim.c0) * tMax) { triangle in
            earliest = min(earliest, advance(triangle, limit: earliest))
        }
        return earliest
    }

    func sleepIslands(_ dt: Float) {
        let n = sims.count
        islandParent.removeAll()
        islandParent.resize(n, -1)
        islandMin.removeAll()
        islandMin.resize(n, Float.infinity)
        islandAwake.removeAll()
        islandAwake.resize(n, 0)
        let st = states
        let sm = sims
        let parent = islandParent
        for i in 0..<n where st[i].flags & (P3BodyFlags.alive | P3BodyFlags.dynamic) == (P3BodyFlags.alive | P3BodyFlags.dynamic) { parent[i] = Int32(i) }
        @inline(__always) func find(_ x: Int32) -> Int32 {
            var r = x
            while parent[Int(r)] != r { r = parent[Int(r)] }
            var y = x
            while parent[Int(y)] != r {
                let next = parent[Int(y)]
                parent[Int(y)] = r
                y = next
            }
            return r
        }
        @inline(__always) func union(_ a: Int32, _ b: Int32) {
            let ra = find(a), rb = find(b)
            if ra != rb {
                if ra < rb { parent[Int(rb)] = ra } else { parent[Int(ra)] = rb }
            }
        }
        @inline(__always) func connect(_ a: Int32, _ b: Int32) {
            let fa = st[Int(a)].flags, fb = st[Int(b)].flags
            if fa & P3BodyFlags.dynamic != 0 && fb & P3BodyFlags.dynamic != 0 {
                union(a, b)
            } else if fa & P3BodyFlags.kinematic != 0 && fb & P3BodyFlags.dynamic != 0 {
                if lenSq3(st[Int(a)].v) > 0 || lenSq3(st[Int(a)].w) > 0 { sm[Int(b)].sleepTime = 0 }
            } else if fb & P3BodyFlags.kinematic != 0 && fa & P3BodyFlags.dynamic != 0 {
                if lenSq3(st[Int(b)].v) > 0 || lenSq3(st[Int(b)].w) > 0 { sm[Int(a)].sleepTime = 0 }
            }
        }
        for i in 0..<contacts.count {
            let c = contacts[i]
            guard c.flags & (P3ContactFlags.touching | P3ContactFlags.sensor) == P3ContactFlags.touching else { continue }
            connect(c.bodyA, c.bodyB)
        }
        for j in 0..<joints.count {
            let jt = joints[j]
            guard jt.alive else { continue }
            connect(jt.bodyA, jt.bodyB)
            if jt.motorEnabled && jt.maxMotorForce > 0 && jt.motorSpeed != 0 {
                if st[Int(jt.bodyA)].flags & P3BodyFlags.dynamic != 0 { sm[Int(jt.bodyA)].sleepTime = 0 }
                if st[Int(jt.bodyB)].flags & P3BodyFlags.dynamic != 0 { sm[Int(jt.bodyB)].sleepTime = 0 }
            }
        }
        for i in 0..<n where parent[i] >= 0 {
            let r = Int(find(Int32(i)))
            if st[i].flags & P3BodyFlags.awake != 0 {
                islandAwake[r] = 1
                islandMin[r] = min(islandMin[r], sm[i].sleepTime)
            }
        }
        let timeToSleep = def.timeToSleep
        var awakeCount = 0
        for i in 0..<n {
            let f = st[i].flags
            if f & P3BodyFlags.alive == 0 { continue }
            if f & P3BodyFlags.kinematic != 0 {
                if f & P3BodyFlags.awake != 0 {
                    if sm[i].sleepTime >= timeToSleep { sleep(Int32(i)) } else { awakeCount += 1 }
                }
                continue
            }
            guard parent[i] >= 0 else { continue }
            let r = Int(find(Int32(i)))
            guard islandAwake[r] != 0 else { continue }
            if islandMin[r] >= timeToSleep {
                st[i].flags &= ~P3BodyFlags.awake
                st[i].v = .zero
                st[i].w = .zero
            } else {
                if f & P3BodyFlags.awake == 0 {
                    st[i].flags |= P3BodyFlags.awake
                    sm[i].sleepTime = 0
                }
                awakeCount += 1
            }
        }
        awakeBodyCount = awakeCount
    }

    public var isSleeping: Bool { awakeBodyCount == 0 && moveBuffer.count == 0 }
}
