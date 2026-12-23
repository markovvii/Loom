import LoomCore
import LoomSIMD

final class RasterMaterials3D {
    private var machines: [String: LoomShaderMachine] = [:]
    private var failed: Set<String> = []

    func machine(_ name: String, in scene: Scene3DModel) -> LoomShaderMachine? {
        if let known = machines[name] { return known }
        guard !failed.contains(name), let program = scene.portableMaterials[name], program.kind == .material, let made = try? LoomShaderMachine(program) else {
            failed.insert(name)
            return nil
        }
        machines[name] = made
        return made
    }

    func forget() {
        machines = [:]
        failed = []
    }

    static func arguments(_ values: [Value]) -> [SIMD4<Float>] {
        func number(_ v: Value) -> Float { Float(max(-1e6, min(1e6, v.asDouble ?? 0))) }
        return values.prefix(8).map { value in
            switch value {
            case .int, .double, .bool: return SIMD4(number(value), 0, 0, 0)
            case let .list(items):
                var out = SIMD4<Float>(0, 0, 0, 0)
                for (i, item) in items.prefix(4).enumerated() { out[i] = number(item) }
                return out
            case .string:
                let c = SceneColor3D.packed(value, 0)
                return SIMD4(Float(c & 255), Float((c >> 8) & 255), Float((c >> 16) & 255), Float(c >> 24)) / 255
            default: return SIMD4(0, 0, 0, 0)
            }
        }
    }

    static func inverse(_ m: (F3, F3, F3)) -> (F3, F3, F3) {
        let (a, b, c) = m
        let r0 = simd_cross(b, c), r1 = simd_cross(c, a), r2 = simd_cross(a, b)
        let d = (a * r0).sum()
        let k: Float = abs(d) > 1e-12 ? 1 / d : 0
        let x = r0 * k, y = r1 * k, z = r2 * k
        return (F3(x.x, y.x, z.x), F3(x.y, y.y, z.y), F3(x.z, y.z, z.z))
    }
}
