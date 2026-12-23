import Foundation
import LoomSIMD

public enum P3JointType: UInt8 {
    case ball = 0
    case hinge = 1
    case fixed = 2
    case slider = 3
    case distance = 4
    case wheel = 5
}

public struct P3JointDef {
    public var type: P3JointType
    public var bodyA: Int32
    public var bodyB: Int32
    public var worldAnchor: V3?
    public var worldAnchorB: V3?
    public var worldAxis: V3?
    public var localAnchorA = V3.zero
    public var localAnchorB = V3.zero
    public var localAxisA = V3(0, 1, 0)
    public var collideConnected = false
    public var enableLimit = false
    public var lower: Float = 0
    public var upper: Float = 0
    public var enableMotor = false
    public var motorSpeed: Float = 0
    public var maxMotorForce: Float = 0
    public var enableSpring = false
    public var hertz: Float = 0
    public var dampingRatio: Float = 0
    public var length: Float = -1
    public init(type: P3JointType, bodyA: Int32, bodyB: Int32) {
        self.type = type
        self.bodyA = bodyA
        self.bodyB = bodyB
    }
}

struct P3Joint {
    var type: P3JointType
    var alive: Bool
    var collideConnected: Bool
    var bodyA: Int32
    var bodyB: Int32
    var nextA: Int32 = -1
    var nextB: Int32 = -1
    var localA: V3
    var localB: V3
    var localAxisA: V3
    var localAxisB: V3
    var refQ: Quat
    var enableLimit: Bool
    var lower: Float
    var upper: Float
    var motorEnabled: Bool
    var motorSpeed: Float
    var maxMotorForce: Float
    var enableSpring: Bool
    var hertz: Float
    var dampingRatio: Float
    var length: Float
    var linImp = V3.zero
    var angImp = V3.zero
    var axialImp: Float = 0
    var lowerImp: Float = 0
    var upperImp: Float = 0
    var springImp: Float = 0
    var rA0 = V3.zero
    var rB0 = V3.zero
    var axisA0 = V3.zero
    var axisB0 = V3.zero
    var dCenter = V3.zero
    var qA0 = p3Identity
    var qB0 = p3Identity
    var mA: Float = 0
    var mB: Float = 0
    var IA = M3(0)
    var IB = M3(0)
    var springSoft = P3Softness.rigid
    var soft = P3Softness.rigid

    func allows(_ angle: Float) -> Bool {
        let tolerance: Float = 1e-4
        return !enableLimit || (lower - tolerance <= angle && angle <= upper + tolerance)
    }
}

struct P3JointFrame {
    var vA: V3
    var wA: V3
    var vB: V3
    var wB: V3
}

extension P3World {
    @discardableResult
    public func createJoint(_ d: P3JointDef) -> Int32 {
        guard isValid(d.bodyA), isValid(d.bodyB), d.bodyA != d.bodyB, jointCount < def.limits.maxJoints else { return rejectAdmission("Invalid joint definition, body reference or joint limit reached") }
        guard sims[d.bodyA].type == .dynamic || sims[d.bodyB].type == .dynamic else { return rejectAdmission("Invalid joint definition, body reference or joint limit reached") }
        let a = sims[d.bodyA], b = sims[d.bodyB]
        let xfA = a.transform, xfB = b.transform
        guard d.worldAnchor.map({ p3Valid($0) }) ?? true,
              d.worldAnchorB.map({ p3Valid($0) }) ?? true,
              d.worldAxis.map({ p3Valid($0) }) ?? true else { return rejectAdmission("Invalid joint definition, body reference or joint limit reached") }
        var localA = d.localAnchorA, localB = d.localAnchorB
        if let w = d.worldAnchor {
            localA = xfA.invApply(w)
            localB = xfB.invApply(d.worldAnchorB ?? w)
        } else if let wb = d.worldAnchorB {
            localB = xfB.invApply(wb)
        }
        guard p3Valid(localA), p3Valid(localB), p3Valid(d.localAxisA) else { return rejectAdmission("Invalid joint definition, body reference or joint limit reached") }
        var axisA = norm3(d.localAxisA)
        if let w = d.worldAxis, p3Valid(w), lenSq3(w) > 1e-12 { axisA = invRotate(a.q, norm3(w)) }
        if lenSq3(axisA) < 0.5 { axisA = V3(0, 1, 0) }
        let axisB = invRotate(b.q, rotate(a.q, axisA))
        var length = d.length
        if d.type == .distance && !(length >= 0) {
            length = len3(xfB.apply(localB) - xfA.apply(localA))
        }
        @inline(__always) func clean(_ x: Float, _ lo: Float, _ hi: Float) -> Float { x.isFinite ? min(max(x, lo), hi) : 0 }
        let big: Float = 1e6
        var lower = clean(d.lower, -big, big), upper = clean(d.upper, -big, big)
        if lower > upper { swap(&lower, &upper) }
        let j = P3Joint(type: d.type, alive: true, collideConnected: d.collideConnected, bodyA: d.bodyA, bodyB: d.bodyB,
                        localA: localA, localB: localB, localAxisA: axisA, localAxisB: axisB,
                        refQ: a.q.conjugate * b.q, enableLimit: d.enableLimit, lower: lower, upper: upper,
                        motorEnabled: d.enableMotor, motorSpeed: clean(d.motorSpeed, -1000, 1000), maxMotorForce: clean(d.maxMotorForce, 0, 1e9),
                        enableSpring: d.enableSpring, hertz: clean(d.hertz, 0, 1000), dampingRatio: clean(d.dampingRatio, 0, 100), length: clean(length, 0, big))
        let index: Int32
        if freeJoints.count > 0 {
            index = freeJoints[freeJoints.count - 1]
            freeJoints.removeLast()
            joints[index] = j
        } else {
            index = Int32(joints.count)
            joints.append(j)
        }
        joints[index].nextA = sims[d.bodyA].firstJoint
        sims[d.bodyA].firstJoint = index
        joints[index].nextB = sims[d.bodyB].firstJoint
        sims[d.bodyB].firstJoint = index
        jointCount += 1
        if !d.collideConnected {
            var i = contacts.count - 1
            while i >= 0 {
                let c = contacts[i]
                if (c.bodyA == d.bodyA && c.bodyB == d.bodyB) || (c.bodyA == d.bodyB && c.bodyB == d.bodyA) { destroyContact(i, report: false) }
                i -= 1
            }
        }
        wake(d.bodyA)
        wake(d.bodyB)
        return index
    }

    public func destroyJoint(_ j: Int32) {
        guard j >= 0, Int(j) < joints.count, joints[j].alive else { return }
        let jt = joints[j]
        unlink(j, from: jt.bodyA)
        unlink(j, from: jt.bodyB)
        joints[j].alive = false
        freeJoints.append(j)
        jointCount -= 1
        wake(jt.bodyA)
        wake(jt.bodyB)
        for body in [jt.bodyA, jt.bodyB] {
            var shape = sims[body].firstShape
            while shape != -1 {
                markMoved(shape)
                shape = shapes[shape].next
            }
        }
    }

    func unlink(_ j: Int32, from body: Int32) {
        var prev: Int32 = -1
        var cur = sims[body].firstJoint
        while cur != -1 {
            let next = joints[cur].bodyA == body ? joints[cur].nextA : joints[cur].nextB
            if cur == j {
                if prev == -1 {
                    sims[body].firstJoint = next
                } else if joints[prev].bodyA == body {
                    joints[prev].nextA = next
                } else {
                    joints[prev].nextB = next
                }
                return
            }
            prev = cur
            cur = next
        }
    }

    public func setMotorSpeed(_ j: Int32, _ speed: Float) {
        guard j >= 0, Int(j) < joints.count, joints[j].alive, p3Valid(speed) else { return }
        joints[j].motorSpeed = min(max(speed, -1000), 1000)
        wake(joints[j].bodyA)
        wake(joints[j].bodyB)
    }

    public func hingeAngle(_ j: Int32) -> Float {
        guard j >= 0, Int(j) < joints.count, joints[j].alive else { return 0 }
        let jt = joints[j]
        return twistAngle(jt, sims[jt.bodyA].q, sims[jt.bodyB].q)
    }

    public func jointImpulse(_ id: Int32) -> Float {
        guard id >= 0, Int(id) < joints.count, joints[id].alive else { return 0 }
        let j = joints[id]
        return max(simd_length(j.linImp), simd_length(j.angImp), abs(j.axialImp),
                   abs(j.lowerImp), abs(j.upperImp), abs(j.springImp))
    }

    public func sliderTranslation(_ j: Int32) -> Float {
        guard j >= 0, Int(j) < joints.count, joints[j].alive else { return 0 }
        let jt = joints[j]
        let a = sims[jt.bodyA], b = sims[jt.bodyB]
        let pA = a.transform.apply(jt.localA), pB = b.transform.apply(jt.localB)
        return dot3(rotate(a.q, jt.localAxisA), pB - pA)
    }

    @inline(__always) func twist(_ jt: P3Joint, _ qA: Quat, _ qB: Quat) -> (sine: Float, cosine: Float) {
        let rel = qA.conjugate * qB * jt.refQ.conjugate
        return (dot3(rel.imag, jt.localAxisA), rel.real)
    }

    @inline(__always) func twistAngle(_ jt: P3Joint, _ qA: Quat, _ qB: Quat) -> Float {
        let half = twist(jt, qA, qB)
        return 2 * atan2(half.sine, half.cosine)
    }

    func resetHingeTurns(of body: Int32) {
        var index = sims[body].firstJoint
        while index != -1 {
            let joint = joints[index]
            if joint.type == .hinge {
                let half = twist(joint, sims[joint.bodyA].q, sims[joint.bodyB].q)
                let isOpposite = half.cosine < 0 || (half.cosine == 0 && half.sine < 0)
                let sign: Float = isOpposite ? -1 : 1
                let shortAngle = 2 * atan2(sign * half.sine, sign * half.cosine)
                let longAngle = 2 * atan2(-sign * half.sine, -sign * half.cosine)
                let prefersLong = abs(shortAngle) > 1e-6 && !joint.allows(shortAngle) && joint.allows(longAngle)
                if isOpposite != prefersLong { joints[index].refQ = Quat(vector: -joint.refQ.vector) }
            }
            index = joint.bodyA == body ? joint.nextA : joint.nextB
        }
    }

    func prepareJoints(dt: Float, h: Float, soft: P3Softness) {
        activeJoints.removeAll()
        for j in 0..<joints.count where joints[j].alive {
            let a = Int(joints[j].bodyA), b = Int(joints[j].bodyB)
            guard (states[a].flags | states[b].flags) & P3BodyFlags.awake != 0 else { continue }
            activeJoints.append(Int32(j))
            let sa = sims[a], sb = sims[b]
            let dynA = sa.type == .dynamic, dynB = sb.type == .dynamic
            joints[j].mA = dynA ? sa.invMass : 0
            joints[j].mB = dynB ? sb.invMass : 0
            joints[j].IA = dynA ? worldInertia(sa.q, sa.invInertiaLocal) : M3(0)
            joints[j].IB = dynB ? worldInertia(sb.q, sb.invInertiaLocal) : M3(0)
            joints[j].qA0 = sa.q
            joints[j].qB0 = sb.q
            joints[j].rA0 = rotate(sa.q, joints[j].localA - sa.localCenter)
            joints[j].rB0 = rotate(sb.q, joints[j].localB - sb.localCenter)
            joints[j].axisA0 = rotate(sa.q, joints[j].localAxisA)
            joints[j].axisB0 = rotate(sb.q, joints[j].localAxisB)
            joints[j].dCenter = sb.c - sa.c
            joints[j].soft = soft
            joints[j].springSoft = P3Softness(hertz: joints[j].hertz, zeta: joints[j].dampingRatio, h: h)
            if !joints[j].motorEnabled { joints[j].axialImp = 0 }
            if !joints[j].enableLimit { joints[j].lowerImp = 0; joints[j].upperImp = 0 }
            if !joints[j].enableSpring { joints[j].springImp = 0 }
        }
    }

    @inline(__always) func loadFrame(_ jt: P3Joint) -> P3JointFrame {
        let a = states[jt.bodyA], b = states[jt.bodyB]
        return P3JointFrame(vA: a.v, wA: a.w, vB: b.v, wB: b.w)
    }

    @inline(__always) func storeFrame(_ jt: P3Joint, _ f: P3JointFrame) {
        if jt.mA > 0 || sims[jt.bodyA].type == .dynamic {
            states[jt.bodyA].v = f.vA
            states[jt.bodyA].w = f.wA
        }
        if jt.mB > 0 || sims[jt.bodyB].type == .dynamic {
            states[jt.bodyB].v = f.vB
            states[jt.bodyB].w = f.wB
        }
    }

    func warmStartJoints() {
        for k in 0..<activeJoints.count {
            let jt = joints[activeJoints[k]]
            var f = loadFrame(jt)
            let (rA, rB, axis, _) = currentGeometry(jt)
            let (u1, u2) = tangentBasis(axis)
            var P = V3.zero
            var L = V3.zero
            switch jt.type {
            case .ball, .hinge, .fixed:
                P = jt.linImp
            case .wheel:
                P = jt.linImp.x * u1 + jt.linImp.y * u2 + (jt.lowerImp - jt.upperImp + jt.springImp) * axis
            case .slider:
                P = jt.linImp.x * u1 + jt.linImp.y * u2 + (jt.axialImp + jt.lowerImp - jt.upperImp + jt.springImp) * axis
            case .distance:
                let d = jt.dCenter + states[jt.bodyB].dp - states[jt.bodyA].dp + rB - rA
                let n = norm3(d)
                P = (jt.linImp.x + jt.lowerImp - jt.upperImp + jt.springImp) * n
            }
            switch jt.type {
            case .fixed, .slider: L = jt.angImp
            case .wheel: L = jt.angImp.x * u1 + jt.angImp.y * u2 + jt.axialImp * axis
            case .hinge: L = jt.angImp.x * u1 + jt.angImp.y * u2 + (jt.axialImp + jt.lowerImp - jt.upperImp + jt.springImp) * axis
            default: break
            }
            let dA = jt.type == .slider || jt.type == .wheel ? (jt.dCenter + states[jt.bodyB].dp - states[jt.bodyA].dp + rB) : rA
            f.vA -= jt.mA * P
            f.wA -= jt.IA * (cross3(dA, P) + L)
            f.vB += jt.mB * P
            f.wB += jt.IB * (cross3(rB, P) + L)
            storeFrame(jt, f)
        }
    }

    @inline(__always) func currentGeometry(_ jt: P3Joint) -> (V3, V3, V3, V3) {
        let qa = states[jt.bodyA].dqQuat, qb = states[jt.bodyB].dqQuat
        return (rotate(qa, jt.rA0), rotate(qb, jt.rB0), rotate(qa, jt.axisA0), rotate(qb, jt.axisB0))
    }

    @inline(__always) func solveRow(_ jt: P3Joint, _ f: inout P3JointFrame, lin: V3, angA: V3, angB: V3, C: Float, soft: P3Softness, useBias: Bool, h: Float, speculative: Bool, imp: inout Float, lo: Float, hi: Float, target: Float = 0) {
        let iA = jt.IA * angA, iB = jt.IB * angB
        let k = jt.mA + jt.mB + dot3(angA, iA) + dot3(angB, iB)
        guard k > 1e-12 else { return }
        let mass = 1 / k
        let cdot = dot3(lin, f.vB - f.vA) + dot3(angB, f.wB) - dot3(angA, f.wA) - target
        var bias: Float = 0, ms: Float = 1, isc: Float = 0
        if speculative && C > 0 {
            bias = C / h
        } else if useBias {
            bias = C * soft.biasRate
            ms = soft.massScale
            isc = soft.impulseScale
        }
        let lambda = -ms * mass * (cdot + bias) - isc * imp
        let newImp = min(max(imp + lambda, lo), hi)
        let applied = newImp - imp
        imp = newImp
        f.vA -= jt.mA * applied * lin
        f.wA -= applied * iA
        f.vB += jt.mB * applied * lin
        f.wB += applied * iB
    }

    func solveJoints(h: Float, useBias: Bool) {
        let inf = Float.infinity
        let joints = joints, states = states
        for k in 0..<activeJoints.count {
            let j = Int(activeJoints[k])
            let jt = joints[j]
            var f = loadFrame(jt)
            let (rA, rB, axisA, axisB) = currentGeometry(jt)
            let d = jt.dCenter + states[jt.bodyB].dp - states[jt.bodyA].dp + rB - rA
            let soft = jt.soft
            switch jt.type {
            case .distance:
                let len = len3(d)
                let n = len > 1e-6 ? d / len : V3(0, 1, 0)
                let angA = cross3(rA, n), angB = cross3(rB, n)
                let C = len - jt.length
                if jt.enableSpring && jt.hertz > 0 {
                    var imp = jt.springImp
                    solveRow(jt, &f, lin: n, angA: angA, angB: angB, C: C, soft: jt.springSoft, useBias: true, h: h, speculative: false, imp: &imp, lo: -inf, hi: inf)
                    joints[j].springImp = imp
                } else if !jt.enableLimit {
                    var imp = joints[j].linImp.x
                    solveRow(jt, &f, lin: n, angA: angA, angB: angB, C: C, soft: soft, useBias: useBias, h: h, speculative: false, imp: &imp, lo: -inf, hi: inf)
                    joints[j].linImp.x = imp
                }
                if jt.enableLimit {
                    var lo = joints[j].lowerImp
                    solveRow(jt, &f, lin: n, angA: angA, angB: angB, C: len - jt.lower, soft: soft, useBias: useBias, h: h, speculative: true, imp: &lo, lo: 0, hi: inf)
                    joints[j].lowerImp = lo
                    var up = joints[j].upperImp
                    solveRow(jt, &f, lin: -n, angA: -angA, angB: -angB, C: jt.upper - len, soft: soft, useBias: useBias, h: h, speculative: true, imp: &up, lo: 0, hi: inf)
                    joints[j].upperImp = up
                }
            case .ball, .hinge, .fixed:
                if jt.type == .hinge {
                    let hasSpring = jt.enableSpring && jt.hertz > 0
                    let angle = hasSpring || jt.enableLimit ? twistAngle(jt, states[jt.bodyA].dqQuat * jt.qA0, states[jt.bodyB].dqQuat * jt.qB0) : 0
                    if jt.motorEnabled {
                        var imp = joints[j].axialImp
                        let maxImp = jt.maxMotorForce * h
                        solveRow(jt, &f, lin: .zero, angA: axisA, angB: axisA, C: 0, soft: soft, useBias: false, h: h, speculative: false, imp: &imp, lo: -maxImp, hi: maxImp, target: jt.motorSpeed)
                        joints[j].axialImp = imp
                    }
                    if hasSpring {
                        var imp = joints[j].springImp
                        solveRow(jt, &f, lin: .zero, angA: axisA, angB: axisA, C: angle, soft: jt.springSoft, useBias: true, h: h, speculative: false, imp: &imp, lo: -inf, hi: inf)
                        joints[j].springImp = imp
                    }
                    if jt.enableLimit {
                        var lo = joints[j].lowerImp
                        solveRow(jt, &f, lin: .zero, angA: axisA, angB: axisA, C: angle - jt.lower, soft: soft, useBias: useBias, h: h, speculative: true, imp: &lo, lo: 0, hi: inf)
                        joints[j].lowerImp = lo
                        var up = joints[j].upperImp
                        solveRow(jt, &f, lin: .zero, angA: -axisA, angB: -axisA, C: jt.upper - angle, soft: soft, useBias: useBias, h: h, speculative: true, imp: &up, lo: 0, hi: inf)
                        joints[j].upperImp = up
                    }
                    let (u1, u2) = tangentBasis(axisA)
                    let e = cross3(axisA, axisB)
                    var i1 = joints[j].angImp.x, i2 = joints[j].angImp.y
                    solveRow(jt, &f, lin: .zero, angA: u1, angB: u1, C: dot3(u1, e), soft: soft, useBias: useBias, h: h, speculative: false, imp: &i1, lo: -inf, hi: inf)
                    solveRow(jt, &f, lin: .zero, angA: u2, angB: u2, C: dot3(u2, e), soft: soft, useBias: useBias, h: h, speculative: false, imp: &i2, lo: -inf, hi: inf)
                    joints[j].angImp = V3(i1, i2, 0)
                } else if jt.type == .fixed {
                    let qA = states[jt.bodyA].dqQuat * jt.qA0, qB = states[jt.bodyB].dqQuat * jt.qB0
                    let err = qA.conjugate * qB * jt.refQ.conjugate
                    let e = rotate(qA, quatAxisAngle(err))
                    var ang = joints[j].angImp
                    for axis in 0..<3 {
                        var u = V3.zero
                        u[axis] = 1
                        var imp = ang[axis]
                        solveRow(jt, &f, lin: .zero, angA: u, angB: u, C: e[axis], soft: soft, useBias: useBias, h: h, speculative: false, imp: &imp, lo: -inf, hi: inf)
                        ang[axis] = imp
                    }
                    joints[j].angImp = ang
                }
                var lin = joints[j].linImp
                for axis in 0..<3 {
                    var u = V3.zero
                    u[axis] = 1
                    var imp = lin[axis]
                    solveRow(jt, &f, lin: u, angA: cross3(rA, u), angB: cross3(rB, u), C: d[axis], soft: soft, useBias: useBias, h: h, speculative: false, imp: &imp, lo: -inf, hi: inf)
                    lin[axis] = imp
                }
                joints[j].linImp = lin
            case .slider, .wheel:
                let wheel = jt.type == .wheel
                let axis = axisA
                let (u1, u2) = tangentBasis(axis)
                let dA = d + rA
                let translation = dot3(axis, d)
                if jt.motorEnabled {
                    var imp = joints[j].axialImp
                    let maxImp = jt.maxMotorForce * h
                    if wheel {
                        solveRow(jt, &f, lin: .zero, angA: axis, angB: axis, C: 0, soft: soft, useBias: false, h: h, speculative: false, imp: &imp, lo: -maxImp, hi: maxImp, target: jt.motorSpeed)
                    } else {
                        solveRow(jt, &f, lin: axis, angA: cross3(dA, axis), angB: cross3(rB, axis), C: 0, soft: soft, useBias: false, h: h, speculative: false, imp: &imp, lo: -maxImp, hi: maxImp, target: jt.motorSpeed)
                    }
                    joints[j].axialImp = imp
                }
                if jt.enableSpring && jt.hertz > 0 {
                    var imp = joints[j].springImp
                    solveRow(jt, &f, lin: axis, angA: cross3(dA, axis), angB: cross3(rB, axis), C: translation, soft: jt.springSoft, useBias: true, h: h, speculative: false, imp: &imp, lo: -inf, hi: inf)
                    joints[j].springImp = imp
                }
                if jt.enableLimit {
                    var lo = joints[j].lowerImp
                    solveRow(jt, &f, lin: axis, angA: cross3(dA, axis), angB: cross3(rB, axis), C: translation - jt.lower, soft: soft, useBias: useBias, h: h, speculative: true, imp: &lo, lo: 0, hi: inf)
                    joints[j].lowerImp = lo
                    var up = joints[j].upperImp
                    solveRow(jt, &f, lin: -axis, angA: -cross3(dA, axis), angB: -cross3(rB, axis), C: jt.upper - translation, soft: soft, useBias: useBias, h: h, speculative: true, imp: &up, lo: 0, hi: inf)
                    joints[j].upperImp = up
                }
                if wheel {
                    let alignment = cross3(axisA, axisB)
                    var first = joints[j].angImp.x, second = joints[j].angImp.y
                    solveRow(jt, &f, lin: .zero, angA: u1, angB: u1, C: dot3(u1, alignment), soft: soft, useBias: useBias, h: h, speculative: false, imp: &first, lo: -inf, hi: inf)
                    solveRow(jt, &f, lin: .zero, angA: u2, angB: u2, C: dot3(u2, alignment), soft: soft, useBias: useBias, h: h, speculative: false, imp: &second, lo: -inf, hi: inf)
                    joints[j].angImp = V3(first, second, 0)
                } else {
                    let qA = states[jt.bodyA].dqQuat * jt.qA0, qB = states[jt.bodyB].dqQuat * jt.qB0
                    let err = qA.conjugate * qB * jt.refQ.conjugate
                    let e = rotate(qA, quatAxisAngle(err))
                    var ang = joints[j].angImp
                    for a in 0..<3 {
                        var u = V3.zero
                        u[a] = 1
                        var imp = ang[a]
                        solveRow(jt, &f, lin: .zero, angA: u, angB: u, C: e[a], soft: soft, useBias: useBias, h: h, speculative: false, imp: &imp, lo: -inf, hi: inf)
                        ang[a] = imp
                    }
                    joints[j].angImp = ang
                }
                var i1 = joints[j].linImp.x, i2 = joints[j].linImp.y
                solveRow(jt, &f, lin: u1, angA: cross3(dA, u1), angB: cross3(rB, u1), C: dot3(u1, d), soft: soft, useBias: useBias, h: h, speculative: false, imp: &i1, lo: -inf, hi: inf)
                solveRow(jt, &f, lin: u2, angA: cross3(dA, u2), angB: cross3(rB, u2), C: dot3(u2, d), soft: soft, useBias: useBias, h: h, speculative: false, imp: &i2, lo: -inf, hi: inf)
                joints[j].linImp = V3(i1, i2, 0)
            }
            storeFrame(jt, f)
        }
    }

    func storeJointImpulses() {}
}
