import Foundation
import LoomSIMD

struct AsciiGrid3D {
    static let maxFineCells = 4096
    static let maxFineHeight: Float = 28
    static let maxFineRects = 8

    let cellPixels: SIMD2<Int>
    let grid: SIMD2<Int>
    let sceneSize: SIMD2<Int>
    var gridPixels: SIMD2<Int> { grid &* cellPixels }
    var cellBytes: Int { grid.x * grid.y * 8 }

    static func cellPixels(_ config: Ascii3DConfig, scale: Float) -> SIMD2<Int> {
        SIMD2(max(2, Int((config.cell.x * scale).rounded())), max(2, Int((config.cell.y * scale).rounded())))
    }

    init(drawable: SIMD2<Int>, scale: Float, config: Ascii3DConfig, budget: Int, bytesPerPixel: Int) {
        let cellPx = Self.cellPixels(config, scale: scale)
        let cols = (drawable.x + cellPx.x - 1) / cellPx.x, rows = (drawable.y + cellPx.y - 1) / cellPx.y
        var sw = cols * AsciiCells3D.samplesX, sh = rows * AsciiCells3D.samplesY
        let gridPixels = SIMD2(cols * cellPx.x, rows * cellPx.y)
        sw = min(sw, gridPixels.x)
        sh = min(sh, gridPixels.y)
        let perPixel = bytesPerPixel
        let cellBytes = cols * rows * 8
        let available = max(1 << 18, budget - cellBytes - 64 * cellPx.x * cellPx.y)
        if sw * sh * perPixel > available {
            let k = (Double(available) / Double(sw * sh * perPixel)).squareRoot()
            sw = max(cols, Int(Double(sw) * k))
            sh = max(rows, Int(Double(sh) * k))
        }
        sw = min(sw, 16_384)
        sh = min(sh, 16_384)
        cellPixels = cellPx
        grid = SIMD2(cols, rows)
        sceneSize = SIMD2(sw, sh)
    }

    static func desktop(drawable: SIMD2<Int>, scale: Float, config: Ascii3DConfig, budget: Int) -> AsciiGrid3D {
        let bytesPerPixel = 26
        let maxScale = 256 / max(config.cell.x, config.cell.y)
        var scale = min(maxScale, scale)
        while true {
            let layout = AsciiGrid3D(drawable: drawable, scale: scale, config: config, budget: budget, bytesPerPixel: bytesPerPixel)
            let count = layout.grid.x * layout.grid.y
            let least = count * bytesPerPixel + layout.cellBytes
            if least <= budget || scale == maxScale { return layout }
            scale = min(maxScale, max(scale + 0.125, scale * (Float(least) / Float(budget)).squareRoot()))
        }
    }

    static func projection(gridPixels: SIMD2<Int>, view: SIMD2<Int>) -> M4 {
        let sx = Float(view.x) / Float(max(1, gridPixels.x)), sy = Float(view.y) / Float(max(1, gridPixels.y))
        var m = M4(diagonal: F4(sx, sy, 1, 1))
        m.columns.3 = F4(sx - 1, 1 - sy, 0, 1)
        return m
    }

    static func fineCellRects(cellPixels: SIMD2<Int>, grid: SIMD2<Int>, _ rects: [SIMD4<Float>], target: SIMD2<Int>) -> [SIMD4<Float>] {
        guard !rects.isEmpty, cellPixels.x >= 4, cellPixels.y >= 4, grid.x > 0, grid.y > 0 else { return [] }
        let cols = Float(grid.x), rows = Float(grid.y)
        let scale = SIMD2<Float>(Float(target.x) / Float(cellPixels.x), Float(target.y) / Float(cellPixels.y))
        var out: [SIMD4<Float>] = []
        var area: Float = 0
        for r in rects.prefix(32) {
            guard r.x.isFinite, r.y.isFinite, r.z.isFinite, r.w.isFinite, r.z > r.x, r.w > r.y else { continue }
            let height = (r.w - r.y) * scale.y
            guard height > 0, height <= Self.maxFineHeight else { continue }
            let lo = SIMD2(r.x, r.y) * scale - 1, hi = SIMD2(r.z, r.w) * scale + 1
            let x0 = max(0, lo.x.rounded(.down)), y0 = max(0, lo.y.rounded(.down))
            let x1 = min(cols, hi.x.rounded(.up)), y1 = min(rows, hi.y.rounded(.up))
            guard x1 > x0, y1 > y0 else { continue }
            let next = (x1 - x0) * (y1 - y0)
            guard area + next <= Float(Self.maxFineCells), out.count < Self.maxFineRects else { continue }
            area += next
            out.append(SIMD4(x0, y0, x1, y1))
        }
        return out
    }
}

extension Scene3DModel {
    func asciiDetailRects(_ viewProj: M4) -> ([SIMD4<Float>], Int) {
        var rects: [SIMD4<Float>] = []
        var level = 2
        for n in nodes where n.hasBounds && n.shown && (n.asciiStyle == AsciiNodeStyle.heroDetail.rawValue || n.asciiStyle == AsciiNodeStyle.standardDetail.rawValue) {
            var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
            var visible = true
            for corner in 0 ..< 8 {
                let p = F3(corner & 1 == 0 ? n.lo.x : n.hi.x, corner & 2 == 0 ? n.lo.y : n.hi.y, corner & 4 == 0 ? n.lo.z : n.hi.z)
                let c = viewProj * F4(p, 1)
                guard c.w > 1e-3 else { visible = false; break }
                let uv = SIMD2<Float>((c.x / c.w + 1) / 2, (1 - c.y / c.w) / 2)
                lo = simd_min(lo, uv)
                hi = simd_max(hi, uv)
            }
            guard visible, hi.x > 0, hi.y > 0, lo.x < 1, lo.y < 1 else { continue }
            rects.append(SIMD4(lo.x, lo.y, hi.x, hi.y))
            level = max(level, Int(n.asciiDetail))
            if rects.count >= 32 { break }
        }
        return (rects, level)
    }
}
