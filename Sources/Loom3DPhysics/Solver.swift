import LoomWorkers
import Foundation
import LoomSIMD

typealias FW = SIMD4<Float>
typealias IW = SIMD4<Int32>
let p3Lanes = 4
let p3ColorCount = 24
let p3DynamicColorCount = 20
let p3OverflowColor = p3ColorCount
let p3Uncolored: UInt8 = 0xFF
let p3PointClasses = 4

struct P3PointW {
    var crAx = FW(), crAy = FW(), crAz = FW()
    var crBx = FW(), crBy = FW(), crBz = FW()
    var icrAx = FW(), icrAy = FW(), icrAz = FW()
    var icrBx = FW(), icrBy = FW(), icrBz = FW()
    var base = FW(), nImp = FW(), nMass = FW(), relV = FW(), maxN = FW()
}

struct P3BundleFlags {
    static let restitution: UInt32 = 1
}

struct P3Bundle {
    var a = IW(), b = IW()
    var contact = IW(repeating: -1)
    var writeA: UInt32 = 0
    var writeB: UInt32 = 0
    var flags: UInt32 = 0
    var point: Int32 = 0
    var pointCount: Int32 = 0
    var nx = FW(), ny = FW(), nz = FW()
    var t1x = FW(), t1y = FW(), t1z = FW()
    var t2x = FW(), t2y = FW(), t2z = FW()
    var friction = FW(), restitution = FW()
    var mA = FW(), mB = FW()
    var biasRate = FW(), massScale = FW(), impulseScale = FW()
    var c1Ax = FW(), c1Ay = FW(), c1Az = FW(), c1Bx = FW(), c1By = FW(), c1Bz = FW()
    var c2Ax = FW(), c2Ay = FW(), c2Az = FW(), c2Bx = FW(), c2By = FW(), c2Bz = FW()
    var ic1Ax = FW(), ic1Ay = FW(), ic1Az = FW(), ic1Bx = FW(), ic1By = FW(), ic1Bz = FW()
    var ic2Ax = FW(), ic2Ay = FW(), ic2Az = FW(), ic2Bx = FW(), ic2By = FW(), ic2Bz = FW()
    var t1Mass = FW(), t2Mass = FW(), t1Imp = FW(), t2Imp = FW()
    var inAx = FW(), inAy = FW(), inAz = FW(), inBx = FW(), inBy = FW(), inBz = FW()
    var twistMass = FW(), twistImp = FW(), twistR = FW()
}

@inline(__always) func transpose(_ r0: FW, _ r1: FW, _ r2: FW, _ r3: FW) -> (FW, FW, FW, FW) {
    let t0 = FW(lowHalf: r0.lowHalf, highHalf: r1.lowHalf)
    let t1 = FW(lowHalf: r2.lowHalf, highHalf: r3.lowHalf)
    let t2 = FW(lowHalf: r0.highHalf, highHalf: r1.highHalf)
    let t3 = FW(lowHalf: r2.highHalf, highHalf: r3.highHalf)
    return (FW(lowHalf: t0.evenHalf, highHalf: t1.evenHalf), FW(lowHalf: t0.oddHalf, highHalf: t1.oddHalf),
            FW(lowHalf: t2.evenHalf, highHalf: t3.evenHalf), FW(lowHalf: t2.oddHalf, highHalf: t3.oddHalf))
}

struct P3VelW {
    var vx: FW, vy: FW, vz: FW, flags: FW
    var wx: FW, wy: FW, wz: FW, pad: FW
}

struct P3RotW {
    var dpx: FW, dpy: FW, dpz: FW
    var tx: FW, ty: FW, tz: FW
}

@inline(__always) func gatherVelocities(_ st: P3Buffer<P3BodyState>, _ i: IW) -> P3VelW {
    let (vx, vy, vz, f) = transpose(st[i[0]].v4, st[i[1]].v4, st[i[2]].v4, st[i[3]].v4)
    let (wx, wy, wz, p) = transpose(st[i[0]].w4, st[i[1]].w4, st[i[2]].w4, st[i[3]].w4)
    return P3VelW(vx: vx, vy: vy, vz: vz, flags: f, wx: wx, wy: wy, wz: wz, pad: p)
}

@inline(__always) func gatherDeltas(_ st: P3Buffer<P3BodyState>, _ i: IW) -> P3RotW {
    let (dpx, dpy, dpz, _) = transpose(st[i[0]].dp4, st[i[1]].dp4, st[i[2]].dp4, st[i[3]].dp4)
    let (qx, qy, qz, _) = transpose(st[i[0]].dq, st[i[1]].dq, st[i[2]].dq, st[i[3]].dq)
    let two = FW(repeating: 2)
    return P3RotW(dpx: dpx, dpy: dpy, dpz: dpz, tx: two * qx, ty: two * qy, tz: two * qz)
}

@inline(__always) func scatterVelocities(_ st: P3Buffer<P3BodyState>, _ i: IW, _ mask: UInt32, _ v: P3VelW) {
    let (r0, r1, r2, r3) = transpose(v.vx, v.vy, v.vz, v.flags)
    let (s0, s1, s2, s3) = transpose(v.wx, v.wy, v.wz, v.pad)
    if mask & 1 != 0 { st[i[0]].v4 = r0; st[i[0]].w4 = s0 }
    if mask & 2 != 0 { st[i[1]].v4 = r1; st[i[1]].w4 = s1 }
    if mask & 4 != 0 { st[i[2]].v4 = r2; st[i[2]].w4 = s2 }
    if mask & 8 != 0 { st[i[3]].v4 = r3; st[i[3]].w4 = s3 }
}

@inline(__always) func vmax(_ a: FW, _ b: FW) -> FW { simd_max(a, b) }
@inline(__always) func vmin(_ a: FW, _ b: FW) -> FW { simd_min(a, b) }
@inline(__always) func vstep(_ edge: FW, _ x: FW) -> FW { simd_step(edge, x) }
@inline(__always) func mad(_ a: FW, _ b: FW, _ c: FW) -> FW { c.addingProduct(a, b) }
@inline(__always) func nmad(_ a: FW, _ b: FW, _ c: FW) -> FW { c.addingProduct(-a, b) }
@inline(__always) func dot3w(_ ax: FW, _ ay: FW, _ az: FW, _ bx: FW, _ by: FW, _ bz: FW) -> FW { mad(ax, bx, mad(ay, by, az * bz)) }

@inline(__always) func applyLinear(_ A: inout P3VelW, _ B: inout P3VelW, _ mA: FW, _ mB: FW, _ px: FW, _ py: FW, _ pz: FW) {
    A.vx = nmad(mA, px, A.vx); A.vy = nmad(mA, py, A.vy); A.vz = nmad(mA, pz, A.vz)
    B.vx = mad(mB, px, B.vx); B.vy = mad(mB, py, B.vy); B.vz = mad(mB, pz, B.vz)
}

struct P3ContactKernels {
    let st: P3Buffer<P3BodyState>
    let bundles: P3Buffer<P3Bundle>
    let points: P3Buffer<P3PointW>

    @inline(__always) func warmStart(_ k: Int) {
        let c = bundles[k]
        var A = gatherVelocities(st, c.a)
        var B = gatherVelocities(st, c.b)
        let nx = c.nx, ny = c.ny, nz = c.nz
        let mA = c.mA, mB = c.mB
        let first = Int(c.point)
        var total = FW()
        for i in 0..<Int(c.pointCount) {
            let p = points[first + i]
            let imp = p.nImp
            total += imp
            A.wx = nmad(imp, p.icrAx, A.wx); A.wy = nmad(imp, p.icrAy, A.wy); A.wz = nmad(imp, p.icrAz, A.wz)
            B.wx = mad(imp, p.icrBx, B.wx); B.wy = mad(imp, p.icrBy, B.wy); B.wz = mad(imp, p.icrBz, B.wz)
        }
        let i1 = c.t1Imp, i2 = c.t2Imp
        let px = mad(total, nx, mad(i1, c.t1x, i2 * c.t2x))
        let py = mad(total, ny, mad(i1, c.t1y, i2 * c.t2y))
        let pz = mad(total, nz, mad(i1, c.t1z, i2 * c.t2z))
        applyLinear(&A, &B, mA, mB, px, py, pz)
        let tw = c.twistImp
        A.wx = nmad(i1, c.ic1Ax, nmad(i2, c.ic2Ax, nmad(tw, c.inAx, A.wx)))
        A.wy = nmad(i1, c.ic1Ay, nmad(i2, c.ic2Ay, nmad(tw, c.inAy, A.wy)))
        A.wz = nmad(i1, c.ic1Az, nmad(i2, c.ic2Az, nmad(tw, c.inAz, A.wz)))
        B.wx = mad(i1, c.ic1Bx, mad(i2, c.ic2Bx, mad(tw, c.inBx, B.wx)))
        B.wy = mad(i1, c.ic1By, mad(i2, c.ic2By, mad(tw, c.inBy, B.wy)))
        B.wz = mad(i1, c.ic1Bz, mad(i2, c.ic2Bz, mad(tw, c.inBz, B.wz)))
        scatterVelocities(st, c.a, c.writeA, A)
        scatterVelocities(st, c.b, c.writeB, B)
    }

    @inline(__always) func solve(_ k: Int, invH: Float, maxBias: Float, useBias: Bool) {
        solve(&bundles[k], invH: invH, maxBias: maxBias, useBias: useBias)
    }

    @inline(__always) private func solve(_ c: inout P3Bundle, invH: Float, maxBias: Float, useBias: Bool) {
        var A = gatherVelocities(st, c.a)
        var B = gatherVelocities(st, c.b)
        let nx = c.nx, ny = c.ny, nz = c.nz
        let mA = c.mA, mB = c.mB
        let zero = FW()
        let one = FW(repeating: 1)
        var dpn = zero
        var dA = P3RotW(dpx: zero, dpy: zero, dpz: zero, tx: zero, ty: zero, tz: zero), dB = dA
        if useBias {
            dA = gatherDeltas(st, c.a)
            dB = gatherDeltas(st, c.b)
            dpn = dot3w(dB.dpx - dA.dpx, dB.dpy - dA.dpy, dB.dpz - dA.dpz, nx, ny, nz)
        }
        let biasRate = c.biasRate, massScale = c.massScale, impulseScale = c.impulseScale
        let negMaxBias = FW(repeating: -maxBias)
        let invHW = FW(repeating: invH)
        let first = Int(c.point)
        var total = zero
        for i in 0..<Int(c.pointCount) {
            let p = points[first + i]
            var bias = zero, ms = one, isc = zero
            if useBias {
                let s = dpn + dot3w(dB.tx, dB.ty, dB.tz, p.crBx, p.crBy, p.crBz) - dot3w(dA.tx, dA.ty, dA.tz, p.crAx, p.crAy, p.crAz) + p.base
                let soft = vstep(s, zero)
                let hard = one - soft
                bias = soft * vmax(biasRate * s, negMaxBias) + hard * (s * invHW)
                ms = mad(soft, massScale, hard)
                isc = soft * impulseScale
            }
            let vn = dot3w(B.vx - A.vx, B.vy - A.vy, B.vz - A.vz, nx, ny, nz)
                + dot3w(B.wx, B.wy, B.wz, p.crBx, p.crBy, p.crBz)
                - dot3w(A.wx, A.wy, A.wz, p.crAx, p.crAy, p.crAz)
            let old = p.nImp
            let impulse = nmad(p.nMass * ms, vn + bias, -(isc * old))
            let newImpulse = vmax(old + impulse, zero)
            let applied = newImpulse - old
            points[first + i].nImp = newImpulse
            points[first + i].maxN = vmax(p.maxN, applied)
            total += newImpulse
            applyLinear(&A, &B, mA, mB, applied * nx, applied * ny, applied * nz)
            A.wx = nmad(applied, p.icrAx, A.wx); A.wy = nmad(applied, p.icrAy, A.wy); A.wz = nmad(applied, p.icrAz, A.wz)
            B.wx = mad(applied, p.icrBx, B.wx); B.wy = mad(applied, p.icrBy, B.wy); B.wz = mad(applied, p.icrBz, B.wz)
        }
        let maxF = c.friction * total
        let dvx = B.vx - A.vx, dvy = B.vy - A.vy, dvz = B.vz - A.vz
        let v1 = dot3w(dvx, dvy, dvz, c.t1x, c.t1y, c.t1z)
            + dot3w(B.wx, B.wy, B.wz, c.c1Bx, c.c1By, c.c1Bz)
            - dot3w(A.wx, A.wy, A.wz, c.c1Ax, c.c1Ay, c.c1Az)
        let v2 = dot3w(dvx, dvy, dvz, c.t2x, c.t2y, c.t2z)
            + dot3w(B.wx, B.wy, B.wz, c.c2Bx, c.c2By, c.c2Bz)
            - dot3w(A.wx, A.wy, A.wz, c.c2Ax, c.c2Ay, c.c2Az)
        let o1 = c.t1Imp, o2 = c.t2Imp
        var n1 = nmad(c.t1Mass, v1, o1)
        var n2 = nmad(c.t2Mass, v2, o2)
        let mag2 = mad(n1, n1, n2 * n2)
        let limit2 = maxF * maxF
        let over = vstep(limit2, mag2)
        let scale = over * (maxF * (one / (mag2 + FW(repeating: 1e-30))).squareRoot()) + (one - over)
        n1 *= scale
        n2 *= scale
        c.t1Imp = n1
        c.t2Imp = n2
        let a1 = n1 - o1, a2 = n2 - o2
        applyLinear(&A, &B, mA, mB, mad(a1, c.t1x, a2 * c.t2x), mad(a1, c.t1y, a2 * c.t2y), mad(a1, c.t1z, a2 * c.t2z))
        A.wx = nmad(a1, c.ic1Ax, nmad(a2, c.ic2Ax, A.wx))
        A.wy = nmad(a1, c.ic1Ay, nmad(a2, c.ic2Ay, A.wy))
        A.wz = nmad(a1, c.ic1Az, nmad(a2, c.ic2Az, A.wz))
        B.wx = mad(a1, c.ic1Bx, mad(a2, c.ic2Bx, B.wx))
        B.wy = mad(a1, c.ic1By, mad(a2, c.ic2By, B.wy))
        B.wz = mad(a1, c.ic1Bz, mad(a2, c.ic2Bz, B.wz))
        let vt = dot3w(B.wx - A.wx, B.wy - A.wy, B.wz - A.wz, nx, ny, nz)
        let maxT = maxF * c.twistR
        let ot = c.twistImp
        let nt = vmin(vmax(nmad(c.twistMass, vt, ot), -maxT), maxT)
        c.twistImp = nt
        let at = nt - ot
        A.wx = nmad(at, c.inAx, A.wx); A.wy = nmad(at, c.inAy, A.wy); A.wz = nmad(at, c.inAz, A.wz)
        B.wx = mad(at, c.inBx, B.wx); B.wy = mad(at, c.inBy, B.wy); B.wz = mad(at, c.inBz, B.wz)
        scatterVelocities(st, c.a, c.writeA, A)
        scatterVelocities(st, c.b, c.writeB, B)
    }

    @inline(__always) func restitution(_ k: Int, threshold: Float) {
        let c = bundles[k]
        guard c.flags & P3BundleFlags.restitution != 0 else { return }
        var A = gatherVelocities(st, c.a)
        var B = gatherVelocities(st, c.b)
        let nx = c.nx, ny = c.ny, nz = c.nz
        let mA = c.mA, mB = c.mB
        let e = c.restitution
        let zero = FW()
        let one = FW(repeating: 1)
        let hasE = one - vstep(e, zero)
        let negThreshold = FW(repeating: -threshold)
        let first = Int(c.point)
        for i in 0..<Int(c.pointCount) {
            let p = points[first + i]
            let active = hasE * vstep(p.relV, negThreshold) * (one - vstep(p.maxN, zero))
            let vn = dot3w(B.vx - A.vx, B.vy - A.vy, B.vz - A.vz, nx, ny, nz)
                + dot3w(B.wx, B.wy, B.wz, p.crBx, p.crBy, p.crBz)
                - dot3w(A.wx, A.wy, A.wz, p.crAx, p.crAy, p.crAz)
            let impulse = -p.nMass * mad(e, p.relV, vn)
            let old = p.nImp
            let candidate = vmax(old + impulse, zero)
            let newImpulse = active * candidate + (one - active) * old
            let applied = newImpulse - old
            points[first + i].nImp = newImpulse
            points[first + i].maxN = vmax(p.maxN, applied)
            applyLinear(&A, &B, mA, mB, applied * nx, applied * ny, applied * nz)
            A.wx = nmad(applied, p.icrAx, A.wx); A.wy = nmad(applied, p.icrAy, A.wy); A.wz = nmad(applied, p.icrAz, A.wz)
            B.wx = mad(applied, p.icrBx, B.wx); B.wy = mad(applied, p.icrBy, B.wy); B.wz = mad(applied, p.icrBz, B.wz)
        }
        scatterVelocities(st, c.a, c.writeA, A)
        scatterVelocities(st, c.b, c.writeB, B)
    }
}

extension P3World {
    func colorContacts() {
        var bits: [UInt32] = []
        swap(&bits, &colorBits)
        defer { swap(&bits, &colorBits) }
        if contacts.count > 0 {
            if bits.count < sims.count { bits = Array(repeating: 0, count: sims.count) }
            else { for i in 0..<sims.count { bits[i] = 0 } }
        }
        let classes = (p3ColorCount + 1) * p3PointClasses
        colorCounts.removeAll()
        colorCounts.resize(classes, 0)
        let cs = contacts
        let contactCount = contacts.count
        let st = states
        let counts = colorCounts
        for i in 0..<contactCount {
            cs[i].color = p3Uncolored
            guard cs[i].flags & (P3ContactFlags.touching | P3ContactFlags.sensor) == P3ContactFlags.touching else { continue }
            let a = Int(cs[i].bodyA), b = Int(cs[i].bodyB)
            let fa = st[a].flags, fb = st[b].flags
            guard (fa | fb) & P3BodyFlags.awake != 0 else { continue }
            let dynA = fa & P3BodyFlags.dynamic != 0, dynB = fb & P3BodyFlags.dynamic != 0
            var color = p3OverflowColor
            if dynA && dynB {
                let available = ~(bits[a] | bits[b]) & ((1 << p3DynamicColorCount) - 1)
                if available != 0 {
                    color = available.trailingZeroBitCount
                    let mask: UInt32 = 1 << color
                    bits[a] |= mask
                    bits[b] |= mask
                }
            } else if dynA || dynB {
                let body = dynA ? a : b
                let available = ~bits[body] & ((1 << p3ColorCount) - 2)
                if available != 0 {
                    color = available.trailingZeroBitCount
                    bits[body] |= 1 << color
                }
            }
            let cls = Int(cs[i].manifold.count) - 1
            counts[color * p3PointClasses + cls] += 1
            cs[i].color = UInt8(color * p3PointClasses + cls)
        }
        colorStart.removeAll()
        colorStart.resize(classes + 1, 0)
        let starts = colorStart
        var total = 0
        var pointTotal = 0
        bundleMeta.removeAll()
        for key in 0..<classes {
            starts[key] = Int32(total)
            let n = Int(counts[key])
            let b = key / p3PointClasses == p3OverflowColor ? n : (n + p3Lanes - 1) / p3Lanes
            let perBundle = key % p3PointClasses + 1
            for _ in 0..<b {
                bundleMeta.append(Int32(pointTotal << 3 | perBundle))
                pointTotal += perBundle
            }
            total += b
        }
        starts[classes] = Int32(total)
        slots.removeAll()
        slots.resize(total * p3Lanes, -1)
        let fill = counts
        for k in 0..<classes { fill[k] = 0 }
        let sl = slots
        for i in 0..<contactCount {
            let key = Int(cs[i].color)
            guard key != Int(p3Uncolored) else { continue }
            let n = Int(fill[key])
            fill[key] += 1
            let index = key / p3PointClasses == p3OverflowColor ? (Int(starts[key]) + n) * p3Lanes : Int(starts[key]) * p3Lanes + n
            sl[index] = Int32(i)
        }
        bundles.resize(total, P3Bundle())
        bundlePoints.resize(pointTotal, P3PointW())
    }

    @inline(__always) func preparePoint(_ row: inout P3PointW, _ j: Int, _ mp: P3ManifoldPoint, _ n: V3, _ mA: Float, _ mB: Float, _ IA: M3, _ IB: M3, _ relV: Float) {
        let rA = mp.anchorA, rB = mp.anchorB
        let crA = cross3(rA, n), crB = cross3(rB, n)
        let icrA = IA * crA, icrB = IB * crB
        row.crAx[j] = crA.x; row.crAy[j] = crA.y; row.crAz[j] = crA.z
        row.crBx[j] = crB.x; row.crBy[j] = crB.y; row.crBz[j] = crB.z
        row.icrAx[j] = icrA.x; row.icrAy[j] = icrA.y; row.icrAz[j] = icrA.z
        row.icrBx[j] = icrB.x; row.icrBy[j] = icrB.y; row.icrBz[j] = icrB.z
        row.base[j] = mp.separation
        row.nImp[j] = mp.normalImpulse
        let kN = mA + mB + dot3(crA, icrA) + dot3(crB, icrB)
        row.nMass[j] = kN > 0 ? 1 / kN : 0
        row.relV[j] = relV
    }

    @inline(__always) func prepareLane(_ bundle: inout P3Bundle, _ j: Int, _ c: P3Contact, _ stateA: P3BodyState, _ stateB: P3BodyState, mA: Float, mB: Float, IA: M3, IB: M3, soft: P3Softness, staticSoft: P3Softness, points pointBase: P3Buffer<P3PointW>, point: Int) {
        bundle.mA[j] = mA
        bundle.mB[j] = mB
        let s = (mA == 0 || mB == 0) ? staticSoft : soft
        bundle.biasRate[j] = s.biasRate
        bundle.massScale[j] = s.massScale
        bundle.impulseScale[j] = s.impulseScale
        let man = c.manifold
        let n = man.normal
        bundle.nx[j] = n.x
        bundle.ny[j] = n.y
        bundle.nz[j] = n.z
        bundle.friction[j] = c.friction
        let e = c.restitution
        if e > 0 {
            bundle.restitution[j] = e
        }
        let vA = stateA.v, wA = stateA.w, vB = stateB.v, wB = stateB.w
        var centerA = V3.zero, centerB = V3.zero
        let pc = Int(man.count)
        for i in 0..<pc {
            let mp = man.point(i)
            centerA += mp.anchorA
            centerB += mp.anchorB
            let rA = mp.anchorA, rB = mp.anchorB
            preparePoint(&pointBase[point + i], j, mp, n, mA, mB, IA, IB, e > 0 ? dot3(n, vB + cross3(wB, rB) - vA - cross3(wA, rA)) : 0)
        }
        let inv = 1 / Float(max(pc, 1))
        centerA *= inv
        centerB *= inv
        var t1 = man.frictionImpulse - dot3(man.frictionImpulse, n) * n
        let fl = len3(t1)
        var i1: Float = 0
        if fl > 1e-9 {
            t1 /= fl
            i1 = fl
        } else {
            let rel = vB + cross3(wB, centerB) - vA - cross3(wA, centerA)
            let tv = rel - dot3(rel, n) * n
            let tl = len3(tv)
            t1 = tl > 1e-6 ? tv / tl : anyPerpendicular(n)
        }
        let t2 = cross3(n, t1)
        bundle.t1x[j] = t1.x; bundle.t1y[j] = t1.y; bundle.t1z[j] = t1.z
        bundle.t2x[j] = t2.x; bundle.t2y[j] = t2.y; bundle.t2z[j] = t2.z
        let c1A = cross3(centerA, t1), c1B = cross3(centerB, t1), c2A = cross3(centerA, t2), c2B = cross3(centerB, t2)
        let ic1A = IA * c1A, ic1B = IB * c1B, ic2A = IA * c2A, ic2B = IB * c2B
        bundle.c1Ax[j] = c1A.x; bundle.c1Ay[j] = c1A.y; bundle.c1Az[j] = c1A.z
        bundle.c1Bx[j] = c1B.x; bundle.c1By[j] = c1B.y; bundle.c1Bz[j] = c1B.z
        bundle.c2Ax[j] = c2A.x; bundle.c2Ay[j] = c2A.y; bundle.c2Az[j] = c2A.z
        bundle.c2Bx[j] = c2B.x; bundle.c2By[j] = c2B.y; bundle.c2Bz[j] = c2B.z
        bundle.ic1Ax[j] = ic1A.x; bundle.ic1Ay[j] = ic1A.y; bundle.ic1Az[j] = ic1A.z
        bundle.ic1Bx[j] = ic1B.x; bundle.ic1By[j] = ic1B.y; bundle.ic1Bz[j] = ic1B.z
        bundle.ic2Ax[j] = ic2A.x; bundle.ic2Ay[j] = ic2A.y; bundle.ic2Az[j] = ic2A.z
        bundle.ic2Bx[j] = ic2B.x; bundle.ic2By[j] = ic2B.y; bundle.ic2Bz[j] = ic2B.z
        let k1 = mA + mB + dot3(c1A, ic1A) + dot3(c1B, ic1B)
        let k2 = mA + mB + dot3(c2A, ic2A) + dot3(c2B, ic2B)
        bundle.t1Mass[j] = k1 > 0 ? 1 / k1 : 0
        bundle.t2Mass[j] = k2 > 0 ? 1 / k2 : 0
        bundle.t1Imp[j] = i1
        let inA = IA * n, inB = IB * n
        bundle.inAx[j] = inA.x; bundle.inAy[j] = inA.y; bundle.inAz[j] = inA.z
        bundle.inBx[j] = inB.x; bundle.inBy[j] = inB.y; bundle.inBz[j] = inB.z
        let kt = dot3(n, inA) + dot3(n, inB)
        bundle.twistMass[j] = kt > 0 ? 1 / kt : 0
        bundle.twistImp[j] = man.twistImpulse
        var radius: Float = 0
        for i in 0..<pc { radius += len3(man.point(i).anchorA - centerA) }
        bundle.twistR[j] = pc > 1 ? radius * inv : 0
    }

    func prepareBundles(_ range: Range<Int>, soft: P3Softness, staticSoft: P3Softness) {
        let st = states
        let sm = sims
        let sl = slots
        let cs = contacts
        let out = bundles
        let meta = bundleMeta
        let pointBase = bundlePoints
        for k in range {
            let base = k * p3Lanes
            let m = Int(meta[k])
            let count = m & 7
            let point = m >> 3
            out[k] = P3Bundle()
            out[k].point = Int32(point)
            out[k].pointCount = Int32(count)
            for i in 0..<count { pointBase[point + i] = P3PointW() }
            var flags: UInt32 = 0
            var writeA: UInt32 = 0, writeB: UInt32 = 0
            let first = cs[Int(sl[base])]
            for j in 0..<p3Lanes {
                let ci = sl[base + j]
                guard ci >= 0 else {
                    out[k].a[j] = first.bodyA
                    out[k].b[j] = first.bodyB
                    continue
                }
                let c = cs[Int(ci)]
                let ia = c.bodyA, ib = c.bodyB
                let a = Int(ia), b = Int(ib)
                out[k].a[j] = ia
                out[k].b[j] = ib
                out[k].contact[j] = ci
                let dynA = st[a].flags & P3BodyFlags.dynamic != 0, dynB = st[b].flags & P3BodyFlags.dynamic != 0
                if dynA { writeA |= 1 << UInt32(j) }
                if dynB { writeB |= 1 << UInt32(j) }
                prepareLane(&out[k], j, c, st[a], st[b], mA: dynA ? sm[a].invMass : 0, mB: dynB ? sm[b].invMass : 0, IA: dynA ? sm[a].invInertiaWorld : M3(0), IB: dynB ? sm[b].invInertiaWorld : M3(0), soft: soft, staticSoft: staticSoft, points: pointBase, point: point)
                if c.restitution > 0 { flags |= P3BundleFlags.restitution }
            }
            out[k].writeA = writeA
            out[k].writeB = writeB
            out[k].flags = flags
        }
    }

    func storeBundles(_ range: Range<Int>) {
        let cs = contacts
        let bs = bundles
        let ps = bundlePoints
        for k in range {
            let b = bs[k]
            let point = Int(b.point)
            for lane in 0..<p3Lanes {
                let ci = Int(b.contact[lane])
                if ci < 0 { continue }
                let count = Int(cs[ci].manifold.count)
                for i in 0..<count {
                    var mp = cs[ci].manifold.point(i)
                    mp.normalImpulse = ps[point + i].nImp[lane]
                    mp.maxNormalImpulse = ps[point + i].maxN[lane]
                    cs[ci].manifold.setPoint(i, mp)
                }
                let t1 = V3(b.t1x[lane], b.t1y[lane], b.t1z[lane])
                let t2 = V3(b.t2x[lane], b.t2y[lane], b.t2z[lane])
                cs[ci].manifold.frictionImpulse = b.t1Imp[lane] * t1 + b.t2Imp[lane] * t2
                cs[ci].manifold.twistImpulse = b.twistImp[lane]
            }
        }
    }

    func solve(_ dt: Float, _ substeps: Int) {
        let h = dt / Float(substeps)
        let invH = 1 / h
        let contactHertz = min(def.contactHertz, 0.25 * Float(substeps) / dt)
        let soft = P3Softness(hertz: contactHertz, zeta: def.contactDampingRatio, h: h)
        let staticSoft = P3Softness(hertz: 2 * contactHertz, zeta: def.contactDampingRatio, h: h)
        let jointSoft = P3Softness(hertz: def.jointHertz, zeta: def.jointDampingRatio, h: h)

        let st = states
        let sm = sims
        let g = def.gravity
        var steps: [VelocityStep] = []
        swap(&steps, &velocitySteps)
        steps.removeAll(keepingCapacity: true)
        steps.reserveCapacity(awake.count)
        for k in 0..<awake.count {
            let i = Int(awake[k])
            sm[i].c0 = sm[i].c
            sm[i].q0 = sm[i].q
            st[i].dp = .zero
            st[i].dq = SIMD4(0, 0, 0, 1)
            if sm[i].type == .dynamic {
                sm[i].invInertiaWorld = worldInertia(sm[i].q, sm[i].invInertiaLocal)
            }
            let s = sm[i]
            let dv = h * s.invMass * (s.mass * s.gravityScale * g + s.force)
            let dw = h * (s.invInertiaWorld * s.torque)
            steps.append(VelocityStep(linear: SIMD4(dv, 1 / (1 + h * s.linearDamping)),
                                      angular: SIMD4(dw, 1 / (1 + h * s.angularDamping))))
        }

        prepareJoints(dt: dt, h: h, soft: jointSoft)
        colorContacts()
        let bundleCount = bundles.count
        let awakeCount = awake.count
        let workers = bundleCount >= def.parallelSolveBundles ? max(1, min(def.workers, p3Workers.maxWorkers)) : 1
        let kernels = P3ContactKernels(st: states, bundles: bundles, points: bundlePoints)
        let awakeList = awake
        let maxAngular = 0.25 * Float.pi * invH
        let maxLinear = def.maxLinearSpeed
        let maxBias = def.contactPushMaxVelocity
        let threshold = def.restitutionThreshold
        let starts = colorStart
        let overflowStart = Int(starts[p3OverflowColor * p3PointClasses]), overflowEnd = Int(starts[(p3OverflowColor + 1) * p3PointClasses])
        p3Workers.run(workers: workers) { worker, sync in
            var r = StageRunner(sync: sync, worker: worker, workers: workers)
            @inline(__always) func colors(_ serialFirst: () -> Void, _ body: (Int) -> Void) {
                if workers == 1 {
                    serialFirst()
                    for k in overflowStart..<overflowEnd { body(k) }
                    for k in 0..<overflowStart { body(k) }
                    return
                }
                r.serial {
                    serialFirst()
                    for k in overflowStart..<overflowEnd { body(k) }
                }
                for c in 0..<p3ColorCount {
                    let lo = Int(starts[c * p3PointClasses]), hi = Int(starts[(c + 1) * p3PointClasses])
                    guard hi > lo else { continue }
                    r.parallel(hi - lo, block: max(4, (hi - lo) / (workers * 4))) { a, b in
                        for k in (lo + a)..<(lo + b) { body(k) }
                    }
                }
            }
            r.parallel(bundleCount, block: 16) { lo, hi in
                self.prepareBundles(lo..<hi, soft: soft, staticSoft: staticSoft)
            }
            for _ in 0..<substeps {
                r.parallel(awakeCount, block: 256) { lo, hi in
                    for k in lo..<hi {
                        let i = Int(awakeList[k])
                        guard st[i].flags & P3BodyFlags.dynamic != 0 else { continue }
                        let step = steps[k]
                        var v = st[i].v * step.linear.w + V3(step.linear.x, step.linear.y, step.linear.z)
                        var w = st[i].w * step.angular.w + V3(step.angular.x, step.angular.y, step.angular.z)
                        let ww = lenSq3(w)
                        if ww > maxAngular * maxAngular { w *= maxAngular / ww.squareRoot() }
                        let vv = lenSq3(v)
                        if vv > maxLinear * maxLinear { v *= maxLinear / vv.squareRoot() }
                        st[i].v = v
                        st[i].w = w
                    }
                }
                colors({ self.warmStartJoints() }) { kernels.warmStart($0) }
                colors({ self.solveJoints(h: h, useBias: true) }) { kernels.solve($0, invH: invH, maxBias: maxBias, useBias: true) }
                r.parallel(awakeCount, block: 256) { lo, hi in
                    for k in lo..<hi {
                        let i = Int(awakeList[k])
                        let w = st[i].w
                        if lenSq3(w) > 0 { st[i].dqQuat = integrateQuat(st[i].dqQuat, w, h) }
                        st[i].dp4 += h * st[i].v4 * SIMD4(1, 1, 1, 0)
                    }
                }
                colors({ self.solveJoints(h: h, useBias: false) }) { kernels.solve($0, invH: invH, maxBias: maxBias, useBias: false) }
            }
            colors({}) { kernels.restitution($0, threshold: threshold) }
            r.parallel(bundleCount, block: 32) { lo, hi in
                self.storeBundles(lo..<hi)
            }
        }
        velocitySteps = steps
        storeJointImpulses()
    }
}
