import Foundation
import LoomSIMD

public typealias SceneGlyph3D = (String, Int, Int, Bool) -> [UInt8]?

final class RasterGlyph3D {
    static let width = 40, height = 64

    private struct Level {
        let width, height: Int
        let pixels: [UInt8]

        func reduced() -> Level {
            let w = max(1, width / 2), h = max(1, height / 2)
            var next = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * 2 * width + x * 2, j = i + min(width - 1, 1)
                    let down = height > 1 ? width : 0
                    let sum = Int(pixels[i]) + Int(pixels[j]) + Int(pixels[i + down]) + Int(pixels[j + down])
                    next[y * w + x] = UInt8((sum + 2) / 4)
                }
            }
            return Level(width: w, height: h, pixels: next)
        }

        func sample(_ uv: SIMD2<Float>) -> Float {
            let x = (uv.x * Float(width) - 0.5).clamped(0...Float(width - 1))
            let y = (uv.y * Float(height) - 0.5).clamped(0...Float(height - 1))
            let i = Int(x), j = Int(y), right = min(i + 1, width - 1)
            let top = j * width, bottom = min(j + 1, height - 1) * width
            let dx = x - Float(i), dy = y - Float(j)
            let a = Float(pixels[top + i]) * (1 - dx) + Float(pixels[top + right]) * dx
            let b = Float(pixels[bottom + i]) * (1 - dx) + Float(pixels[bottom + right]) * dx
            return (a * (1 - dy) + b * dy) / 255
        }
    }

    private let levels: [Level]
    let bytes: Int

    init?(_ code: Int, weight: Int, codes: GlyphCodes3D, mask: SceneGlyph3D) {
        let index = code - GlyphCodes3D.firstExtended
        let scalar = index < 0 ? UInt32(code) : codes.scalars.indices.contains(index) ? codes.scalars[index] : 0
        let w = Self.width, h = Self.height
        guard scalar > 32, let character = UnicodeScalar(scalar),
              let pixels = mask(String(character), w, h, weight > 0), pixels.count == w * h, pixels.contains(where: { $0 != 0 }) else { return nil }
        var image = pixels
        if weight == 2 {
            for y in 0..<h {
                for x in 1..<w {
                    let i = y * w + x
                    image[i] = max(pixels[i - 1], pixels[i])
                }
            }
        }
        var level = Level(width: w, height: h, pixels: image)
        var levels = [level]
        while level.width > 1 || level.height > 1 {
            level = level.reduced()
            levels.append(level)
        }
        self.levels = levels
        bytes = levels.reduce(0) { $0 + $1.pixels.capacity }
    }

    struct Filter {
        let level: Int
        let mix, sharpness, fade: Float

        init(dx: SIMD2<Float>, dy: SIMD2<Float>) {
            let slot = SIMD2(Float(RasterGlyph3D.width), Float(RasterGlyph3D.height))
            let texels = max(simd_length(dx * slot), simd_length(dy * slot))
            let lod = min(6, log2(max(1, texels)))
            level = Int(lod)
            mix = lod - Float(level)
            sharpness = 1.6 / texels.clamped(0.04...1)
            fade = (texels - 1.5).clamped(0...1)
        }
    }

    func covers(_ uv: SIMD2<Float>, filter: Filter) -> Bool {
        guard uv.x.isFinite, uv.y.isFinite else { return false }
        var a = levels[filter.level].sample(uv)
        if filter.mix > 0 { a += (levels[filter.level + 1].sample(uv) - a) * filter.mix }
        let sharp = ((a - 0.45) * filter.sharpness + 0.5).clamped(0...1)
        return sharp + (min(a * 1.25, 1) - sharp) * filter.fade >= 0.4
    }
}
