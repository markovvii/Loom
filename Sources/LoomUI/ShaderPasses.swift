import LoomCore

extension LoomRustReader {
    mutating func shaderParts() -> (passes: [LoomShaderPass], instances: [LoomShaderInstance]?)? {
        guard let passes = items(minimum: 12, { $0.shaderPass() }), let kind = byte() else { return nil }
        switch kind {
        case 0: return (passes, nil)
        case 1: return items(minimum: 5) { $0.shaderInstance() }.map { (passes, $0) }
        case 2: return (passes, [])
        default: return nil
        }
    }

    private mutating func shaderPass() -> LoomShaderPass? {
        guard let name = text(), let sx = single(), let sy = single() else { return nil }
        if !name.isEmpty { return LoomShaderPass(name: name, radius: 0, scale: sx, scaleY: sy) }
        guard let rx = single(), let ry = single(), let x = single(), let y = single(),
              let width = single(), let height = single(), let flags = count() else { return nil }
        return LoomShaderPass(name: nil, radius: rx, radiusY: ry, scale: sx, scaleY: sy, extendsEdges: flags & 1 != 0,
                              within: flags & 4 != 0 ? SIMD4(x, y, width, height) : nil, linearLight: flags & 2 != 0)
    }

    private mutating func shaderInstance() -> LoomShaderInstance? {
        guard let isGlyph = flag() else { return nil }
        return isGlyph ? text().map(LoomShaderInstance.glyph) : count().map(LoomShaderInstance.cell)
    }

    private mutating func single() -> Float? {
        integer(4).map { Float(bitPattern: UInt32($0)) }
    }
}
