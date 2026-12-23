import Foundation
import LoomSIMD

struct AsciiImage3D {
    let frame: AsciiInput3D
    let atlas: AsciiMasks3D
    let coarse: [AsciiCell3D]
    let fine: AsciiMasks3D?
    let detail: [AsciiCell3D]

    private func quantize(_ color: F3) -> F3 {
        guard frame.config.levels >= 2 else { return color }
        let steps = Float(frame.config.levels - 1)
        func level(_ x: Float) -> Float { (x * steps).rounded() / steps }
        return F3(level(color.x), level(color.y), level(color.z))
    }

    private func background(_ u: Float, _ v: Float) -> F3 {
        let px = max(0, u - 0.5), py = max(0, v - 0.5)
        let x = Int(px), y = Int(py)
        let left = y * frame.cols, bottom = min(y + 1, frame.rows - 1) * frame.cols
        let right = min(x + 1, frame.cols - 1)
        let dx = px - Float(x), dy = py - Float(y)
        let a = coarse[left + x].paper * (1 - dx) + coarse[left + right].paper * dx
        let b = coarse[bottom + x].paper * (1 - dx) + coarse[bottom + right].paper * dx
        return a * (1 - dy) + b * dy
    }

    private func plain(_ uv: SIMD2<Float>) -> F3 {
        let x = min(frame.width - 1, Int(uv.x * Float(frame.width)))
        let y = min(frame.height - 1, Int(uv.y * Float(frame.height)))
        let index = Int(frame.info[y * frame.width + x].z)
        return frame.sample(uv) * frame.sets[index].x
    }

    private func subcell(_ atlas: AsciiMasks3D, _ start: Int, x: Int, y: Int, col: Int, row: Int) -> F3 {
        let level = frame.fineLevel
        let w = max(1, frame.cellWidth / level), h = max(1, frame.cellHeight / level)
        let sx = min(x / w, (col + 1) * level - 1), sy = min(y / h, (row + 1) * level - 1)
        let cell = detail[start + (sy - row * level) * level + sx - col * level]
        let alpha = atlas.coverage(cell.glyph, min(x - sx * w, w - 1), min(y - sy * h, h - 1))
        return quantize(cell.paper) * (1 - alpha) + quantize(cell.ink) * alpha
    }

    func compose(width: Int, height: Int, pixels: inout [UInt8]) {
        let count = width * height * 4
        if pixels.count != count { pixels = [UInt8](repeating: 255, count: count) }
        let cw = frame.cellWidth, ch = frame.cellHeight
        let crisp = frame.config.crisp
        let grid = SIMD2(Float(frame.cols * cw), Float(frame.rows * ch))
        let vignette = frame.config.vignette * 0.225
        let block = frame.fineLevel * frame.fineLevel
        var start = 0
        func byte(_ value: Float) -> UInt8 { UInt8(value > 0 ? (min(value, 1) * 255).rounded(.toNearestOrEven) : 0) }
        for (index, cell) in coarse.enumerated() {
            let col = index % frame.cols, row = index / frame.cols
            let x0 = col * cw, y0 = row * ch
            let center = SIMD2(Float(x0) + Float(cw) * 0.5, Float(y0) + Float(ch) * 0.5)
            let ink = quantize(cell.ink), paper = quantize(cell.paper)
            for y in y0..<min(y0 + ch, height) {
                for x in x0..<min(x0 + cw, width) {
                    let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                    var color: F3
                    if cell.mode == 1 {
                        color = plain(p / grid)
                    } else if cell.mode == 0.5, let fine, start + block <= detail.count {
                        color = subcell(fine, start, x: x, y: y, col: col, row: row)
                    } else {
                        let alpha = atlas.coverage(cell.glyph, x - x0, y - y0)
                        let base = crisp ? paper : quantize(background(p.x / Float(cw), p.y / Float(ch)))
                        color = base * (1 - alpha) + ink * alpha
                    }
                    if vignette > 0 {
                        let q = (crisp ? center : p) / SIMD2(Float(width), Float(height)) * 2 - 1
                        color *= 1 - vignette * (q.x * q.x + q.y * q.y)
                    }
                    let offset = (y * width + x) * 4
                    pixels[offset] = byte(color.x)
                    pixels[offset + 1] = byte(color.y)
                    pixels[offset + 2] = byte(color.z)
                }
            }
            if cell.mode == 0.5 { start += block }
        }
    }
}
