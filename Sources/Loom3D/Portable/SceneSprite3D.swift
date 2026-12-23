import Foundation

public final class SceneSprite3D {
    private struct Level {
        let width, height: Int
        let bgra: [UInt8]

        func reduced() -> Level {
            let w = max(1, width / 2), h = max(1, height / 2)
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            for y in 0..<h {
                let rows = (y * height / h)..<((y + 1) * height / h)
                for x in 0..<w {
                    let columns = (x * width / w)..<((x + 1) * width / w)
                    let count = rows.count * columns.count
                    for channel in 0..<4 {
                        var sum = 0
                        for row in rows {
                            for column in columns { sum += Int(bgra[(row * width + column) * 4 + channel]) }
                        }
                        bytes[(y * w + x) * 4 + channel] = UInt8((sum + count / 2) / count)
                    }
                }
            }
            return Level(width: w, height: h, bgra: bytes)
        }

        private func texel(_ x: Int, _ y: Int) -> F4 {
            let i = (y * width + x) * 4
            return F4(Float(bgra[i + 2]), Float(bgra[i + 1]), Float(bgra[i]), Float(bgra[i + 3]))
        }

        func sample(_ uv: SIMD2<Float>) -> F4 {
            let x = (uv.x * Float(width) - 0.5).clamped(0...Float(width - 1))
            let y = (uv.y * Float(height) - 0.5).clamped(0...Float(height - 1))
            let x0 = Int(x), y0 = Int(y), x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
            let across = x - Float(x0), down = y - Float(y0)
            let upper = texel(x0, y0) * (1 - across) + texel(x1, y0) * across
            let lower = texel(x0, y1) * (1 - across) + texel(x1, y1) * across
            return (upper * (1 - down) + lower * down) / 255
        }
    }

    private let levels: [Level]

    public static func accepts(width: Int, height: Int) -> Bool {
        (1...2048).contains(width) && (1...2048).contains(height) && width * height <= 1_048_576
    }

    public init?(width: Int, height: Int, bgra: [UInt8]) {
        guard Self.accepts(width: width, height: height), bgra.count == width * height * 4 else { return nil }
        var image = Level(width: width, height: height, bgra: bgra)
        var levels = [image]
        while image.width > 1 || image.height > 1 {
            image = image.reduced()
            levels.append(image)
        }
        self.levels = levels
    }

    private func validSheet(_ extra: F4) -> Bool {
        extra.y >= 1 && extra.y <= 64 && extra.y.rounded() == extra.y &&
            extra.z >= 1 && extra.z <= 64 && extra.z.rounded() == extra.z
    }

    private func aligned(_ level: Int, _ extra: F4) -> Int {
        var index = min(max(0, level), levels.count - 1)
        while index > 0 {
            let x = extra.y == 1 || levels[0].width % (Int(extra.y) << index) == 0
            let y = extra.z == 1 || levels[0].height % (Int(extra.z) << index) == 0
            if x && y { break }
            index -= 1
        }
        return index
    }

    func level(dx: SIMD2<Float>, dy: SIMD2<Float>, extra: F4) -> Int {
        guard validSheet(extra), dx.x.isFinite, dx.y.isFinite, dy.x.isFinite, dy.y.isFinite else { return 0 }
        let size = SIMD2(Float(levels[0].width) / extra.y, Float(levels[0].height) / extra.z)
        let x = dx * size, y = dy * size
        let square = max((x * x).sum(), (y * y).sum())
        guard square > 1 else { return 0 }
        let lod = min(Float(levels.count - 1), log2(square) * 0.5)
        return aligned(Int(lod.rounded()), extra)
    }

    static func encoded(_ value: Float) -> Float {
        value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    func sample(_ uv: SIMD2<Float>, extra: F4, color: F4, level: Int = 0, linear: Bool = false) -> F4 {
        guard uv.x.isFinite, uv.y.isFinite, validSheet(extra), extra.x >= 0, extra.x < extra.y * extra.z,
              color.x.isFinite, color.y.isFinite, color.z.isFinite, color.w.isFinite, color.w > 0 else { return .zero }
        let image = levels[aligned(level, extra)]
        let sheet = SIMD2(extra.y, extra.z)
        let place = SIMD2(uv.x.clamped(0...1), uv.y.clamped(0...1))
        func cell(_ frame: Float) -> F4 {
            let row = (frame / extra.y).rounded(.down)
            return image.sample((place + SIMD2(frame - row * extra.y, row)) / sheet)
        }
        let frame = extra.x.rounded(.down), blend = extra.x - frame
        var t = cell(frame)
        if blend > 0 {
            let next = frame + 1 < extra.y * extra.z ? frame + 1 : 0
            t = t * (1 - blend) + cell(next) * blend
        }
        guard t.w > 0 else { return .zero }
        let alpha = min(1, t.w * min(1, color.w))
        func channel(_ c: Float, _ tint: Float) -> Float {
            let value = min(1, c / max(t.w, 1e-4))
            if !linear && tint == 1 { return value * alpha }
            let light = SceneLight3D.linear(value) * max(0, tint)
            return min(1, (linear ? light : Self.encoded(light)) * alpha)
        }
        return F4(channel(t.x, color.x), channel(t.y, color.y), channel(t.z, color.z), alpha)
    }
}
