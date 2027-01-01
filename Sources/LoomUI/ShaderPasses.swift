import LoomCore

extension LoomRustReader {
    mutating func shaderParts() -> (passes: [LoomShaderPass], instances: [LoomShaderInstance]?)? {
        guard let passes = items(minimum: 12, { $0.shaderPass() }), let kind = byte() else { return nil }
        switch kind {
        case 0: return (passes, nil)
        case 1: return items(minimum: 9) { $0.shaderInstance() }.map { (passes, $0) }
        case 2: return (passes, [])
        default: return nil
        }
    }

    private mutating func shaderPass() -> LoomShaderPass? {
        guard let name = text(), let scale = singles(2) else { return nil }
        guard name.isEmpty else {
            return LoomShaderPass(name: name, radius: 0, scale: scale[0], scaleY: scale[1])
        }
        guard let radius = singles(2), let within = singles(4), let flags = count() else { return nil }
        return LoomShaderPass(name: nil, radius: radius[0], radiusY: radius[1], scale: scale[0], scaleY: scale[1], extendsEdges: flags & 1 != 0,
                              within: flags & 4 != 0 ? SIMD4(within) : nil, linearLight: flags & 2 != 0)
    }

    private mutating func shaderInstance() -> LoomShaderInstance? {
        guard let cell = count(), let isGlyph = flag(), let glyph = text() else { return nil }
        return LoomShaderInstance(cell: cell, glyph: isGlyph ? glyph : nil)
    }

    private mutating func singles(_ count: Int) -> [Float]? {
        var values: [Float] = []
        values.reserveCapacity(count)
        for _ in 0 ..< count {
            guard let bits = integer(4) else { return nil }
            values.append(Float(bitPattern: UInt32(bits)))
        }
        return values
    }
}
