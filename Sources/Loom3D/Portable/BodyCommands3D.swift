import Foundation
import LoomSIMD
import LoomCore
import Loom3DPhysics
import LoomDeformables

extension Scene3DModel {
    static let worldQueries: Set<String> = ["g3d.time", "g3d.position", "g3d.hit", "g3d.height", "g3d.normal"]

    func worldQuery(_ name: String, _ args: [Value]) -> Value {
        func num(_ i: Int) -> Float? { args.finiteFloat(at: i) }
        switch name {
        case "g3d.height", "g3d.normal":
            guard let x = num(0), let z = num(1), let node = terrainNode(args.count > 2 ? args[2].asString : nil),
                  let hit = terrainSurface(node, x: x, z: z) else { return .null }
            if name == "g3d.height" { return .double(Double(hit.point.y)) }
            return .list([.double(Double(hit.normal.x)), .double(Double(hit.normal.y)), .double(Double(hit.normal.z))])
        case "g3d.time":
            return .double((time * 10000).rounded() / 10000)
        case "g3d.position":
            guard let id = args.first?.asString, let n = node(id) else { return .null }
            let p = n.worldPosition
            return .list([Self.rounded(p.x), Self.rounded(p.y), Self.rounded(p.z)])
        case "g3d.hit":
            guard args.count >= 2, let id = args[0].asString, let tag = args[1].asString else { return .null }
            return hit(id, tag: tag, margin: num(2) ?? 0).map { .string($0) } ?? .null
        default:
            return .null
        }
    }

    static func commandVector(_ v: Value?) -> F3? {
        guard let l = v?.asList, l.count >= 3, let x = l[0].asDouble, let y = l[1].asDouble, let z = l[2].asDouble,
              x.isFinite, y.isFinite, z.isFinite else { return nil }
        return F3(Float(max(-1e7, min(1e7, x))), Float(max(-1e7, min(1e7, y))), Float(max(-1e7, min(1e7, z))))
    }
}

extension ScenePhysics {
    private static let vectorActionNames: Set<String> = [
        "g3d.force", "g3d.torque", "g3d.applyImpulse", "g3d.angularImpulse", "g3d.setSpin", "g3d.orient"
    ]
    static let actionNames = vectorActionNames.union([
        "g3d.push", "g3d.impulse", "g3d.setVelocity", "g3d.spin", "g3d.place", "g3d.gravity",
        "g3d.walk", "g3d.drive", "g3d.jump", "g3d.motor", "g3d.wake", "g3d.reset"
    ])
    static let queryNames = Scene3DModel.worldQueries.union([
        "g3d.velocity", "g3d.raycast", "g3d.vehicle", "g3d.grounded", "g3d.shapeCast",
        "g3d.pointQuery", "g3d.regionQuery", "g3d.body", "g3d.contacts", "g3d.overlap",
        "g3d.fixedTime", "g3d.tickBudget"
    ])

    private static let bodyShape = LoomShape.builder(["position", "center", "rotation", "velocity", "spin", "forward", "up", "right", "mass", "awake"])
    private static let contactShape = LoomShape.builder(["id", "normal", "point", "impulse"])

    private static func value(_ v: F3) -> Value { .list([.double(Double(v.x)), .double(Double(v.y)), .double(Double(v.z))]) }

    private static func quaternion(_ v: Value?) -> simd_quatf? {
        guard let l = v?.asList, l.count >= 4 else { return nil }
        let c = l.prefix(4).compactMap(\.asFiniteFloat)
        guard c.count == 4 else { return nil }
        let q = simd_quatf(ix: c[0], iy: c[1], iz: c[2], r: c[3])
        let len = simd_length(q.vector)
        return len > 1e-6 ? simd_quatf(vector: q.vector / len) : nil
    }

    private func target(_ args: [Value], in scene: Scene3DModel) -> Node3D? {
        guard let id = args.first?.asString, let n = scene.node(id), n.body >= 0 else { return nil }
        return n
    }

    static func emptyQuery(_ name: String) -> Value {
        if name == "g3d.fixedTime" { return .double(0) }
        return name == "g3d.contacts" || name == "g3d.overlap" ? .list([]) : .null
    }

    func query(_ name: String, _ args: [Value], in scene: Scene3DModel) -> Value {
        func num(_ i: Int) -> Float? { args.finiteFloat(at: i) }
        func r3(_ v: Float) -> Value { Scene3DModel.rounded(v) }
        func layerMask(_ i: Int) -> UInt32 {
            guard i < args.count, args[i] != .null else { return .max }
            return layerBits(args[i]) ?? .max
        }
        switch name {
        case "g3d.fixedTime":
            return .double((clock.time * 10_000).rounded() / 10_000)
        case "g3d.velocity":
            guard let n = target(args, in: scene) else { return .null }
            let v = world.linearVelocity(n.body)
            return .list([r3(v.x), r3(v.y), r3(v.z)])
        case "g3d.raycast":
            guard let x1 = num(0), let y1 = num(1), let z1 = num(2), let x2 = num(3), let y2 = num(4), let z2 = num(5) else { return .null }
            let start = F3(x1, y1, z1), end = F3(x2, y2, z2)
            let mask = layerMask(6)
            let rigid = world.rayCastClosest(from: start, to: end, mask: mask)
            var nearest = rigid?.fraction ?? 1
            var id = rigid.flatMap { owner($0.body) }.map { scene.idOf($0) } ?? ""
            var normal = rigid?.normal ?? .zero
            for model in deformables where model.body.category & mask != 0 {
                if let hit = model.body.raycast(from: start, to: end), hit.fraction < nearest {
                    (nearest, id, normal) = (hit.fraction, model.node.id, hit.normal)
                }
            }
            guard nearest < 1 else { return .null }
            let point = start + nearest * (end - start)
            return .record(["id": .string(id), "x": r3(point.x), "y": r3(point.y), "z": r3(point.z),
                            "nx": r3(normal.x), "ny": r3(normal.y), "nz": r3(normal.z)])
        case "g3d.vehicle":
            guard let n = target(args, in: scene), let car = vehicles[n.body] else { return .null }
            let forward = simd_act(world.rotation(n.body), ScenePhysics.vehicleForward)
            return .record(["speed": r3(simd_dot(world.linearVelocity(n.body), forward)), "wheels": .int(car.wheels.count),
                            "contacts": .int(car.wheels.filter(\.contact).count), "steer": r3(car.steerAngle * 180 / .pi)])
        case "g3d.grounded":
            guard let n = target(args, in: scene), let c = characters[n.body] else { return .null }
            return .bool(c.grounded)
        case "g3d.shapeCast":
            guard let r = num(0), let x1 = num(1), let y1 = num(2), let z1 = num(3), let x2 = num(4), let y2 = num(5), let z2 = num(6) else { return .null }
            let start = F3(x1, y1, z1), end = F3(x2, y2, z2)
            let length = simd_length(end - start)
            guard length > 0, length < 10_000 else { return .null }
            guard let hit = world.shapeCast(.sphere(radius: min(max(r, 0.001), 100)), from: P3Transform(p: start), translation: end - start, mask: layerMask(7)) else { return .null }
            let center = start + hit.fraction * (end - start)
            return .record(["id": .string(owner(hit.body).map { scene.idOf($0) } ?? ""), "x": r3(center.x), "y": r3(center.y), "z": r3(center.z),
                            "nx": r3(hit.normal.x), "ny": r3(hit.normal.y), "nz": r3(hit.normal.z), "fraction": r3(hit.fraction)])
        case "g3d.pointQuery", "g3d.regionQuery":
            guard let x = num(0), let y = num(1), let z = num(2) else { return .null }
            let a = F3(x, y, z)
            let b = F3(num(3) ?? x, num(4) ?? y, num(5) ?? z)
            let lo = simd_min(a, b), hi = simd_max(a, b)
            var shapes: [Int32] = []
            let pose = P3Transform(p: (lo + hi) * 0.5)
            world.overlap(.box(halfExtents: simd_max((hi - lo) * 0.5, F3(repeating: 0.0001))), at: pose, &shapes)
            var ids = Set<String>()
            for shape in shapes.prefix(256) {
                if let n = owner(world.bodyOwningShape(shape)), !n.id.isEmpty { ids.insert(n.id) }
            }
            for model in deformables {
                let r = F3(repeating: model.body.radius)
                if !model.node.id.isEmpty && !any(model.mesh.hi + r .< lo) && !any(model.mesh.lo - r .> hi) { ids.insert(model.node.id) }
            }
            let sorted = ids.sorted()
            if name == "g3d.pointQuery" { return sorted.first.map(Value.string) ?? .null }
            return .list(sorted.prefix(64).map(Value.string))
        case "g3d.body":
            guard let n = target(args, in: scene), world.isValid(n.body) else { return .null }
            let w = world, b = n.body
            let q = w.rotation(b)
            return Self.bodyShape.make([
                Self.value(w.position(b)),
                Self.value(w.center(b)),
                .list([.double(Double(q.imag.x)), .double(Double(q.imag.y)), .double(Double(q.imag.z)), .double(Double(q.real))]),
                Self.value(w.linearVelocity(b)),
                Self.value(w.angularVelocity(b)),
                Self.value(simd_act(q, F3(0, 0, -1))),
                Self.value(simd_act(q, F3(0, 1, 0))),
                Self.value(simd_act(q, F3(1, 0, 0))),
                .double(Double(w.mass(b))),
                .bool(w.isAwake(b)),
            ])
        case "g3d.contacts":
            guard let n = target(args, in: scene), world.isValid(n.body) else { return .list([]) }
            var out: [Value] = []
            world.visitTouching(n.body) { other, normal, point, impulse in
                guard out.count < 16 else { return }
                out.append(Self.contactShape.make([.string(self.owner(other).map { scene.idOf($0) } ?? ""), Self.value(normal), Self.value(point), .double(Double(impulse))]))
            }
            return .list(out)
        case "g3d.overlap":
            guard let c = Scene3DModel.commandVector(args.first), let r = args.count > 1 ? args[1].asDouble : nil, r.isFinite else { return .list([]) }
            var shapes: [Int32] = []
            world.overlap(.sphere(radius: Float(max(0.001, min(r, 1000)))), at: P3Transform(p: c), mask: layerMask(2), &shapes)
            var ids = Set<String>()
            for shape in shapes.prefix(256) {
                if let o = owner(world.bodyOwningShape(shape)) {
                    let id = scene.idOf(o)
                    if !id.isEmpty { ids.insert(id) }
                }
            }
            return .list(ids.sorted().prefix(64).map(Value.string))
        default:
            return .null
        }
    }

    func applyBodyCommand(_ name: String, _ args: [Value], in scene: Scene3DModel, gravity: inout F3) -> (awake: Bool, redraw: Bool)? {
        func num(_ i: Int) -> Float? { args.clampedFloat(at: i, limit: 1e6) }
        func vec(_ from: Int) -> F3? {
            guard let x = num(from), let y = num(from + 1), let z = num(from + 2) else { return nil }
            return F3(x, y, z)
        }
        if Self.vectorActionNames.contains(name) {
            guard let n = target(args, in: scene), world.isValid(n.body), applyVectorCommand(name, args, to: n) else { return nil }
            world.wake(n.body)
            kicked = true
            return (true, false)
        }
        if let id = args.first?.asString, ["g3d.push", "g3d.setVelocity", "g3d.place"].contains(name),
           let model = deformables.first(where: { $0.node.id == id }), let value = vec(1) {
            wakeDeformable(model)
            if name == "g3d.place" {
                model.body.move(by: value - model.body.center)
                model.body.kick(.zero, replacing: true)
            } else {
                model.body.kick(value, replacing: name == "g3d.setVelocity")
            }
            model.draw(alpha: 1)
            return (true, true)
        }
        let w = world
        switch name {
        case "g3d.push":
            guard let n = target(args, in: scene), let v = vec(1) else { return nil }
            w.setLinearVelocity(n.body, w.linearVelocity(n.body) + v)
        case "g3d.impulse":
            guard let n = target(args, in: scene), let v = vec(1) else { return nil }
            w.applyLinearImpulse(n.body, v)
        case "g3d.setVelocity":
            guard let n = target(args, in: scene), let v = vec(1) else { return nil }
            w.setLinearVelocity(n.body, v)
        case "g3d.spin":
            guard let n = target(args, in: scene), let v = vec(1) else { return nil }
            w.setAngularVelocity(n.body, w.angularVelocity(n.body) + v * (.pi / 180))
        case "g3d.place":
            guard let n = target(args, in: scene), let p = vec(1) else { return nil }
            w.setTransform(n.body, position: p, rotation: w.rotation(n.body))
            w.setLinearVelocity(n.body, .zero)
            w.setAngularVelocity(n.body, .zero)
            characters[n.body]?.vy = 0
            n.bodyPos = p
            n.bodyAwake = true
        case "g3d.gravity":
            guard let g = vec(0) else { return nil }
            gravity = g
            setGravity(g)
        case "g3d.walk":
            guard let n = target(args, in: scene), let x = num(1), let z = num(2) else { return nil }
            navAgents[n.body] = nil
            walkCharacter(n.body, F3(x, 0, z))
        case "g3d.drive":
            guard let n = target(args, in: scene), let throttle = num(1) else { return nil }
            driveVehicle(n.body, throttle: throttle, steer: num(2) ?? 0, brake: num(3) ?? 0)
        case "g3d.jump":
            guard let n = target(args, in: scene) else { return nil }
            jumpCharacter(n.body, num(1))
        case "g3d.motor":
            guard let n = target(args, in: scene), let speed = num(1) else { return nil }
            setMotor(n, speed)
        case "g3d.wake":
            wakeAll()
        case "g3d.reset":
            reset(scene)
        default:
            return nil
        }
        kicked = true
        return (!sleeping, true)
    }

    private func applyVectorCommand(_ name: String, _ args: [Value], to n: Node3D) -> Bool {
        guard args.count > 1 else { return false }
        let w = world, b = n.body
        switch name {
        case "g3d.force":
            guard let f = Scene3DModel.commandVector(args[1]) else { return false }
            w.applyForce(b, f, at: Scene3DModel.commandVector(args.count > 2 ? args[2] : nil))
        case "g3d.torque":
            guard let t = Scene3DModel.commandVector(args[1]) else { return false }
            w.applyTorque(b, t)
        case "g3d.applyImpulse":
            guard let i = Scene3DModel.commandVector(args[1]) else { return false }
            w.applyLinearImpulse(b, i, at: Scene3DModel.commandVector(args.count > 2 ? args[2] : nil))
        case "g3d.angularImpulse":
            guard let i = Scene3DModel.commandVector(args[1]) else { return false }
            w.applyAngularImpulse(b, i)
        case "g3d.setSpin":
            guard let s = Scene3DModel.commandVector(args[1]) else { return false }
            w.setAngularVelocity(b, s)
        case "g3d.orient":
            guard let q = Self.quaternion(args[1]) else { return false }
            w.setTransform(b, position: w.position(b), rotation: q)
            n.bodyRot = q
        default:
            return false
        }
        return true
    }
}
