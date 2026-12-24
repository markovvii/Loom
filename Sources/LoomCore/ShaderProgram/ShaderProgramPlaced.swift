import Foundation

public enum LoomPlacedSprites {
    public static func draw(fragment: LoomShaderMachine, placer: LoomShaderMachine, count: Int, size: SIMD2<Float>, width: Int, height: Int,
                            time: Float, arguments: [SIMD4<Float>], into color: inout [SIMD4<Float>]) {
        guard size.x > 0, size.y > 0, width > 0, height > 0, color.count == width * height else { return }
        let scale = SIMD2(Float(width) / size.x, Float(height) / size.y)
        for machine in [fragment, placer] {
            machine.set(.size, SIMD4(size.x, size.y, 0, 0))
            machine.set(.targetSize, SIMD4(size.x, size.y, 0, 0))
            machine.set(.scale, SIMD4(scale.x, 0, 0, 0))
            machine.set(.time, SIMD4(time, 0, 0, 0))
            for (i, v) in arguments.prefix(8).enumerated() { machine.setArgument(i, v) }
        }
        placer.set(.instanceOpacity, SIMD4(1, 0, 0, 0))
        placer.set(.instanceCellRect, SIMD4(0, 0, 1, 1))
        fragment.set(.instanceCellRect, SIMD4(0, 0, 1, 1))
        let lanes = LoomShaderMachine.lanes
        for start in stride(from: 0, to: count, by: lanes) {
            let ready = min(lanes, count - start)
            for lane in 0 ..< ready { placer.set(.instanceIndex, lane: lane, SIMD4(Float(start + lane), 0, 0, 0)) }
            placer.run(lanes: ready)
            for lane in 0 ..< ready {
                draw(fragment, placer.placed(lane), index: start + lane, scale: scale, width: width, height: height, into: &color)
            }
        }
    }

    private static func draw(_ fragment: LoomShaderMachine, _ p: [Float], index: Int, scale: SIMD2<Float>, width: Int, height: Int, into color: inout [SIMD4<Float>]) {
        guard p.count == 16, p.allSatisfy(\.isFinite), p[12] > 0, p[2] > 0 else { return }
        let center = SIMD2(p[0], p[1]), side = p[2], turn = SIMD2(cos(p[3]), sin(p[3]))
        let reach = side * 0.5 * (abs(turn.x) + abs(turn.y))
        let x0 = max(0, Int(((center.x - reach) * scale.x).rounded(.down))), x1 = min(width, Int(((center.x + reach) * scale.x).rounded(.up)))
        let y0 = max(0, Int(((center.y - reach) * scale.y).rounded(.down))), y1 = min(height, Int(((center.y + reach) * scale.y).rounded(.up)))
        guard x0 < x1, y0 < y1 else { return }
        fragment.set(.instanceOpacity, SIMD4(min(p[12], 1), 0, 0, 0))
        fragment.set(.instanceCell, SIMD4(p[13], 0, 0, 0))
        fragment.set(.instanceIndex, SIMD4(Float(index), 0, 0, 0))
        fragment.set(.instanceArgs, SIMD4(p[4], p[5], p[6], p[7]))
        fragment.set(.instanceCellBox, SIMD4(p[8], p[9], p[10], p[11]))
        var px = SIMD16<Float>(), py = px, ux = px, uy = px
        var pixels = [Int](repeating: 0, count: LoomShaderMachine.lanes), ready = 0
        func blend() {
            fragment.set(.position, px, py)
            fragment.set(.instanceUV, ux, uy)
            fragment.set(.instanceCellUV, ux, uy)
            fragment.run(lanes: ready)
            for lane in 0 ..< ready {
                let v = fragment.color(lane)
                guard v.x.isFinite, v.y.isFinite, v.z.isFinite, v.w.isFinite else { continue }
                let src = SIMD4(max(v.x, 0), max(v.y, 0), max(v.z, 0), min(max(v.w, 0), 1)), at = pixels[lane]
                color[at] = src + color[at] * (1 - src.w)
            }
            ready = 0
        }
        for y in y0 ..< y1 {
            for x in x0 ..< x1 {
                let point = SIMD2((Float(x) + 0.5) / scale.x, (Float(y) + 0.5) / scale.y), d = point - center
                let uv = SIMD2(d.x * turn.x + d.y * turn.y, d.y * turn.x - d.x * turn.y) / side + 0.5
                guard uv.x >= 0, uv.x <= 1, uv.y >= 0, uv.y <= 1 else { continue }
                (px[ready], py[ready], ux[ready], uy[ready]) = (point.x, point.y, uv.x, uv.y)
                pixels[ready] = y * width + x
                ready += 1
                if ready == pixels.count { blend() }
            }
        }
        if ready > 0 { blend() }
    }
}
