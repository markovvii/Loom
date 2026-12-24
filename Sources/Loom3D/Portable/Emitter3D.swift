import Foundation
import LoomCore
import LoomSIMD

struct EmitterCurve3D: Equatable {
    static let maxKeys = 16
    private(set) var times: [Float]
    private(set) var values: [F4]
    private var starts: [F4] = []
    private var slopes: [F4] = []

    init?(_ value: Value?, _ read: (Value) -> F4?) {
        guard let list = value?.asList, !list.isEmpty else { return nil }
        times = []
        values = []
        for item in list.prefix(Self.maxKeys) {
            guard let pair = item.asList, pair.count == 2, let v = read(pair[1]) else { continue }
            times.append(max(times.last ?? 0, Scene3DModel.float(pair[0], 0).clamped(0...1)))
            values.append(v)
        }
        if times.isEmpty { return nil }
        for i in 0...times.count {
            let inner = i > 0 && i < times.count && times[i] > times[i - 1]
            let slope = inner ? (values[i] - values[i - 1]) / (times[i] - times[i - 1]) : .zero
            slopes.append(slope)
            starts.append(values[max(i - 1, 0)] - slope * times[max(i - 1, 0)])
        }
    }

    @inline(__always)
    func at(_ t: Float) -> F4 {
        var next = 0
        while next < times.count, times[next] <= t { next += 1 }
        return starts[next] + slopes[next] * t
    }
}

struct EmitterField3D: Equatable {
    enum Kind: String { case radial, vortex }
    static let maxFields = 4
    var kind: Kind
    var at: F3
    var axis: F3
    var strength: Float
    var half: F3?

    init?(_ value: Value) {
        guard case let .record(r) = value, let kind = Kind(rawValue: r["kind"]?.asString ?? "") else { return nil }
        self.kind = kind
        at = Scene3DModel.vec(r["at"], .zero)
        let axis = Scene3DModel.vec(r["axis"], F3(0, 1, 0))
        self.axis = simd_length(axis) > 1e-4 ? simd_normalize(axis) : F3(0, 1, 0)
        strength = Scene3DModel.float(r["strength"], 1).clamped(-10_000...10_000)
        half = r["size"].map { simd_abs(Scene3DModel.vec($0, F3(repeating: 1))) * 0.5 }
    }

    func acceleration(_ p: F3) -> F3 {
        let d = p - at
        if let half, abs(d.x) > half.x || abs(d.y) > half.y || abs(d.z) > half.z { return .zero }
        switch kind {
        case .radial:
            let square = max(simd_length_squared(d), 0.01)
            return d * (strength / (square * square.squareRoot()))
        case .vortex:
            let side = simd_cross(axis, d), length = simd_length(side)
            return length > 1e-6 ? side * (strength * simd_length(d) / length) : .zero
        }
    }
}

struct EmitterSpec3D: Equatable {
    enum Emission: String { case surface, volume }
    enum Blend: String { case alpha, additive }

    var image = ""
    var columns = 1
    var rows = 1
    var fps: Float = 0
    var rate: Float = 10
    var life = SIMD2<Float>(1, 1)
    var velocity = SIMD2<Float>(1, 1)
    var direction: F3? = F3(0, 1, 0)
    var across: (F3, F3)?
    var spread: Float = 0
    var area = F3.zero
    var emission = Emission.surface
    var gravity = F3.zero
    var fields: [EmitterField3D] = []
    var size = SIMD2<Float>(0.1, 0.1)
    var sizeCurve: EmitterCurve3D?
    var color: UInt32 = 0xFFFF_FFFF
    var variation = F4.zero
    var colorCurve: EmitterCurve3D?
    var opacityCurve: EmitterCurve3D?
    var intensity = SIMD2<Float>(1, 1)
    var angle = SIMD2<Float>(0, 0)
    var stretch: Float = 0
    var facing: F3?
    var blend = Blend.alpha
    var warmUp: Float = 0
    var speed: Float = 1
    var seed: UInt32 = 1

    static let maxEmitters = 16
    static let maxWarmUp: Float = 30

    static func budget(_ trust: LoomTrust) -> Int {
        switch trust {
        case .untrusted: return 1000
        case .user: return 4000
        case .app: return 8000
        }
    }

    static func == (a: EmitterSpec3D, b: EmitterSpec3D) -> Bool {
        a.image == b.image && a.columns == b.columns && a.rows == b.rows && a.fps == b.fps && a.rate == b.rate && a.life == b.life && a.velocity == b.velocity
            && a.direction == b.direction && a.across?.0 == b.across?.0 && a.across?.1 == b.across?.1 && a.spread == b.spread && a.area == b.area
            && a.emission == b.emission && a.gravity == b.gravity && a.fields == b.fields && a.size == b.size && a.sizeCurve == b.sizeCurve
            && a.color == b.color && a.variation == b.variation && a.colorCurve == b.colorCurve && a.opacityCurve == b.opacityCurve
            && a.intensity == b.intensity && a.angle == b.angle && a.stretch == b.stretch && a.facing == b.facing && a.blend == b.blend
            && a.warmUp == b.warmUp && a.speed == b.speed && a.seed == b.seed
    }

    init(_ value: Value?) {
        guard case let .record(r)? = value else { return }
        image = r["image"]?.asString.map { String($0.prefix(200)) } ?? ""
        if let l = r["frames"]?.asList, l.count == 2 {
            columns = Int(Scene3DModel.float(l[0], 1).clamped(1...64))
            rows = Int(Scene3DModel.float(l[1], 1).clamped(1...64))
        }
        fps = Scene3DModel.float(r["fps"], 0).clamped(0...120)
        rate = Scene3DModel.float(r["rate"], rate).clamped(0...10_000)
        life = ParticlesSpec3D.range(r["life"], life, 0.02...60)
        velocity = ParticlesSpec3D.range(r["velocity"], velocity, -1000...1000)
        if r["direction"]?.asString == "random" {
            direction = nil
        } else {
            direction = Scene3DModel.vec(r["direction"], F3(0, 1, 0)).clamped(lowerBound: F3(repeating: -100), upperBound: F3(repeating: 100))
        }
        if let l = r["across"]?.asList, l.count == 2 { across = (Scene3DModel.vec(l[0], .zero), Scene3DModel.vec(l[1], .zero)) }
        spread = Scene3DModel.float(r["spread"], 0).clamped(0...180) * .pi / 180
        area = simd_abs(Scene3DModel.vec(r["area"], .zero)).clamped(lowerBound: .zero, upperBound: F3(repeating: 1000))
        emission = Emission(rawValue: r["from"]?.asString ?? "") ?? .surface
        gravity = ParticlesSpec3D.vector(r["gravity"], .zero, limit: 100)
        fields = (r["fields"]?.asList ?? []).prefix(EmitterField3D.maxFields).compactMap(EmitterField3D.init)
        size = ParticlesSpec3D.range(r["size"], size, 0...100)
        let number: (Value) -> F4? = { v in v.asDouble.map { F4(repeating: Float($0.isFinite ? min(max($0, -100), 100) : 0)) } }
        sizeCurve = EmitterCurve3D(r["sizeCurve"], number)
        opacityCurve = EmitterCurve3D(r["opacityCurve"], number)
        color = Scene3DModel.color(r["color"], color)
        if let l = r["variation"]?.asList, l.count >= 3 {
            variation = F4(Scene3DModel.vec(.list(Array(l.prefix(3))), .zero), l.count > 3 ? Scene3DModel.float(l[3], 0) : 0)
        }
        colorCurve = EmitterCurve3D(r["colorCurve"]) { SceneLight3D.linear(Scene3DModel.color($0, 0xFFFF_FFFF)) }
        intensity = ParticlesSpec3D.range(r["intensity"], intensity, 0...100)
        angle = ParticlesSpec3D.range(r["angle"], angle, -3600...3600) * (.pi / 180)
        stretch = Scene3DModel.float(r["stretch"], 0).clamped(0...10)
        if r["facing"]?.asList != nil {
            let n = Scene3DModel.vec(r["facing"], .zero)
            facing = simd_length(n) > 1e-4 ? simd_normalize(n) : nil
        }
        blend = Blend(rawValue: r["blend"]?.asString ?? "") ?? .alpha
        warmUp = Scene3DModel.float(r["warmUp"], 0).clamped(0...Self.maxWarmUp)
        speed = Scene3DModel.float(r["speed"], 1).clamped(0...20)
        seed = UInt32(truncatingIfNeeded: Int(Scene3DModel.float(r["seed"], 1)))
    }

    var texture: Value? {
        image.isEmpty ? nil : .list([.record(LoomRecord(["asset": .string(image), "filter": .string("trilinear")]))])
    }
}

struct EmitterParticle3D {
    var place: F4
    var motion: F4
    var color: F4
    var size: Float
    var angle: Float

    init(position: F3, velocity: F3, color: F4, age: Float, life: Float, size: Float, intensity: Float, angle: Float) {
        place = F4(position, age)
        motion = F4(velocity, life)
        self.color = color * F4(intensity, intensity, intensity, 1)
        self.size = size
        self.angle = angle
    }

    var position: F3 { F3(place.x, place.y, place.z) }
    var velocity: F3 { F3(motion.x, motion.y, motion.z) }
    var age: Float { place.w }
    var life: Float { motion.w }

    @inline(__always)
    mutating func drift(_ dt: Float) {
        var step = motion
        step.w = 1
        place += step * dt
    }
}

struct EmitterInstance3D {
    var place: F4
    var motion: F4
    var color: F4
    var extra: F4
}

struct EmitterRandom3D {
    private var state: UInt64

    init(_ seed: UInt32) { state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 0x2545_F491_4F6C_DD1D }

    mutating func unit() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let word = UInt32(truncatingIfNeeded: (state >> 33) ^ (state >> 14))
        return Float(word >> 8) / 16_777_216
    }

    mutating func within(_ range: SIMD2<Float>) -> Float {
        range.x == range.y ? range.x : range.x + (range.y - range.x) * unit()
    }

    mutating func around() -> Float { unit() - 0.5 }
}

final class Emitter3D {
    private(set) var spec: EmitterSpec3D
    private(set) var particles: [EmitterParticle3D] = []
    private var random: EmitterRandom3D
    private var due: Float = 0
    private var warmed = false
    static let step: Float = 1.0 / 60

    init(_ spec: EmitterSpec3D) {
        self.spec = spec
        random = EmitterRandom3D(spec.seed)
    }

    var isActive: Bool { spec.speed > 0 && (spec.rate > 0 || !particles.isEmpty) }

    func update(_ next: EmitterSpec3D) {
        let restarts = next.seed != spec.seed
        spec = next
        guard restarts else { return }
        particles.removeAll(keepingCapacity: true)
        random = EmitterRandom3D(next.seed)
        due = 0
        warmed = false
    }

    func advance(_ dt: Float, world: M4, budget: Int) {
        if particles.count > budget { particles.removeLast(particles.count - max(0, budget)) }
        if !warmed {
            warmed = true
            for _ in 0..<Int((spec.warmUp / Self.step).rounded()) { move(Self.step * spec.speed, world: world, budget: budget) }
        }
        guard dt > 0 else { return }
        let steps = max(1, (dt / Self.step - 0.01).rounded(.up))
        for _ in 0..<Int(steps) { move(dt / steps * spec.speed, world: world, budget: budget) }
    }

    private func move(_ dt: Float, world: M4, budget: Int) {
        guard dt > 0 else { return }
        var live: [EmitterParticle3D] = []
        swap(&live, &particles)
        defer { swap(&live, &particles) }
        let gravity = spec.gravity, fields = spec.fields, falls = gravity != .zero || !fields.isEmpty
        var kept = 0
        for i in live.indices {
            var p = live[i]
            p.drift(dt)
            if p.age >= p.life { continue }
            if falls {
                var acceleration = gravity
                for field in fields { acceleration += field.acceleration(p.position) }
                p.motion += F4(acceleration, 0) * dt
            }
            live[kept] = p
            kept += 1
        }
        live.removeLast(live.count - kept)
        due += spec.rate * dt
        let births = Int(due)
        due -= Float(births)
        for k in 0..<births where live.count < budget {
            var p = born(world)
            p.drift(min((due + Float(births - 1 - k)) / max(spec.rate, 1e-3), dt))
            live.append(p)
        }
    }

    private func born(_ world: M4) -> EmitterParticle3D {
        let velocity: F3
        let speed = random.within(spec.velocity)
        if let direction = spec.direction {
            let rise = 1 - random.unit() * (1 - cos(spec.spread)), turn = random.unit() * 2 * .pi
            let (a, b) = spec.across ?? Self.basis(direction)
            let out = max(0, 1 - rise * rise).squareRoot()
            let first = a * cos(turn), second = b * sin(turn)
            velocity = (direction * rise + (first + second) * out) * speed
        } else {
            let r = F3(random.around(), random.around(), random.around()) * 2
            velocity = r / (1 + simd_length_squared(r)).squareRoot() * speed
        }
        let position = world * F4(birthplace(), 1), heading = world * F4(velocity, 0)
        return EmitterParticle3D(position: F3(position.x, position.y, position.z), velocity: F3(heading.x, heading.y, heading.z),
                                 color: SceneLight3D.varied(SceneLight3D.linear(spec.color), by: spec.variation * F4(random.around(), random.around(), random.around(), random.around())),
                                 age: 0, life: random.within(spec.life), size: random.within(spec.size), intensity: random.within(spec.intensity), angle: random.within(spec.angle))
    }

    static func basis(_ d: F3) -> (F3, F3) {
        let length = simd_length(d)
        guard length > 1e-6 else { return (.zero, .zero) }
        let n = d / length
        let a = simd_normalize(simd_cross(abs(n.y) < 0.9 ? F3(0, 1, 0) : F3(1, 0, 0), n))
        return (a * length, simd_cross(n, a) * length)
    }

    private func birthplace() -> F3 {
        let area = spec.area
        var p = F3(random.around(), random.around(), random.around()) * area
        guard spec.emission == .surface, area.min() > 0 else { return p }
        let faces = F3(area.y * area.z, area.x * area.z, area.x * area.y)
        let pick = random.unit() * faces.sum(), side: Float = random.unit() < 0.5 ? -0.5 : 0.5
        if pick < faces.x { p.x = area.x * side } else if pick < faces.x + faces.y { p.y = area.y * side } else { p.z = area.z * side }
        return p
    }

    func instances(_ range: Range<Int>) -> [EmitterInstance3D] {
        let spec = spec, particles = particles
        var made: [EmitterInstance3D] = []
        made.reserveCapacity(range.count)
        for i in range { made.append(spec.instance(particles[i])) }
        return made
    }
}

extension EmitterSpec3D {
    @inline(__always)
    func instance(_ p: EmitterParticle3D) -> EmitterInstance3D {
        let t = p.age / p.life
        var color = p.color
        if let colorCurve { color *= colorCurve.at(t) }
        if let opacityCurve { color.w *= opacityCurve.at(t).x }
        color.w = min(max(color.w, 0), 1)
        var place = p.place, motion = p.motion * stretch
        place.w = max(0, p.size * (sizeCurve?.at(t).x ?? 1))
        motion.w = p.angle
        let cells = columns * rows
        let frame = cells > 1 ? (p.age * fps).truncatingRemainder(dividingBy: Float(cells)) : 0
        return EmitterInstance3D(place: place, motion: motion, color: color, extra: F4(frame, Float(columns), Float(rows), 0))
    }
}

enum SceneLight3D {
    static func linear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }

    static func linear(_ packed: UInt32) -> F4 {
        let c = Scene3DModel.rgb(packed)
        return F4(linear(c.x), linear(c.y), linear(c.z), Float(packed >> 24) / 255)
    }

    static func varied(_ c: F4, by change: F4) -> F4 {
        guard change != .zero else { return c }
        let high = max(c.x, c.y, c.z), low = min(c.x, c.y, c.z), range = high - low
        var hue: Float = 0
        if range > 0 {
            if high == c.x { hue = (c.y - c.z) / range } else if high == c.y { hue = 2 + (c.z - c.x) / range } else { hue = 4 + (c.x - c.y) / range }
        }
        hue = hue / 6 + change.x
        hue -= hue.rounded(.down)
        let saturation = ((high > 0 ? range / high : 0) + change.y).clamped(0...1), value = max(0, high + change.z)
        func channel(_ n: Float) -> Float {
            let k = (n + hue * 6).truncatingRemainder(dividingBy: 6)
            return value - value * saturation * max(0, min(k, 4 - k, 1))
        }
        return F4(channel(5), channel(3), channel(1), (c.w + change.w).clamped(0...1))
    }
}
