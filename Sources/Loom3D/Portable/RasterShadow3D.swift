import Foundation
import LoomSIMD

final class RasterShadow3D {
    private static let side = SceneShadows3D.mapSize
    private static let maxOverdraw = 16
    private var x = F4.zero, y = F4.zero, z = F4.zero, origin = F4.zero
    private var offset: Float = 0
    private var bias: Float = 0
    private var depth: [Float] = []
    private var remaining = 0

    var bytes: Int { depth.capacity * MemoryLayout<Float>.stride }

    func begin(_ projection: SceneShadows3D.Projection) {
        let half = Float(Self.side) * 0.5
        func column(_ v: F4) -> F4 { F4(v.x * half, v.y * -half, v.z, 0) }
        let m = projection.matrix.columns
        (x, y, z, origin) = (column(m.0), column(m.1), column(m.2), column(m.3) + F4(half, half, 0, 0))
        offset = projection.texel * 1.5
        bias = projection.bias
        remaining = Self.side * Self.side * Self.maxOverdraw
        if depth.isEmpty {
            depth = Array(repeating: 1, count: Self.side * Self.side)
        } else {
            for i in depth.indices { depth[i] = 1 }
        }
    }

    @inline(__always)
    private func project(_ point: F3) -> F4 {
        x * point.x + y * point.y + z * point.z + origin
    }

    static func cardAxes(_ direction: F3) -> (right: F3, up: F3) {
        let across = simd_cross(F3(0, 1, 0), direction)
        let right = simd_length(across) > 1e-3 ? simd_normalize(across) : F3(1, 0, 0)
        return (right, simd_cross(direction, right))
    }

    func cast(_ a: F3, _ b: F3, _ c: F3, culls: Bool) {
        guard remaining >= 0 else { return }
        let first = project(a), second = project(b), third = project(c)
        let p = SIMD2(Double(first.x), Double(first.y))
        var q = SIMD2(Double(second.x), Double(second.y)), r = SIMD2(Double(third.x), Double(third.y))
        var area = (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        guard area.isFinite, area != 0, area < 0 || !culls else { return }
        let low = pointwiseMin(p, pointwiseMin(q, r)), high = pointwiseMax(p, pointwiseMax(q, r))
        let top = max(0, (low.y - 0.5).rounded(.up)), bottom = min(Double(Self.side - 1), (high.y - 0.5).rounded(.down))
        guard top <= bottom, low.x < Double(Self.side), high.x >= 0 else { return }
        var dz1 = Double(second.z) - Double(first.z), dz2 = Double(third.z) - Double(first.z)
        if area < 0 {
            swap(&q, &r)
            swap(&dz1, &dz2)
            area = -area
        }
        let across = (dz1 * (r.y - p.y) - dz2 * (q.y - p.y)) / area
        let down = (dz2 * (q.x - p.x) - dz1 * (r.x - p.x)) / area
        let slopeBias = min(0.02, 2.5 * max(abs(across), abs(down)) + Double(Float.ulpOfOne) * 2)
        let edges = (RasterEdge3D(p, q), RasterEdge3D(q, r), RasterEdge3D(r, p))
        remaining -= Int(bottom - top) + 1
        for row in Int(top)...Int(bottom) {
            let line = Double(row) + 0.5
            var left = 0.0, right = Double(Self.side)
            Self.clip(edges.0, line, &left, &right)
            Self.clip(edges.1, line, &left, &right)
            Self.clip(edges.2, line, &left, &right)
            guard left < right else { continue }
            let start = Int(left.rounded(.up)), end = Int(right.rounded(.up))
            remaining -= end - start
            guard remaining >= 0 else { return }
            let initial = Double(first.z) + down * (line - p.y) + across * (Double(start) + 0.5 - p.x)
            Self.write(&depth, row * Self.side + start, end - start, initial, across, slopeBias)
        }
    }

    @inline(__always)
    private static func clip(_ edge: RasterEdge3D, _ line: Double, _ left: inout Double, _ right: inout Double) {
        let at = edge.start + edge.slope * line
        switch edge.side {
        case .left: left = max(left, at - 0.5)
        case .right: right = min(right, at - 0.5)
        case .open: if at <= 0 { right = 0 }
        case .closed: if at < 0 { right = 0 }
        }
    }

    @inline(__always)
    private static func write(_ depth: inout [Float], _ base: Int, _ count: Int, _ first: Double, _ step: Double, _ bias: Double) {
        for i in 0..<count {
            let z = first + Double(i) * step
            if z >= 0 {
                let value = Float(z + bias)
                if value < depth[base + i] { depth[base + i] = value }
            }
        }
    }

    func visibility(_ world: F3, _ normal: F3) -> Float {
        guard remaining >= 0 else { return 1 }
        let p = project(world + normal * offset), side = Float(Self.side)
        guard p.x > 0, p.x < side, p.y > 0, p.y < side, p.z < 1 else { return 1 }
        let reference = p.z - bias, isShaded: Bool
        switch Self.evenly(depth, p.x - 1.25, p.y - 1.25, reference) {
        case true?: return 1
        case false?: isShaded = true
        case nil: isShaded = false
        }
        let fade = min(1, min(min(p.x, side - p.x), min(p.y, side - p.y)) * (24 / side))
        return 1 + ((isShaded ? 0 : Self.filtered(depth, p.x, p.y, reference)) - 1) * fade
    }

    @inline(__always)
    static func evenly(_ depth: [Float], _ x: Float, _ y: Float, _ z: Float) -> Bool? {
        guard x >= 0, y >= 0 else { return nil }
        let column = Int(x), row = Int(y)
        guard column + 3 < side, row + 3 < side else { return nil }
        let start = row &* side &+ column
        guard start >= 0, start &+ 3 &* side &+ 3 < depth.count else { return nil }
        @inline(__always)
        func nearer(_ line: Int) -> SIMDMask<SIMD4<Int32>> {
            let first = start &+ line &* side
            return SIMD4(repeating: z) .< SIMD4(depth[first], depth[first &+ 1], depth[first &+ 2], depth[first &+ 3])
        }
        let a = nearer(0), b = nearer(1), c = nearer(2), d = nearer(3)
        if a[0] {
            let all = a .& b .& c .& d
            return all[0] && all[1] && all[2] && all[3] ? true : nil
        }
        let any = a .| b .| c .| d
        return any[0] || any[1] || any[2] || any[3] ? nil : false
    }

    static func filtered(_ depth: [Float], _ x: Float, _ y: Float, _ z: Float) -> Float {
        let left = x - 1.25, right = x + 0.25, top = y - 1.25, bottom = y + 0.25
        let upper = compare(depth, left, top, z) + compare(depth, right, top, z)
        let lower = compare(depth, left, bottom, z) + compare(depth, right, bottom, z)
        return (upper + lower) * 0.25
    }

    @inline(__always)
    private static func compare(_ depth: [Float], _ x: Float, _ y: Float, _ z: Float) -> Float {
        let left = x.rounded(.down), top = y.rounded(.down)
        let i = Int(left), j = Int(top)
        let x0 = max(0, min(i, side - 1)), x1 = max(0, min(i + 1, side - 1))
        let y0 = max(0, min(j, side - 1)) * side, y1 = max(0, min(j + 1, side - 1)) * side
        let a: Float = z < depth[y0 + x0] ? 1 : 0, b: Float = z < depth[y0 + x1] ? 1 : 0
        let c: Float = z < depth[y1 + x0] ? 1 : 0, d: Float = z < depth[y1 + x1] ? 1 : 0
        let upper = a + (b - a) * (x - left), lower = c + (d - c) * (x - left)
        return upper + (lower - upper) * (y - top)
    }
}
