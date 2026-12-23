import Foundation
import LoomSIMD

struct P3Proxy {
    var verts: P3Rows<V3>?
    private let vertexCount: Int32
    let radius: Float
    private let p0: V3
    private let p1: V3
    private let p2: V3

    var count: Int { Int(vertexCount) }

    init(point: V3, radius: Float) {
        verts = nil; vertexCount = 1; p0 = point; p1 = point; p2 = point; self.radius = radius
    }

    init(segment a: V3, _ b: V3, radius: Float) {
        verts = nil; vertexCount = 2; p0 = a; p1 = b; p2 = b; self.radius = radius
    }

    init(triangle a: V3, _ b: V3, _ c: V3) {
        verts = nil
        vertexCount = 3
        p0 = a
        p1 = b
        p2 = c
        radius = 0
    }

    init(box halfExtents: V3) {
        verts = nil
        vertexCount = 8
        p0 = halfExtents
        p1 = .zero
        p2 = .zero
        radius = 0
    }

    init(verts: P3Rows<V3>, count: Int, radius: Float) {
        self.verts = verts
        vertexCount = Int32(count)
        self.radius = radius
        p0 = .zero
        p1 = .zero
        p2 = .zero
    }

    @inline(__always) func vertex(_ i: Int) -> V3 {
        if let v = verts { return v[i] }
        if vertexCount == 8 {
            return V3(i & 4 == 0 ? -p0.x : p0.x, i & 2 == 0 ? -p0.y : p0.y, i & 1 == 0 ? -p0.z : p0.z)
        }
        switch i {
        case 0: return p0
        case 2: return p2
        default: return p1
        }
    }

    @inline(__always) func support(_ d: V3) -> Int {
        if let v = verts {
            var best = 0
            var bestValue = dot3(v[0], d)
            for i in 1..<count {
                let s = dot3(v[i], d)
                if s > bestValue { best = i; bestValue = s }
            }
            return best
        }
        if vertexCount == 8 {
            var best = 0
            var bestValue = dot3(vertex(0), d)
            for i in 1..<8 {
                let s = dot3(vertex(i), d)
                if s > bestValue { best = i; bestValue = s }
            }
            return best
        }
        guard vertexCount > 1 else { return 0 }
        let first = dot3(p0, d), second = dot3(p1, d)
        let best = second > first ? 1 : 0
        if vertexCount == 3 && dot3(p2, d) > (best == 0 ? first : second) { return 2 }
        return best
    }
}

struct P3SimplexVertex {
    var wA: V3
    var wB: V3
    var w: V3
    var a: Float
    var iA: Int32
    var iB: Int32
}

struct P3DistanceOutput {
    var pointA: V3
    var pointB: V3
    var normal: V3
    var distance: Float
    var overlap: Bool
    var iterations: Int
}

struct P3SimplexSupports {
    let a: SIMD4<Int32>
    let b: SIMD4<Int32>

    @inline(__always) func contains(_ iA: Int, _ iB: Int) -> Bool { any((a .== Int32(iA)) .& (b .== Int32(iB))) }
}

struct P3Simplex {
    var v0 = P3SimplexVertex(wA: .zero, wB: .zero, w: .zero, a: 1, iA: 0, iB: 0)
    var v1 = P3SimplexVertex(wA: .zero, wB: .zero, w: .zero, a: 0, iA: 0, iB: 0)
    var v2 = P3SimplexVertex(wA: .zero, wB: .zero, w: .zero, a: 0, iA: 0, iB: 0)
    var v3 = P3SimplexVertex(wA: .zero, wB: .zero, w: .zero, a: 0, iA: 0, iB: 0)
    var count = 0

    @inline(__always) func get(_ i: Int) -> P3SimplexVertex {
        switch i {
        case 0: return v0
        case 1: return v1
        case 2: return v2
        default: return v3
        }
    }

    @inline(__always) mutating func set(_ i: Int, _ v: P3SimplexVertex) {
        switch i {
        case 0: v0 = v
        case 1: v1 = v
        case 2: v2 = v
        default: v3 = v
        }
    }

    @inline(__always) var supports: P3SimplexSupports {
        P3SimplexSupports(a: SIMD4(v0.iA, count > 1 ? v1.iA : -1, count > 2 ? v2.iA : -1, count > 3 ? v3.iA : -1), b: SIMD4(v0.iB, v1.iB, v2.iB, v3.iB))
    }

    @inline(__always) var closest: V3 {
        var p = V3.zero + v0.a * v0.w
        if count > 1 { p += v1.a * v1.w }
        if count > 2 { p += v2.a * v2.w }
        if count > 3 { p += v3.a * v3.w }
        return p
    }

    var witness: (V3, V3) {
        var a = V3.zero, b = V3.zero
        for i in 0..<count { let v = get(i); a += v.a * v.wA; b += v.a * v.wB }
        return (a, b)
    }

    mutating func solve2() {
        let a = v0.w, b = v1.w
        let e = b - a
        let t = -dot3(a, e)
        if t <= 0 { v0.a = 1; count = 1; return }
        let ee = dot3(e, e)
        if t >= ee { v0 = v1; v0.a = 1; count = 1; return }
        let s = t / ee
        v0.a = 1 - s
        v1.a = s
    }

    mutating func solve3() {
        let a = v0.w, b = v1.w, c = v2.w
        let ab = b - a, ac = c - a, ap = -a
        let d1 = dot3(ab, ap), d2 = dot3(ac, ap)
        if d1 <= 0 && d2 <= 0 { v0.a = 1; count = 1; return }
        let bp = -b
        let d3 = dot3(ab, bp), d4 = dot3(ac, bp)
        if d3 >= 0 && d4 <= d3 { v0 = v1; v0.a = 1; count = 1; return }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 {
            let s = d1 / (d1 - d3)
            v0.a = 1 - s; v1.a = s; count = 2; return
        }
        let cp = -c
        let d5 = dot3(ab, cp), d6 = dot3(ac, cp)
        if d6 >= 0 && d5 <= d6 { v0 = v2; v0.a = 1; count = 1; return }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 {
            let s = d2 / (d2 - d6)
            v1 = v2; v0.a = 1 - s; v1.a = s; count = 2; return
        }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
            let s = (d4 - d3) / ((d4 - d3) + (d5 - d6))
            v0 = v1; v1 = v2; v0.a = 1 - s; v1.a = s; count = 2; return
        }
        let denom = 1 / (va + vb + vc)
        let s = vb * denom, t = vc * denom
        v0.a = 1 - s - t; v1.a = s; v2.a = t
    }

    mutating func solve4() -> Bool {
        let a = v0.w, b = v1.w, c = v2.w, d = v3.w
        @inline(__always) func outside(_ p: V3, _ q: V3, _ r: V3, _ s: V3) -> Bool {
            let n = cross3(q - p, r - p)
            let sp = dot3(-p, n), sd = dot3(s - p, n)
            return sp * sd < 0
        }
        let volume = dot3(d - a, cross3(b - a, c - a))
        let scale = max(lenSq3(b - a), max(lenSq3(c - a), lenSq3(d - a)))
        let flat = volume * volume <= 1e-10 * scale * scale * scale
        let oABC = flat || outside(a, b, c, d), oACD = flat || outside(a, c, d, b), oADB = flat || outside(a, d, b, c), oBDC = flat || outside(b, d, c, a)
        if !oABC && !oACD && !oADB && !oBDC { return true }
        var best = P3Simplex()
        var bestDist = Float.infinity
        let me = self
        @inline(__always) func tryFace(_ i: Int, _ j: Int, _ k: Int) {
            var s = P3Simplex()
            s.v0 = me.get(i); s.v1 = me.get(j); s.v2 = me.get(k); s.count = 3
            s.solve3()
            let p = s.closest
            let dd = dot3(p, p)
            if dd < bestDist { bestDist = dd; best = s }
        }
        if oABC { tryFace(0, 1, 2) }
        if oACD { tryFace(0, 2, 3) }
        if oADB { tryFace(0, 3, 1) }
        if oBDC { tryFace(1, 3, 2) }
        self = best
        return false
    }
}

func p3Distance(_ A: P3Proxy, _ B: P3Proxy, _ xfB: P3Transform, maxIterations: Int = 24) -> P3DistanceOutput {
    var s = P3Simplex()
    let bv0 = xfB.apply(B.vertex(0))
    s.v0 = P3SimplexVertex(wA: A.vertex(0), wB: bv0, w: bv0 - A.vertex(0), a: 1, iA: 0, iB: 0)
    s.count = 1
    var iter = 0
    var overlap = false
    while iter < maxIterations {
        let supports = s.supports
        switch s.count {
        case 2: s.solve2()
        case 3: s.solve3()
        case 4: overlap = s.solve4()
        default: break
        }
        if overlap { break }
        let v = s.closest
        let vv = dot3(v, v)
        if vv < 1e-12 { overlap = true; break }
        let d = -v
        let iA = A.support(-d)
        let wA = A.vertex(iA)
        let iB = B.support(invRotate(xfB.q, d))
        let wB = xfB.apply(B.vertex(iB))
        iter += 1
        if supports.contains(iA, iB) { break }
        let w = wB - wA
        if vv - dot3(v, w) <= 1e-6 * vv { break }
        s.set(s.count, P3SimplexVertex(wA: wA, wB: wB, w: w, a: 0, iA: Int32(iA), iB: Int32(iB)))
        s.count += 1
    }
    var (pA, pB) = s.witness
    if overlap {
        return P3DistanceOutput(pointA: pA, pointB: pB, normal: V3(0, 1, 0), distance: -(A.radius + B.radius), overlap: true, iterations: iter)
    }
    let delta = pB - pA
    let dist = len3(delta)
    let n = dist > 1e-9 ? delta / dist : V3(0, 1, 0)
    pA += A.radius * n
    pB -= B.radius * n
    return P3DistanceOutput(pointA: pA, pointB: pB, normal: n, distance: dist - A.radius - B.radius, overlap: false, iterations: iter)
}

@inline(__always) func closestSegmentSegment(_ p1: V3, _ q1: V3, _ p2: V3, _ q2: V3) -> (Float, Float) {
    let d1 = q1 - p1, d2 = q2 - p2, r = p1 - p2
    let a = dot3(d1, d1), e = dot3(d2, d2), f = dot3(d2, r)
    if a <= 1e-12 && e <= 1e-12 { return (0, 0) }
    if a <= 1e-12 { return (0, simd_clamp(f / e, 0, 1)) }
    let c = dot3(d1, r)
    if e <= 1e-12 { return (simd_clamp(-c / a, 0, 1), 0) }
    let b = dot3(d1, d2)
    let denom = a * e - b * b
    var s: Float = denom > 1e-12 ? simd_clamp((b * f - c * e) / denom, 0, 1) : 0
    var t = (b * s + f) / e
    if t < 0 {
        t = 0
        s = simd_clamp(-c / a, 0, 1)
    } else if t > 1 {
        t = 1
        s = simd_clamp((b - c) / a, 0, 1)
    }
    return (s, t)
}

@inline(__always) func closestOnSegment(_ p: V3, _ a: V3, _ b: V3) -> V3 {
    let e = b - a
    let ee = dot3(e, e)
    if ee < 1e-12 { return a }
    return a + simd_clamp(dot3(p - a, e) / ee, 0, 1) * e
}
