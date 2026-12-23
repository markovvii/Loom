import Foundation
import LoomCore
import LoomSIMD

struct SceneShadows3D {
    static let mapSize = 1024
    var enabled: Bool
    var strength: Float
    var ambient: Float

    init(_ fields: LoomRecord? = nil) {
        enabled = fields?["shadows"]?.isTruthy ?? true
        strength = Scene3DModel.float(fields?["shadowStrength"], 0.65).clamped(0...1)
        ambient = Scene3DModel.float(fields?["shadowAmbient"], 1).clamped(0...1)
    }

    func active(_ lights: SceneLighting3D, linear: Bool) -> Bool {
        enabled && !linear && (lights.sun?.shadow ?? lights.isDefault)
    }

    struct Projection {
        let matrix: M4
        let texel: Float
        let bias: Float
    }

    static func fit(direction dir: F3, viewProj: M4, distance: Float, ortho: Bool, fogFar: Float?) -> Projection {
        let inv = viewProj.inverse
        let farPlane = fogFar ?? (ortho ? distance * 4 + 100 : distance * 3 + 20)
        let reach = min(farPlane, distance * 3 + 40)
        let rotation = M3D.lookAt(eye: -dir, target: .zero)
        var lo = F3(repeating: .greatestFiniteMagnitude), hi = F3(repeating: -.greatestFiniteMagnitude)
        for (x, y) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1), (0, 0), (0, -1), (0, 1)] {
            let a = inv * F4(x, y, 0, 1), b = inv * F4(x, y, 1, 1)
            guard abs(a.w) > 1e-9, abs(b.w) > 1e-9 else { continue }
            let o = F3(a.x, a.y, a.z) / a.w, f = F3(b.x, b.y, b.z) / b.w
            let span = simd_length(f - o)
            guard span > 1e-6, span.isFinite else { continue }
            let d = (f - o) / span
            var t = min(reach, span)
            if d.y < -1e-4, o.y > 0 { t = min(t, -o.y / d.y) }
            for lift in [Float(-0.5), 4] {
                let p = rotation * F4(o + d * max(0, t) + F3(0, lift, 0), 1)
                lo = simd_min(lo, F3(p.x, p.y, p.z))
                hi = simd_max(hi, F3(p.x, p.y, p.z))
            }
        }
        guard lo.x <= hi.x, lo.y <= hi.y else { return Projection(matrix: M3D.identity, texel: 0, bias: 0.0015) }
        let raw = max(hi.x - lo.x, hi.y - lo.y) * 0.5 + 1
        let extent = min(4096, pow(1.15, (log(max(raw, 1)) / log(1.15)).rounded(.up)))
        let texel = extent * 2 / Float(mapSize)
        let cx = ((lo.x + hi.x) / 2 / texel).rounded() * texel, cy = ((lo.y + hi.y) / 2 / texel).rounded() * texel
        var view = rotation
        view.columns.3.x -= cx
        view.columns.3.y -= cy
        let near = -(hi.z + 80), far = -(lo.z - 2)
        return Projection(matrix: M3D.ortho(halfWidth: extent, halfHeight: extent, near: near, far: far) * view,
                          texel: texel, bias: texel * 0.6 / max(far - near, 1))
    }
}
