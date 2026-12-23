import Foundation
import LoomSIMD

struct RasterSurface3D {
    static let unlit: UInt8 = 0
    static let glyphs: UInt8 = 3
    private static let faintestHighlight: Float = -20

    var kind: UInt8
    var metalness: Float = 0
    var gloss: Float = 0
    var shininess: Float = 0
    var highlightEdge: Float = 0
    var texture = -1
    var culls = true
    var flipsBack = false
    var casts = true
    var receives = true

    init(material: UInt8, roughness: UInt8, metalness: UInt8) {
        kind = material == SceneMaterialShader.kind ? 1 : material & 3
        let rough = Float(roughness) / 255
        self.metalness = Float(metalness) / 255
        gloss = 1 - rough
        shininess = exp2(10 * gloss + 1)
        highlightEdge = exp2(Self.faintestHighlight / shininess)
    }
}

struct RasterLight3D {
    static let skyShare: Float = 0.8
    static let slopeShare: Float = 0.2
    static let occludedSunShare: Float = 0.75
    static let plasticReflectance: Float = 0.04
    static let rimShare: Float = 0.5
    static let ambientReflection: Float = 0.5

    var eye = F3(0, 0, 0)
    var towardsSun = F3(0, 1, 0)
    var sun = F3(0, 0, 0)
    var ambient = F3(0, 0, 0)
    var points: [(position: F3, range: Float, color: F3)] = []
    var shadow: RasterShadow3D?
    var shadows = SceneShadows3D()
    var fogs = false
    var fogStart: Float = 0
    var fogDepth: Float = 1
    var fogColor = F3(0, 0, 0)

    @inline(__always)
    static func unit(_ v: F3) -> F3 {
        let squared = (v * v).sum()
        return squared > 0 ? v / squared.squareRoot() : v
    }

    func isUniform(_ surface: RasterSurface3D) -> Bool {
        surface.texture < 0 && (surface.kind == RasterSurface3D.unlit || surface.kind == 1 && points.isEmpty && (shadow == nil || !surface.receives))
    }

    @inline(__always)
    func color(_ surface: RasterSurface3D, base: F3, occlusion: Float, world: F3, normal: F3) -> F3 {
        surface.kind == RasterSurface3D.unlit ? base : lit(surface, base: base, occlusion: occlusion, world: world, normal: Self.unit(normal))
    }

    @inline(__always)
    func fogged(_ color: F3, at world: F3) -> F3 {
        guard fogs else { return color }
        let offset = eye - world
        let share = min(1, max(0, ((offset * offset).sum().squareRoot() - fogStart) / fogDepth))
        return color + (fogColor - color) * share
    }

    @inline(__always)
    private func lit(_ surface: RasterSurface3D, base: F3, occlusion: Float, world: F3, normal: F3) -> F3 {
        let facing = max((normal * towardsSun).sum(), 0)
        var visibility: Float = 1, ambientKeep: Float = 1, sunKeep: Float = 1
        if let shadow, surface.receives {
            if facing > 0 { visibility = shadow.visibility(world, normal) }
            let t = min(1, facing * 5)
            ambientKeep = shadows.ambient + (1 - shadows.ambient) * visibility * t * t * (3 - 2 * t)
            sunKeep = 1 - shadows.strength * (1 - visibility)
        }
        var light = ambient * ((Self.skyShare + Self.slopeShare * normal.y) * occlusion * ambientKeep)
        light += sun * (facing * (Self.occludedSunShare + (1 - Self.occludedSunShare) * occlusion) * sunKeep)
        for point in points {
            let offset = point.position - world
            let distance = (offset * offset).sum().squareRoot()
            let fade = min(1, max(0, 1 - distance / point.range))
            light += point.color * (max((normal * offset).sum() / max(distance, 1e-4), 0) * fade * fade)
        }
        guard surface.kind == 2 else { return base * light }
        let towardsEye = Self.unit(eye - world)
        let mirrored = (normal * Self.unit(towardsEye + towardsSun)).sum()
        let highlight = facing > 0 && mirrored > surface.highlightEdge ? pow(mirrored, surface.shininess) * (surface.shininess + 8) / 25 * facing : 0
        let plastic = F3(repeating: Self.plasticReflectance)
        let mirror = plastic + (base - plastic) * surface.metalness
        let graze = 1 - max((normal * towardsEye).sum(), 0)
        let squared = graze * graze
        let reflected = mirror + (F3(repeating: 1) - mirror) * (squared * squared * graze * surface.gloss * Self.rimShare)
        return base * light * (1 - surface.metalness) + reflected * (sun * (highlight * visibility) + ambient * (Self.ambientReflection * occlusion))
    }
}

final class RasterTexture3D {
    private let width: Int
    private let height: Int
    private let texels: [SIMD4<UInt8>]

    init?(_ texture: ModelTexture3D) {
        width = texture.width
        height = texture.height
        guard width > 0, height > 0, width <= Int.max / 4 / height, texture.pixels.count == width * height * 4 else { return nil }
        let bytes = [UInt8](texture.pixels)
        texels = (0..<width * height).map { SIMD4(bytes[$0 * 4], bytes[$0 * 4 + 1], bytes[$0 * 4 + 2], bytes[$0 * 4 + 3]) }
    }

    static func of(_ texture: ModelTexture3D) -> RasterTexture3D? {
        if let known = texture.gpuStorage as? RasterTexture3D { return known }
        let made = RasterTexture3D(texture)
        texture.gpuStorage = made
        return made
    }

    private func texel(_ x: Int, _ y: Int) -> F3 {
        let texel = texels[y * width + x]
        return F3(Float(texel.x), Float(texel.y), Float(texel.z))
    }

    func sample(_ uv: SIMD2<Float>) -> F3 {
        guard uv.x.isFinite, uv.y.isFinite else { return F3(repeating: 1) }
        let x = (uv.x - uv.x.rounded(.down)) * Float(width) - 0.5, y = (uv.y - uv.y.rounded(.down)) * Float(height) - 0.5
        let left = x.rounded(.down), top = y.rounded(.down)
        let x0 = (Int(left) + width) % width, y0 = (Int(top) + height) % height
        let x1 = (x0 + 1) % width, y1 = (y0 + 1) % height
        let across = x - left, down = y - top
        let upper = texel(x0, y0) * (1 - across) + texel(x1, y0) * across
        let lower = texel(x0, y1) * (1 - across) + texel(x1, y1) * across
        return (upper * (1 - down) + lower * down) / 255
    }
}
