import Foundation
import LoomSIMD

struct P3ManifoldPoint {
    var anchorA: V3 = .zero
    var anchorB: V3 = .zero
    var separation: Float = 0
    var normalImpulse: Float = 0
    var maxNormalImpulse: Float = 0
    var id: UInt32 = 0
}

struct P3Manifold {
    var normal: V3 = .zero
    var frictionImpulse: V3 = .zero
    var p0 = P3ManifoldPoint()
    var p1 = P3ManifoldPoint()
    var p2 = P3ManifoldPoint()
    var p3 = P3ManifoldPoint()
    var twistImpulse: Float = 0
    var count: Int32 = 0

    @inline(__always) func point(_ i: Int) -> P3ManifoldPoint {
        switch i {
        case 0: return p0
        case 1: return p1
        case 2: return p2
        default: return p3
        }
    }

    @inline(__always) mutating func setPoint(_ i: Int, _ p: P3ManifoldPoint) {
        switch i {
        case 0: p0 = p
        case 1: p1 = p
        case 2: p2 = p
        default: p3 = p
        }
    }
}

struct P3Rows<Element> {
    let values: ContiguousArray<Element>
    let start: Int

    @inline(__always) init(_ values: ContiguousArray<Element>, from start: Int32 = 0) {
        self.values = values
        self.start = Int(start)
    }

    @inline(__always) subscript(_ index: Int) -> Element { values[start + index] }
}

struct P3GeometryRows {
    let verts: ContiguousArray<V3>
    let planes: ContiguousArray<SIMD4<Float>>
    let faces: ContiguousArray<P3Face>
    let faceVerts: ContiguousArray<Int32>
    let edges: ContiguousArray<P3Edge>

    @inline(__always) func view(_ d: P3PolyData) -> P3PolyView {
        P3PolyView(verts: P3Rows(verts, from: d.vStart), planes: P3Rows(planes, from: d.planeStart),
                   faces: P3Rows(faces, from: d.faceStart), faceVerts: P3Rows(faceVerts),
                   edges: P3Rows(edges, from: d.eStart), vCount: Int(d.vCount), fCount: Int(d.fCount), eCount: Int(d.eCount), flat: d.flat, centroid: d.centroid)
    }

}

struct P3ContactRows {
    let contacts: P3Buffer<P3Contact>
    let shapes: P3Buffer<P3ShapeData>
    let sims: P3Buffer<P3BodySim>
    let polys: P3Buffer<P3PolyData>
    let geometry: P3GeometryRows
}

struct P3PolyView {
    var verts: P3Rows<V3>
    var planes: P3Rows<SIMD4<Float>>
    var faces: P3Rows<P3Face>
    var faceVerts: P3Rows<Int32>
    var edges: P3Rows<P3Edge>
    var vCount: Int
    var fCount: Int
    var eCount: Int
    var flat: Bool
    var centroid: V3
}

struct P3SatCache {
    var feature: UInt32 = 0
    var q = SIMD4<Float>()
    var p = V3.zero
}

struct P3ClipVertex {
    var p: V3
    var key: UInt32
    var sep: Float = 0
}

struct P3Scratch {
    var verts = ContiguousArray<V3>(repeating: .zero, count: p3MaxPolyVertices)
    var planes = ContiguousArray<SIMD4<Float>>(repeating: .zero, count: p3MaxPolyFaces)
    var clipA = ContiguousArray<P3ClipVertex>(repeating: P3ClipVertex(p: .zero, key: 0), count: 4 * p3MaxPolyVertices)
    var clipB = ContiguousArray<P3ClipVertex>(repeating: P3ClipVertex(p: .zero, key: 0), count: 4 * p3MaxPolyVertices)
    var terrainPoints = ContiguousArray<P3ClipVertex>(repeating: P3ClipVertex(p: .zero, key: 0), count: 32)
    var gaussCross = ContiguousArray<V3>(repeating: .zero, count: 4 * p3MaxPolyVertices)
    var gaussProjection = ContiguousArray<Float>(repeating: 0, count: p3MaxPolyFaces)
}

struct P3LocalPoint {
    var p: V3
    var separation: Float
    var id: UInt32
}

struct P3LocalManifold {
    var normal = V3.zero
    var p0 = P3LocalPoint(p: .zero, separation: 0, id: 0)
    var p1 = P3LocalPoint(p: .zero, separation: 0, id: 0)
    var p2 = P3LocalPoint(p: .zero, separation: 0, id: 0)
    var p3 = P3LocalPoint(p: .zero, separation: 0, id: 0)
    var count = 0

    @inline(__always) mutating func add(_ p: V3, _ s: Float, _ id: UInt32) {
        let x = P3LocalPoint(p: p, separation: s, id: id)
        switch count {
        case 0: p0 = x
        case 1: p1 = x
        case 2: p2 = x
        case 3: p3 = x
        default: return
        }
        count += 1
    }

    @inline(__always) func point(_ i: Int) -> P3LocalPoint {
        switch i {
        case 0: return p0
        case 1: return p1
        case 2: return p2
        default: return p3
        }
    }
}

enum P3Collide {
    static func spheres(_ rA: Float, _ cB: V3, _ rB: Float) -> P3LocalManifold {
        var m = P3LocalManifold()
        let d = len3(cB)
        let sep = d - rA - rB
        guard sep <= p3SpeculativeDistance else { return m }
        let n = d > 1e-9 ? cB / d : V3(0, 1, 0)
        m.normal = n
        let pA = n * rA, pB = cB - n * rB
        m.add((pA + pB) * 0.5, sep, 0)
        return m
    }

    static func sphereSegment(_ rA: Float, _ s0: V3, _ s1: V3, _ rB: Float) -> P3LocalManifold {
        let q = closestOnSegment(.zero, s0, s1)
        return spheres(rA, q, rB)
    }

    static func segments(_ a0: V3, _ a1: V3, _ rA: Float, _ b0: V3, _ b1: V3, _ rB: Float) -> P3LocalManifold {
        var m = P3LocalManifold()
        let dA = a1 - a0, dB = b1 - b0
        let lA = len3(dA), lB = len3(dB)
        let (s, t) = closestSegmentSegment(a0, a1, b0, b1)
        let pa = a0 + s * dA, pb = b0 + t * dB
        let delta = pb - pa
        let d = len3(delta)
        let sep = d - rA - rB
        guard sep <= p3SpeculativeDistance else { return m }
        m.normal = d > 1e-9 ? delta / d : anyPerpendicular(lA > 1e-6 ? dA / lA : V3(1, 0, 0))
        if lA > 1e-6 && lB > 1e-6 {
            let uA = dA / lA, uB = dB / lB
            if abs(dot3(uA, uB)) > 0.995 {
                let ref = uA
                var t0 = dot3(b0 - a0, ref), t1 = dot3(b1 - a0, ref)
                if t0 > t1 { swap(&t0, &t1) }
                let lo = max(0, t0), hi = min(lA, t1)
                if hi - lo > 1e-3 {
                    for k in 0..<2 {
                        let t = k == 0 ? lo : hi
                        let pa = a0 + ref * t
                        let pb = closestOnLine(pa, b0, uB)
                        let delta = pb - pa
                        if len3(delta) - rA - rB > p3SpeculativeDistance { break }
                        let qa = pa + m.normal * rA, qb = pb - m.normal * rB
                        m.add((qa + qb) * 0.5, dot3(delta, m.normal) - rA - rB, UInt32(k))
                    }
                    if m.count == 2 { return m }
                    m.count = 0
                }
            }
        }
        let n = m.normal
        m.add((pa + n * rA + pb - n * rB) * 0.5, sep, 0)
        return m
    }

    @inline(__always) static func closestOnLine(_ p: V3, _ a: V3, _ u: V3) -> V3 { a + dot3(p - a, u) * u }

    @inline(__always) static func spherePoly(_ rA: Float, _ proxy: P3Proxy, _ xf: P3Transform, _ faceCount: Int, plane: (Int) -> SIMD4<Float>) -> P3LocalManifold {
        var m = P3LocalManifold()
        let out = p3Distance(P3Proxy(point: .zero, radius: rA), proxy, xf)
        if !out.overlap && out.distance > 1e-5 - rA {
            guard out.distance <= p3SpeculativeDistance else { return m }
            m.normal = out.normal
            m.add((out.pointA + out.pointB) * 0.5, out.distance, 0)
            return m
        }
        let c = xf.invApply(.zero)
        var best = -Float.infinity, bestFace = 0
        for f in 0..<faceCount {
            let p = plane(f)
            let s = p.x * c.x + p.y * c.y + p.z * c.z - p.w
            if s > best { best = s; bestFace = f }
        }
        let pl = plane(bestFace)
        let nB = rotate(xf.q, V3(pl.x, pl.y, pl.z))
        m.normal = -nB
        let sep = best - rA
        let onB = -nB * best
        m.add((onB - nB * rA) * 0.5, sep, UInt32(bestFace))
        return m
    }

    @inline(__always) private static func transform(_ B: P3PolyView, _ xf: P3Transform, _ bv: inout ContiguousArray<V3>, _ bp: inout ContiguousArray<SIMD4<Float>>) {
        for i in 0..<B.vCount { bv[i] = xf.apply(B.verts[i]) }
        for f in 0..<B.fCount {
            let p = B.planes[f]
            let n = rotate(xf.q, V3(p.x, p.y, p.z))
            bp[f] = SIMD4(n.x, n.y, n.z, p.w + dot3(n, xf.p))
        }
    }

    @inline(__always) static func transformPlane(_ p: SIMD4<Float>, _ xf: P3Transform) -> SIMD4<Float> {
        let n = rotate(xf.q, V3(p.x, p.y, p.z))
        return SIMD4(n.x, n.y, n.z, p.w + dot3(n, xf.p))
    }

    @inline(__always) static func segmentPoly(_ s0: V3, _ s1: V3, _ rA: Float, _ B: P3PolyView, _ xf: P3Transform, _ scratch: inout P3Scratch, terrain: Bool = false) -> P3LocalManifold {
        var m = P3LocalManifold()
        if !terrain { transform(B, xf, &scratch.verts, &scratch.planes) }
        let bv = P3Rows(scratch.verts), bp = P3Rows(scratch.planes)
        let proxy = terrain ? P3Proxy(triangle: bv[0], bv[1], bv[2]) : P3Proxy(verts: bv, count: B.vCount, radius: 0)
        let out = p3Distance(P3Proxy(segment: s0, s1, radius: 0), proxy, P3Transform())
        var useFace = -1
        if !out.overlap && out.distance > 1e-5 {
            let sep = out.distance - rA
            guard sep <= p3SpeculativeDistance else { return m }
            let normal = out.normal
            var bestDot: Float = 0.98
            for f in 0..<B.fCount {
                let p = bp[f]
                let d = -(p.x * normal.x + p.y * normal.y + p.z * normal.z)
                if d > bestDot { bestDot = d; useFace = f }
            }
            if useFace < 0 {
                m.normal = normal
                m.add(out.pointA + normal * rA + (out.pointB - out.pointA - normal * rA) * 0.5, sep, 0)
                return m
            }
        } else {
            var bestSep = -Float.infinity
            for f in 0..<B.fCount {
                let p = bp[f]
                let n = V3(p.x, p.y, p.z)
                let s = min(dot3(n, s0), dot3(n, s1)) - p.w
                if s > bestSep { bestSep = s; useFace = f }
            }
            let seg = s1 - s0
            var edgeAxis = V3.zero
            var edgeSep = -Float.infinity
            var edgeIndex = -1
            for e in 0..<B.eCount {
                let ed = B.edges[e]
                let a = bv[Int(ed.v1)], b = bv[Int(ed.v2)]
                var axis = cross3(seg, b - a)
                let l = len3(axis)
                if l < 1e-6 { continue }
                axis /= l
                if dot3(axis, a - (s0 + s1) * 0.5) < 0 { axis = -axis }
                var minB = Float.infinity
                for i in 0..<B.vCount { minB = min(minB, dot3(axis, bv[i])) }
                let s = minB - max(dot3(axis, s0), dot3(axis, s1))
                if s > edgeSep { edgeSep = s; edgeAxis = axis; edgeIndex = e }
            }
            if edgeIndex >= 0 && edgeSep > bestSep + 0.1 * p3LinearSlop {
                let ed = B.edges[edgeIndex]
                let a = bv[Int(ed.v1)], b = bv[Int(ed.v2)]
                let (s, t) = closestSegmentSegment(s0, s1, a, b)
                let pa = s0 + s * seg, pb = a + t * (b - a)
                let sep = edgeSep - rA
                guard sep <= p3SpeculativeDistance else { return m }
                m.normal = edgeAxis
                m.add((pa + edgeAxis * rA + pb) * 0.5, sep, 0x100 | UInt32(edgeIndex))
                return m
            }
            guard bestSep - rA <= p3SpeculativeDistance else { return m }
        }
        guard useFace >= 0 else { return m }
        return clipSegmentToFace(s0, s1, rA, B, bv, bp[useFace], useFace)
    }

    @inline(never) private static func clipSegmentToFace(_ s0: V3, _ s1: V3, _ rA: Float, _ B: P3PolyView, _ bv: P3Rows<V3>, _ plane: SIMD4<Float>, _ useFace: Int) -> P3LocalManifold {
        var m = P3LocalManifold()
        let fn = V3(plane.x, plane.y, plane.z)
        let face = B.faces[useFace]
        var t0: Float = 0, t1: Float = 1
        let seg = s1 - s0
        var clipped = false
        for k in 0..<Int(face.count) {
            let a = bv[Int(B.faceVerts[Int(face.first) + k])]
            let b = bv[Int(B.faceVerts[Int(face.first) + (k + 1) % Int(face.count)])]
            let side = cross3(b - a, fn)
            let l = len3(side)
            if l < 1e-9 { continue }
            let sn = side / l
            let d0 = dot3(sn, s0 - a), dd = dot3(sn, seg)
            if abs(dd) < 1e-9 {
                if d0 > 0 { clipped = true; break }
                continue
            }
            let t = -d0 / dd
            if dd > 0 { t1 = min(t1, t) } else { t0 = max(t0, t) }
            if t0 > t1 { clipped = true; break }
        }
        if clipped {
            let pa = dot3(s0, fn) < dot3(s1, fn) ? s0 : s1
            let sep = dot3(pa, fn) - plane.w - rA
            guard sep <= p3SpeculativeDistance else { return m }
            m.normal = -fn
            m.add(pa - fn * (rA + sep * 0.5), sep, 0x200)
            return m
        }
        m.normal = -fn
        for k in 0..<2 {
            let t = k == 0 ? t0 : t1
            let p = s0 + t * seg
            let dist = dot3(p, fn) - plane.w
            let sep = dist - rA
            if sep > p3SpeculativeDistance { continue }
            m.add(p - fn * (rA + sep * 0.5), sep, UInt32(k) | (UInt32(useFace) << 4))
        }
        if m.count == 0 { return m }
        if m.count == 2 && abs(t1 - t0) < 1e-4 { m.count = 1 }
        return m
    }

    @inline(__always) static func faceSeparation(_ plane: SIMD4<Float>, _ verts: P3Rows<V3>, _ count: Int) -> Float {
        let n = V3(plane.x, plane.y, plane.z)
        var mn = Float.infinity
        for i in 0..<count { mn = min(mn, dot3(n, verts[i])) }
        return mn - plane.w
    }

    static func supportingEdge(_ edges: P3Rows<P3Edge>, _ count: Int, _ verts: P3Rows<V3>, _ direction: V3) -> Int {
        var best = -Float.infinity, edge = 0
        for i in 0..<count {
            let e = edges[i]
            let s = dot3(direction, verts[Int(e.v1)] + verts[Int(e.v2)])
            if s > best { best = s; edge = i }
        }
        return edge
    }

    @inline(__always) static func edgeContact(_ A: P3PolyView, _ bv: P3Rows<V3>, _ B: P3PolyView, _ axisEdgeA: Int, _ axisEdgeB: Int, _ axis: V3, _ sep: Float, _ m: inout P3LocalManifold) -> Bool {
        let gauss = !A.flat && !B.flat
        let edgeA = gauss ? axisEdgeA : supportingEdge(A.edges, A.eCount, A.verts, axis)
        let edgeB = gauss ? axisEdgeB : supportingEdge(B.edges, B.eCount, bv, -axis)
        let ea = A.edges[edgeA], eb = B.edges[edgeB]
        let pa = A.verts[Int(ea.v1)], qa = A.verts[Int(ea.v2)]
        let pb = bv[Int(eb.v1)], qb = bv[Int(eb.v2)]
        let (s, t) = closestSegmentSegment(pa, qa, pb, qb)
        let x = pa + s * (qa - pa), y = pb + t * (qb - pb)
        m.normal = axis
        m.add((x + y) * 0.5, sep, 0x8000_0000 | UInt32(edgeA) << 12 | UInt32(edgeB))
        let edgesMeet = lenSq3(y - x - sep * axis) < p3LinearSlop * p3LinearSlop
        return gauss || edgesMeet
    }

    @inline(__always) static func edgeSeparation(_ A: P3PolyView, _ bv: P3Rows<V3>, _ B: P3PolyView, _ i: Int, _ j: Int, _ cB: V3) -> (Float, V3) {
        let ea = A.edges[i], eb = B.edges[j]
        let pa = A.verts[Int(ea.v1)], pb = bv[Int(eb.v1)]
        var axis = cross3(A.verts[Int(ea.v2)] - pa, bv[Int(eb.v2)] - pb)
        let l = len3(axis)
        if l < 1e-9 { return (-Float.infinity, V3(0, 1, 0)) }
        axis /= l
        if !A.flat && !B.flat {
            if dot3(axis, pa - A.centroid) < 0 { axis = -axis }
            return (dot3(axis, pb - pa), axis)
        }
        var maxA = -Float.infinity, minA = Float.infinity, maxB = -Float.infinity, minB = Float.infinity
        for k in 0..<A.vCount { let x = dot3(axis, A.verts[k]); maxA = max(maxA, x); minA = min(minA, x) }
        for k in 0..<B.vCount { let x = dot3(axis, bv[k]); maxB = max(maxB, x); minB = min(minB, x) }
        let s = minB - maxA, sn = minA - maxB
        if sn > s || (sn == s && dot3(axis, cB - A.centroid) < 0) { return (sn, -axis) }
        return (s, axis)
    }

    static func polys(_ a: P3PolyData, _ b: P3PolyData, _ rows: P3GeometryRows, _ xf: P3Transform, _ scratch: inout P3Scratch, _ cache: inout P3SatCache, terrain: Bool = false) -> P3LocalManifold {
        var m = P3LocalManifold()
        if !terrain { transform(rows.view(b), xf, &scratch.verts, &scratch.planes) }
        let bv = P3Rows(scratch.verts), bp = P3Rows(scratch.planes)
        let av = P3Rows(rows.verts, from: a.vStart), ap = P3Rows(rows.planes, from: a.planeStart)
        let cached = cache
        if cached.feature != 0 {
            let kind = cached.feature >> 28, i = Int((cached.feature >> 14) & 0x3FFF), j = Int(cached.feature & 0x3FFF)
            let still = abs(simd_dot(cached.q, xf.q.vector)) > 0.99996 && lenSq3(cached.p - xf.p) < 4e-4
            switch kind {
            case 1 where i < Int(a.fCount):
                let sep = faceSeparation(ap[i], bv, Int(b.vCount))
                if sep > p3SpeculativeDistance { return m }
                if still {
                    clipFaces(refVerts: av, refFaces: P3Rows(rows.faces, from: a.faceStart), refFaceVerts: P3Rows(rows.faceVerts), refPlane: ap[i], refFace: i,
                              incVerts: bv, incFaces: P3Rows(rows.faces, from: b.faceStart), incFaceVerts: P3Rows(rows.faceVerts), incPlanes: bp, incFCount: Int(b.fCount), flip: false, &scratch.clipA, &scratch.clipB, &m)
                    m.normal = V3(ap[i].x, ap[i].y, ap[i].z)
                    return m
                }
            case 2 where i < Int(b.fCount):
                let sep = faceSeparation(bp[i], av, Int(a.vCount))
                if sep > p3SpeculativeDistance { return m }
                if still {
                    clipFaces(refVerts: bv, refFaces: P3Rows(rows.faces, from: b.faceStart), refFaceVerts: P3Rows(rows.faceVerts), refPlane: bp[i], refFace: i,
                              incVerts: av, incFaces: P3Rows(rows.faces, from: a.faceStart), incFaceVerts: P3Rows(rows.faceVerts), incPlanes: ap, incFCount: Int(a.fCount), flip: true, &scratch.clipA, &scratch.clipB, &m)
                    m.normal = -V3(bp[i].x, bp[i].y, bp[i].z)
                    return m
                }
            case 3 where i < Int(a.eCount) && j < Int(b.eCount):
                let (sep, axis) = edgeSeparation(rows.view(a), bv, rows.view(b), i, j, xf.apply(b.centroid))
                if sep > p3SpeculativeDistance { return m }
                if still {
                    var contact = P3LocalManifold()
                    if edgeContact(rows.view(a), bv, rows.view(b), i, j, axis, sep, &contact) { return contact }
                }
            default:
                break
            }
        }
        cache.q = xf.q.vector
        cache.p = xf.p
        var faceASep = -Float.infinity, faceA = 0
        if terrain {
            let v0 = bv[0], v1 = bv[1], v2 = bv[2]
            for f in 0..<Int(a.fCount) {
                let plane = ap[f], n = V3(plane.x, plane.y, plane.z)
                let s = min(min(dot3(n, v0), dot3(n, v1)), dot3(n, v2)) - plane.w
                if s > p3SpeculativeDistance { return m }
                if s > faceASep { faceASep = s; faceA = f }
            }
        } else {
            for f in 0..<Int(a.fCount) {
                let s = faceSeparation(ap[f], bv, Int(b.vCount))
                if s > faceASep { faceASep = s; faceA = f }
            }
            if faceASep > p3SpeculativeDistance {
                cache.feature = 1 << 28 | UInt32(faceA) << 14
                return m
            }
        }
        var faceBSep = -Float.infinity, faceB = 0
        var near = V3.zero, far = V3.zero
        if terrain {
            let plane = bp[0], n = V3(plane.x, plane.y, plane.z)
            near = av[0]
            far = near
            var lo = dot3(n, near), hi = lo
            for k in 1..<Int(a.vCount) {
                let v = av[k], h = dot3(n, v)
                if h < lo { lo = h; near = v }
                if h > hi { hi = h; far = v }
            }
            faceBSep = lo - plane.w
            let back = -hi - bp[1].w
            if back > faceBSep { faceBSep = back; faceB = 1; swap(&near, &far) }
        } else {
            for f in 0..<Int(b.fCount) {
                let s = faceSeparation(bp[f], av, Int(a.vCount))
                if s > faceBSep { faceBSep = s; faceB = f }
            }
        }
        if faceBSep > p3SpeculativeDistance {
            cache.feature = 2 << 28 | UInt32(faceB) << 14
            return m
        }
        var edgeSep = -Float.infinity
        var edgeAxis = V3.zero
        var edgeA = -1, edgeB = -1
        let cA = a.centroid
        let cB = xf.apply(b.centroid)
        let gauss = !a.flat && !b.flat
        if terrain {
            if !triangleContainsContact(near, far, bv[0], bv[1], bv[2], bp[faceB], faceBSep) {
                let result = triangleEdges(rows, bv[0], bv[1], bv[2], cB, a, max(faceASep, faceBSep))
                edgeSep = result.sep
                edgeAxis = result.axis
                edgeA = result.i
                edgeB = result.j
                if edgeSep > p3SpeculativeDistance {
                    cache.feature = 3 << 28 | UInt32(edgeA) << 14 | UInt32(edgeB)
                    return m
                }
            }
        } else {
            if gauss {
                for j in 0..<Int(b.eCount) {
                    let edge = P3Rows(rows.edges, from: b.eStart)[j]
                    let p1 = bp[Int(edge.f1)], p2 = bp[Int(edge.f2)]
                    let c = -V3(p1.x, p1.y, p1.z), d = -V3(p2.x, p2.y, p2.z)
                    scratch.gaussCross[j] = cross3(d, c)
                }
            }
            for i in 0..<Int(a.eCount) {
                let ea = P3Rows(rows.edges, from: a.eStart)[i]
                let pa = av[Int(ea.v1)], qa = av[Int(ea.v2)]
                let da = qa - pa
                let na1 = ap[Int(ea.f1)], na2 = ap[Int(ea.f2)]
                let normalA = V3(na1.x, na1.y, na1.z), normalB = V3(na2.x, na2.y, na2.z)
                let bxa = cross3(normalB, normalA)
                if gauss {
                    for f in 0..<Int(b.fCount) {
                        let plane = bp[f]
                        scratch.gaussProjection[f] = dot3(-V3(plane.x, plane.y, plane.z), bxa)
                    }
                }
                for j in 0..<Int(b.eCount) {
                    let eb = P3Rows(rows.edges, from: b.eStart)[j]
                    if gauss {
                        let cba = scratch.gaussProjection[Int(eb.f1)], dba = scratch.gaussProjection[Int(eb.f2)]
                        guard cba * dba < 0 else { continue }
                        let normalCross = scratch.gaussCross[j]
                        let adc = dot3(normalA, normalCross), bdc = dot3(normalB, normalCross)
                        guard adc * bdc < 0 && cba * bdc > 0 else { continue }
                    }
                    let pb = bv[Int(eb.v1)], qb = bv[Int(eb.v2)]
                    let db = qb - pb
                    var axis = cross3(da, db)
                    let l = len3(axis)
                    if l < 1e-5 * len3(da) * len3(db) + 1e-9 { continue }
                    axis /= l
                    var s: Float
                    if gauss {
                        if dot3(axis, pa - cA) < 0 { axis = -axis }
                        s = dot3(axis, pb - pa)
                    } else {
                        var maxA = -Float.infinity, minA = Float.infinity, maxB = -Float.infinity, minB = Float.infinity
                        for k in 0..<Int(a.vCount) { let x = dot3(axis, av[k]); maxA = max(maxA, x); minA = min(minA, x) }
                        for k in 0..<Int(b.vCount) { let x = dot3(axis, bv[k]); maxB = max(maxB, x); minB = min(minB, x) }
                        s = minB - maxA
                        let sn = minA - maxB
                        if sn > s || (sn == s && dot3(axis, cB - cA) < 0) { s = sn; axis = -axis }
                    }
                    if s > edgeSep {
                        edgeSep = s; edgeAxis = axis; edgeA = i; edgeB = j
                        if s > p3SpeculativeDistance {
                            cache.feature = 3 << 28 | UInt32(i) << 14 | UInt32(j)
                            return m
                        }
                    }
                }
            }
        }
        let tol = 0.1 * p3LinearSlop
        let faceSep = max(faceASep, faceBSep)
        if edgeA >= 0 && edgeSep > faceSep + tol && edgeSep > 1.05 * faceSep + tol {
            cache.feature = 3 << 28 | UInt32(edgeA) << 14 | UInt32(edgeB)
            _ = edgeContact(rows.view(a), bv, rows.view(b), edgeA, edgeB, edgeAxis, edgeSep, &m)
            return m
        }
        if faceBSep > faceASep + tol && faceBSep > 1.02 * faceASep + tol {
            cache.feature = 2 << 28 | UInt32(faceB) << 14
            let plane = bp[faceB]
            clipFaces(refVerts: bv, refFaces: P3Rows(rows.faces, from: b.faceStart), refFaceVerts: P3Rows(rows.faceVerts), refPlane: plane, refFace: faceB,
                      incVerts: av, incFaces: P3Rows(rows.faces, from: a.faceStart), incFaceVerts: P3Rows(rows.faceVerts), incPlanes: ap, incFCount: Int(a.fCount), flip: true, &scratch.clipA, &scratch.clipB, &m)
            m.normal = -V3(plane.x, plane.y, plane.z)
        } else {
            cache.feature = 1 << 28 | UInt32(faceA) << 14
            let plane = ap[faceA]
            clipFaces(refVerts: av, refFaces: P3Rows(rows.faces, from: a.faceStart), refFaceVerts: P3Rows(rows.faceVerts), refPlane: plane, refFace: faceA,
                      incVerts: bv, incFaces: P3Rows(rows.faces, from: b.faceStart), incFaceVerts: P3Rows(rows.faceVerts), incPlanes: bp, incFCount: Int(b.fCount), flip: false, &scratch.clipA, &scratch.clipB, &m)
            m.normal = V3(plane.x, plane.y, plane.z)
        }
        return m
    }

    @inline(never) static func clipFaces(refVerts: P3Rows<V3>, refFaces: P3Rows<P3Face>, refFaceVerts: P3Rows<Int32>, refPlane: SIMD4<Float>, refFace: Int,
                          incVerts: P3Rows<V3>, incFaces: P3Rows<P3Face>, incFaceVerts: P3Rows<Int32>, incPlanes: P3Rows<SIMD4<Float>>, incFCount: Int,
                          flip: Bool, _ input: inout ContiguousArray<P3ClipVertex>, _ output: inout ContiguousArray<P3ClipVertex>, _ m: inout P3LocalManifold) {
        let rn = V3(refPlane.x, refPlane.y, refPlane.z)
        var inc = 0
        var minDot = Float.infinity
        for f in 0..<incFCount {
            let p = incPlanes[f]
            let d = p.x * rn.x + p.y * rn.y + p.z * rn.z
            if d < minDot { minDot = d; inc = f }
        }
        let iface = incFaces[inc]
        var n = Int(iface.count)
        for k in 0..<n {
            let vi = incFaceVerts[Int(iface.first) + k]
            input[k] = P3ClipVertex(p: incVerts[Int(vi)], key: UInt32(vi))
        }
        let rface = refFaces[refFace]
        let rc = Int(rface.count)
        for k in 0..<rc {
            let a = refVerts[Int(refFaceVerts[Int(rface.first) + k])]
            let b = refVerts[Int(refFaceVerts[Int(rface.first) + (k + 1) % rc])]
            let side = cross3(b - a, rn)
            let sl = len3(side)
            if sl < 1e-9 { continue }
            let sn = side / sl
            let sd = dot3(sn, a)
            var out = 0
            if UInt(bitPattern: n &- 1) >= UInt(2 * p3MaxPolyVertices) {
                if n == 0 { break }
                return
            }
            var prev = input[n - 1]
            var prevD = dot3(sn, prev.p) - sd
            for i in 0..<n {
                let cur = input[i]
                let curD = dot3(sn, cur.p) - sd
                if prevD <= 0 && curD <= 0 {
                    output[out] = cur; out += 1
                } else if prevD <= 0 && curD > 0 {
                    let t = prevD / (prevD - curD)
                    output[out] = P3ClipVertex(p: prev.p + t * (cur.p - prev.p), key: 0x40 | UInt32(k) << 7 | (prev.key & 0x7F) << 14); out += 1
                } else if prevD > 0 && curD <= 0 {
                    let t = prevD / (prevD - curD)
                    output[out] = P3ClipVertex(p: prev.p + t * (cur.p - prev.p), key: 0x80 | UInt32(k) << 7 | (cur.key & 0x7F) << 14); out += 1
                    output[out] = cur; out += 1
                }
                prev = cur
                prevD = curD
            }
            swap(&input, &output)
            n = out
        }
        let base: UInt32 = (flip ? 0x4000_0000 : 0) | UInt32(refFace & 0xFF) << 21
        if n <= 4 {
            for i in 0..<n {
                let vertex = input[i]
                let separation = dot3(rn, vertex.p) - refPlane.w
                if separation <= p3SpeculativeDistance {
                    m.add(vertex.p - rn * (0.5 * separation), separation, base | vertex.key)
                }
            }
            return
        }
        var kept = 0
        for i in 0..<n {
            let p = input[i].p
            let s = dot3(rn, p) - refPlane.w
            if s <= p3SpeculativeDistance {
                output[kept] = P3ClipVertex(p: p - rn * (0.5 * s), key: base | input[i].key, sep: s)
                kept += 1
            }
        }
        reduce(output, kept, rn, &m)
    }

    static func reduce(_ pts: ContiguousArray<P3ClipVertex>, _ n: Int, _ normal: V3, _ m: inout P3LocalManifold) {
        if n <= 4 {
            for i in 0..<n { m.add(pts[i].p, pts[i].sep, pts[i].key) }
            return
        }
        var i0 = 0
        for i in 1..<n where pts[i].sep < pts[i0].sep { i0 = i }
        let a = pts[i0].p
        var i1 = -1
        var best: Float = -1
        for i in 0..<n where i != i0 {
            let d = lenSq3(pts[i].p - a)
            if d > best { best = d; i1 = i }
        }
        guard i1 >= 0 else { return }
        let b = pts[i1].p
        var i2 = -1
        best = -1
        var orient: Float = 1
        for i in 0..<n where i != i0 && i != i1 {
            let area = dot3(cross3(b - a, pts[i].p - a), normal)
            if abs(area) > best { best = abs(area); i2 = i; orient = area >= 0 ? 1 : -1 }
        }
        m.add(pts[i0].p, pts[i0].sep, pts[i0].key)
        m.add(pts[i1].p, pts[i1].sep, pts[i1].key)
        guard i2 >= 0 else { return }
        let c = pts[i2].p
        m.add(c, pts[i2].sep, pts[i2].key)
        var i3 = -1
        best = 0
        for i in 0..<n where i != i0 && i != i1 && i != i2 {
            let p = pts[i].p
            let e1 = dot3(cross3(b - a, p - a), normal) * orient
            let e2 = dot3(cross3(c - b, p - b), normal) * orient
            let e3 = dot3(cross3(a - c, p - c), normal) * orient
            let worst = min(e1, min(e2, e3))
            if worst < best { best = worst; i3 = i }
        }
        if i3 >= 0 { m.add(pts[i3].p, pts[i3].sep, pts[i3].key) }
    }
}
