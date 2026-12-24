import Foundation
import LoomSIMD

private struct GrassBlade3D {
    let origin, across, down: F3
    let tint: F4
    let receives: Bool
    let glyph: RasterGlyph3D
    let filter: RasterGlyph3D.Filter
    let left, right, top, bottom: Int
    let base, dx, dy: F4

    init?(origin: F3, across: F3, down: F3, tint: F4, receives: Bool, glyph: RasterGlyph3D, projection: M4, half: SIMD2<Float>) {
        let a = projection * F4(origin, 1), u = projection * F4(across, 0), v = projection * F4(down, 0)
        let b = a + u, c = a + v, d = b + v
        guard max(a.z, b.z, c.z, d.z) >= 0 else { return nil }
        let size = half * 2
        var low = SIMD2<Float>.zero, high = size
        if min(a.w, b.w, c.w, d.w) > 0 {
            func pixel(_ p: F4) -> SIMD2<Float> { half + SIMD2(p.x, -p.y) / p.w * half }
            let p = pixel(a), q = pixel(b), r = pixel(c), s = pixel(d)
            low = pointwiseMax(low, pointwiseMin(pointwiseMin(p, q), pointwiseMin(r, s)))
            high = pointwiseMin(high, pointwiseMax(pointwiseMax(p, q), pointwiseMax(r, s)))
        }
        guard low.x < high.x, low.y < high.y else { return nil }
        left = Int(low.x)
        right = Int(high.x.rounded(.up))
        top = Int(low.y)
        bottom = Int(high.y.rounded(.up))
        func screen(_ p: F4) -> F3 { F3((p.x + p.w) * half.x, (p.w - p.y) * half.y, p.w) }
        let (x, y, start) = RasterMaterials3D.inverse((screen(u), screen(v), screen(a)))
        let z = F3(u.z, v.z, a.z)
        base = F4(start, simd_dot(z, start))
        dx = F4(x, simd_dot(z, x))
        dy = F4(y, simd_dot(z, y))
        guard x != .zero, y != .zero, (base * 0).sum() == 0, (dx * 0).sum() == 0, (dy * 0).sum() == 0 else { return nil }
        let w = (a.w + d.w) * 0.5
        func slope(_ delta: F3) -> SIMD2<Float> { (SIMD2(delta.x, delta.y) - delta.z * 0.5) * w }
        filter = RasterGlyph3D.Filter(dx: slope(x), dy: slope(y))
        self.origin = origin
        self.across = across
        self.down = down
        self.tint = tint
        self.receives = receives
        self.glyph = glyph
    }
}

final class RasterGrass3D {
    private var glyphs: [Int: RasterGlyph3D?] = [:]
    private var blades: [GrassBlade3D] = []
    private var bands: [[UInt32]] = []
    private var pushers: [F3] = []
    private(set) var animating = false

    var bytes: Int {
        blades.capacity * MemoryLayout<GrassBlade3D>.stride + bands.reduce(0) { $0 + $1.capacity * 4 }
            + glyphs.values.reduce(0) { $0 + ($1?.bytes ?? 0) }
    }

    func prepare(_ fields: [(Node3D, GlyphGrass3D)], _ scene: Scene3DModel, _ view: SceneView3D, _ frame: RasterFrame3D, mask: SceneGlyph3D) {
        let count = frame.bands.count
        animating = false
        blades.removeAll(keepingCapacity: true)
        if bands.count != count { bands = Array(repeating: [], count: count) }
        for band in bands.indices {
            let keep = bands[band].capacity <= max(4096, bands[band].count * 4)
            bands[band].removeAll(keepingCapacity: keep)
        }
        pushers.removeAll(keepingCapacity: true)
        for p in scene.grassPushers {
            guard let node = scene.node(p.id), node.shown else { continue }
            let at = node.worldPosition
            pushers.append(F3(at.x, at.z, p.radius))
        }
        var available = max(65_536, frame.width * frame.height * 16)
        for (i, field) in fields.enumerated() {
            let share = available / (fields.count - i)
            available -= add(field.0, field.1, scene, view, half: frame.half, mask: mask, budget: share)
        }
    }

    private static func coprimeStep(_ count: Int) -> Int {
        var step = max(1, Int(Double(count) * ((5.0.squareRoot() - 1) / 2)))
        while step > 1 {
            var a = count, b = step
            while b != 0 { (a, b) = (b, a % b) }
            if a == 1 { break }
            step -= 1
        }
        return step
    }

    private func bend(at root: F3) -> F3 {
        var bend = F3.zero
        for p in pushers {
            let d = SIMD2(root.x - p.x, root.z - p.y), distance = simd_length(d)
            guard distance < p.z, distance >= 1e-3 else { continue }
            let f = 1 - distance / p.z
            bend += F3(d.x / distance, 1, d.y / distance) * (f * f)
        }
        return bend
    }

    private func gustWave(_ root: F3, _ time: Float, _ phases: ScenePhases3D) -> Float {
        let phase = simd_dot(root, phases.direction) * 0.8
        let first = Float(2 * Double.pi * 847 / ScenePhases3D.clockWrap)
        let second = Float(2 * Double.pi * 1890 / ScenePhases3D.clockWrap)
        let wave = -0.3 / first * cos(first * time - phase) - 0.15 / second * cos(second * time - phase * 1.7 + root.x * 0.3)
        return Float(phases.wind * phases.gust) * wave
    }

    private func add(_ node: Node3D, _ grass: GlyphGrass3D, _ scene: Scene3DModel, _ view: SceneView3D, half: SIMD2<Float>, mask: SceneGlyph3D, budget: Int) -> Int {
        let step = Self.coprimeStep(grass.cards.count)
        var area = budget, index = 0
        let matrix = node.instance, axis = matrix.columns.1
        let scale = simd_length(F3(axis.x, axis.y, axis.z)), color = Scene3DModel.rgb(node.color)
        let live = grass.live, start = blades.count, phases = view.phases
        let time = Float(scene.time.truncatingRemainder(dividingBy: ScenePhases3D.clockWrap))
        let clock = scene.time * Double(live.rate) * 2 * .pi + phases.gustTurns * Double(live.wind) * 1.5
        let cycle = Float(clock.truncatingRemainder(dividingBy: 2 * .pi))
        for _ in grass.cards.indices {
            let card = grass.cards[index]
            index += step
            if index >= grass.cards.count { index -= grass.cards.count }
            let code = Int(card.glyph & 255), key = code + grass.weight * 256
            if glyphs[key] == nil { glyphs[key] = .some(RasterGlyph3D(code, weight: grass.weight, codes: scene.glyphCodes, mask: mask)) }
            guard let glyph = glyphs[key] ?? nil else { continue }
            let at = matrix * F4(card.x, card.y, card.z, 1), root = F3(at.x, at.y, at.z)
            let toEye = view.eye - root, h = card.height * scale
            let facing = simd_length(toEye) > 1e-4 ? simd_normalize(toEye) : F3(0, 0, 1)
            let side = simd_cross(F3(0, 1, 0), facing)
            let right = simd_length(side) > 1e-3 ? simd_normalize(side) : F3(1, 0, 0)
            let up = simd_normalize(simd_cross(facing, right))
            let phase = Float(card.glyph >> 24) / 255 * 6.2831
            let sway = sin(Float(phases.sway) + root.x * 0.7 + root.z * 0.4 + phase) * 0.12 * grass.sway * Float(phases.gust)
            let push = bend(at: root)
            var wave: Float = 0
            if live.enabled {
                let motion = simd_length(SIMD2(push.x, push.z)) + push.y
                wave = sin(cycle + live.wind * 1.5 * gustWave(root, time, phases) + live.motion * motion * 3 + phase)
            }
            let bent = F3(push.x, -min(push.y, 1) * 0.45, push.z)
            let rise = (up * (1 + 0.08 * wave) + right * sway + bent) * h
            let across = right * (0.625 * h), tint = color * Scene3DModel.rgb(card.color) * (1 + 0.12 * wave)
            guard let blade = GrassBlade3D(origin: root + rise - across * 0.5, across: across, down: -rise, tint: F4(tint, 1),
                                           receives: node.receiveShadow, glyph: glyph, projection: view.viewProj, half: half) else { continue }
            let cost = (blade.right - blade.left) * (blade.bottom - blade.top)
            guard cost <= area else { continue }
            area -= cost
            let id = UInt32(blades.count)
            blades.append(blade)
            for band in (blade.top / RasterLane3D.bandHeight)...((blade.bottom - 1) / RasterLane3D.bandHeight) { bands[band].append(id) }
            if area == 0 { break }
        }
        if blades.count > start, grass.sway > 0 || live.rate > 0 { animating = true }
        return budget - area
    }

    func draws(_ band: Int) -> Bool { !bands[band].isEmpty }

    func draw(_ frame: RasterFrame3D, top: Int, bottom: Int, depth: inout [SIMD4<Float>], samples: inout [SIMD4<UInt8>]) {
        var surface = RasterSurface3D(material: 1, roughness: 0, metalness: 0)
        let sx = RasterLane3D.samplesX, sy = RasterLane3D.samplesY
        for id in bands[top / RasterLane3D.bandHeight] {
            let blade = blades[Int(id)]
            let dx = blade.dx, dy = blade.dy
            let du = sx * dx.x + sy * dy.x, dv = sx * dx.y + sy * dy.y
            let dq = sx * dx.z + sy * dy.z, dz = sx * dx.w + sy * dy.w
            surface.receives = blade.receives
            for y in max(top, blade.top)..<min(bottom, blade.bottom) {
                let row = (y - top) * frame.width, origin = blade.base + dy * Float(y)
                for x in blade.left..<blade.right {
                    let i = row + x, at = origin + dx * Float(x)
                    let z = dz + at.w
                    var covered = (z .< depth[i]) .& (z .>= 0)
                    guard any(covered) else { continue }
                    let u = du + at.x, v = dv + at.y, q = dq + at.z
                    covered = covered .& (u .>= 0) .& (u .< q) .& (v .>= 0) .& (v .< q)
                    guard any(covered) else { continue }
                    let center = at + (dx + dy) * 0.5
                    let uv = SIMD2(center.x, center.y) / center.z
                    guard blade.glyph.covers(uv, filter: blade.filter) else { continue }
                    let world = F4(blade.origin + blade.across * uv.x + blade.down * uv.y, 0)
                    let base = blade.tint * (0.7 + (1 - uv.y) * 0.4)
                    let lit = frame.light.color(surface, base: base, occlusion: 1, world: world, normal: F4(0, 1, 0, 0))
                    let pixel = RasterLane3D.bytes(frame.light.fogged(lit, at: world))
                    depth[i] = depth[i].replacing(with: z, where: covered)
                    for s in 0..<4 where covered[s] { samples[i * 4 + s] = pixel }
                }
            }
        }
    }
}
