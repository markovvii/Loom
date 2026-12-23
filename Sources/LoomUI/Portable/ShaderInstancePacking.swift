import LoomCore

typealias LoomShaderInstance = LoomShaderInstanceSpec

struct LoomAtlasCell: Equatable {
    var uv: [Float]
    var size: (Float, Float)
    var offset: (Float, Float)

    static func == (a: LoomAtlasCell, b: LoomAtlasCell) -> Bool {
        a.uv == b.uv && a.size == b.size && a.offset == b.offset
    }
}

class LoomShaderAtlas {
    final var columns = 1
    final var rows = 1
    final var glyphCells: [String: LoomAtlasCell] = [:]
    final var orderedCells: [LoomAtlasCell] = []

    final func cell(index: Int, glyph: String?) -> LoomAtlasCell? {
        if let glyph { return glyphCells[glyph] }
        if !orderedCells.isEmpty { return index < orderedCells.count ? orderedCells[index] : nil }
        guard columns > 1 || rows > 1 else { return nil }
        let c = index % columns, r = (index / columns) % rows
        let w = 1 / Float(columns), h = 1 / Float(rows)
        return LoomAtlasCell(uv: [Float(c) * w, Float(r) * h, w, h], size: (0, 0), offset: (0, 0))
    }
}

extension LoomShaderInstance {
    static func pack(_ instances: [LoomShaderInstance], shown: [[Float]], atlas: LoomShaderAtlas?) -> [Float] {
        var out = [Float]()
        out.reserveCapacity(instances.count * floatsPerInstance)
        for (i, instance) in instances.enumerated() {
            let v = i < shown.count ? shown[i] : instance.values
            var x = v[0], y = v[1], w = v[2], h = v[3]
            var rect: [Float] = [0, 0, 1, 1]
            var box: [Float] = [0, 0, 0, 0]
            if let atlas, let cell = atlas.cell(index: instance.cell, glyph: instance.glyph) {
                rect = cell.uv
                box = [cell.offset.0 - cell.size.0 / 2, cell.offset.1 - cell.size.1 / 2, cell.size.0, cell.size.1]
                if w == 0 && h == 0 {
                    w = cell.size.0
                    h = cell.size.1
                    x += cell.offset.0
                    y += cell.offset.1
                }
            }
            out.append(x)
            out.append(y)
            out.append(w)
            out.append(h)
            out.append(v[4])
            out.append(v[5] * .pi / 180)
            out.append(max(0, min(1, v[6])))
            out.append(Float(instance.cell))
            out.append(contentsOf: rect)
            out.append(contentsOf: v[7..<11])
            out.append(contentsOf: box)
        }
        return out
    }
}
