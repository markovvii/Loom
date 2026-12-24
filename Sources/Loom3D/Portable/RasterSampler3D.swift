import Foundation
import LoomSIMD
import LoomUI

struct RasterSampler3D {
    private let levels: [SceneSprite3D.Level]
    private let wrap: LoomShaderTextureSpec.Wrap
    private let isSharp: Bool
    private let decodes: Bool

    var isReduced: Bool { levels.count > 1 }

    init(_ sprite: SceneSprite3D, _ spec: LoomShaderTextureSpec, decodes: Bool) {
        levels = spec.mipmapped ? sprite.levels : Array(sprite.levels.prefix(1))
        (wrap, isSharp, self.decodes) = (spec.wrap, spec.filter == .nearest, decodes)
    }

    init(_ texture: RasterTexture3D) {
        levels = [SceneSprite3D.Level(width: texture.width, height: texture.height, texels: texture.texels)]
        (wrap, isSharp, decodes) = (.repeat, false, true)
    }

    func sample(_ uv: SIMD2<Float>, across: SIMD2<Float> = .zero, down: SIMD2<Float> = .zero) -> F4 {
        guard uv.x.isFinite, uv.y.isFinite else { return .zero }
        guard isReduced else { return sample(uv, levels[0]) }
        let size = SIMD2(Float(levels[0].width), Float(levels[0].height)), x = across * size, y = down * size
        let spread = max((x * x).sum(), (y * y).sum())
        guard spread > 1 else { return sample(uv, levels[0]) }
        return sample(uv, lod: 0.5 * log2(spread))
    }

    func sample(_ uv: SIMD2<Float>, lod: Float) -> F4 {
        guard uv.x.isFinite, uv.y.isFinite else { return .zero }
        guard isReduced, lod > 0 else { return sample(uv, levels[0]) }
        let level = min(lod, Float(levels.count - 1)), whole = Int(level)
        let near = sample(uv, levels[whole])
        return level == Float(whole) ? near : near + (sample(uv, levels[whole + 1]) - near) * (level - Float(whole))
    }

    private func sample(_ uv: SIMD2<Float>, _ level: SceneSprite3D.Level) -> F4 {
        let x = Self.place(uv.x, level.width, wrap), y = Self.place(uv.y, level.height, wrap)
        if isSharp { return texel(level, x.share < 0.5 ? x.first : x.second, y.share < 0.5 ? y.first : y.second) }
        let upper = texel(level, x.first, y.first) * (1 - x.share) + texel(level, x.second, y.first) * x.share
        let lower = texel(level, x.first, y.second) * (1 - x.share) + texel(level, x.second, y.second) * x.share
        return upper * (1 - y.share) + lower * y.share
    }

    private func texel(_ level: SceneSprite3D.Level, _ x: Int, _ y: Int) -> F4 {
        guard x >= 0, y >= 0 else { return .zero }
        let texel = level.texels[y * level.width + x]
        return decodes ? SceneLight3D.color(texel) : F4(Float(texel.x), Float(texel.y), Float(texel.z), Float(texel.w)) / 255
    }

    static func place(_ part: Float, _ size: Int, _ wrap: LoomShaderTextureSpec.Wrap) -> (first: Int, second: Int, share: Float) {
        var folded = part
        switch wrap {
        case .clamp: folded = min(max(part, 0), 1)
        case .repeat: folded = part - part.rounded(.down)
        case .mirror:
            folded = part - 2 * (part / 2).rounded(.down)
            if folded > 1 { folded = 2 - folded }
        case .zero: folded = min(max(part, -1), 2)
        }
        let at = folded * Float(size) - 0.5, left = at.rounded(.down), first = Int(left), second = first + 1
        switch wrap {
        case .clamp, .mirror: return (max(first, 0), min(second, size - 1), at - left)
        case .repeat: return (first < 0 ? size - 1 : first, second < size ? second : 0, at - left)
        case .zero: return (first < size ? first : -1, second < size ? second : -1, at - left)
        }
    }
}
