import Foundation
import LoomSIMD

extension EmitterInstance3D {
    func corners(in view: SceneView3D, facing: F3?) -> (F3, F3, F3, F3) {
        let center = F3(place.x, place.y, place.z)
        let trail = F3(motion.x, motion.y, motion.z)
        var across = view.right, along = view.up, tail = F3.zero
        if simd_dot(trail, trail) > 1e-12 {
            let back = simd_cross(across, along)
            let axis = facing ?? trail, side = simd_cross(back, axis)
            across = simd_dot(side, side) > 1e-6 * simd_dot(axis, axis) ? simd_normalize(side) : -view.right
            along = simd_cross(across, back)
            tail = facing.map { $0 * simd_length(trail) } ?? trail
        } else {
            if let n = facing {
                let reference = abs(n.z) < 0.999 ? F3(0, 0, -1) : F3(-1, 0, 0)
                along = simd_normalize(reference - n * simd_dot(reference, n))
                across = simd_cross(along, n)
            }
            let c = cos(motion.w), s = sin(motion.w)
            (across, along) = (across * c + along * s, along * c - across * s)
        }
        let dx = across * place.w, dy = along * place.w
        let lower = center - dy, upper = center + dy + tail
        return (lower - dx, lower + dx, upper - dx, upper + dx)
    }
}

struct RasterEmission3D {
    let sprite: SceneSprite3D
    let extra: F4
    let color: F4
    let additive: Bool
    let linear: Bool
}

struct RasterSpriteBrush3D {
    private let emission: RasterEmission3D
    private let u: F3
    private let v: F3
    private let level: Int

    init(_ frame: RasterFrame3D, _ t: RasterTriangle3D) {
        let emission = frame.emissions[Int(t.surface)]
        self.emission = emission
        let a = frame.vertices[Int(t.a)], b = frame.vertices[Int(t.b)], c = frame.vertices[Int(t.c)]
        u = F3(a.uv.x, b.uv.x, c.uv.x)
        v = F3(a.uv.y, b.uv.y, c.uv.y)
        let center = (a.uv + b.uv + c.uv) / 3
        let inverse = (1 / a.screen.w + 1 / b.screen.w + 1 / c.screen.w) / 3
        let du = u - center.x, dv = v - center.y
        func slope(_ delta: F3) -> SIMD2<Float> {
            SIMD2(simd_dot(delta, du), simd_dot(delta, dv)) * inverse
        }
        level = emission.sprite.level(dx: slope(t.weightX), dy: slope(t.weightY), extra: emission.extra)
    }

    func color(_ weight: F3) -> F4 {
        let sum = weight.sum()
        guard sum > 0 else { return .zero }
        let uv = SIMD2(simd_dot(weight, u), simd_dot(weight, v)) / sum
        return emission.sprite.sample(uv, extra: emission.extra, color: emission.color, level: level, linear: emission.linear)
    }

    private static let decoded: [Float] = (0...255).map { SceneLight3D.linear(Float($0) / 255) }

    static func resolveLinear(_ a: SIMD4<UInt8>, _ b: SIMD4<UInt8>, _ c: SIMD4<UInt8>, _ d: SIMD4<UInt8>) -> SIMD4<UInt8> {
        if a == b && b == c && c == d { return a }
        func channel(_ i: Int) -> UInt8 {
            let sum = decoded[Int(a[i])] + decoded[Int(b[i])] + decoded[Int(c[i])] + decoded[Int(d[i])]
            return UInt8(SceneSprite3D.encoded(sum * 0.25) * 255 + 0.5)
        }
        let alpha = (Int(a.w) + Int(b.w) + Int(c.w) + Int(d.w) + 2) / 4
        return SIMD4(channel(0), channel(1), channel(2), UInt8(alpha))
    }

    func blend(_ source: F4, over target: SIMD4<UInt8>) -> SIMD4<UInt8> {
        let scale = emission.additive ? 1 : 1 - source.w
        if emission.linear {
            func channel(_ s: Float, _ d: UInt8) -> UInt8 {
                let light = s + Self.decoded[Int(d)] * scale
                return UInt8(min(1, SceneSprite3D.encoded(light)) * 255 + 0.5)
            }
            return SIMD4(channel(source.x, target.x), channel(source.y, target.y), channel(source.z, target.z),
                         UInt8(min(255, source.w * 255 + Float(target.w) * scale) + 0.5))
        }
        let bytes = source * 255 + F4(target) * scale + 0.5
        return SIMD4<UInt8>(pointwiseMin(F4(repeating: 255), bytes))
    }
}
