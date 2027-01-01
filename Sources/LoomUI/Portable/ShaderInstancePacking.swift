import LoomCore

struct LoomShaderInstance: Equatable {
    let cell: Int
    var glyph: String?
}

@_spi(LoomDesktop) public struct LoomAtlasCell: Equatable {
    public var uv: [Float]
    public var size: (Float, Float)
    public var offset: (Float, Float)

    public init(uv: [Float], size: (Float, Float), offset: (Float, Float)) {
        self.uv = uv
        self.size = size
        self.offset = offset
    }

    public static func == (a: LoomAtlasCell, b: LoomAtlasCell) -> Bool {
        a.uv == b.uv && a.size == b.size && a.offset == b.offset
    }

    var floats: [Float] { uv + [size.0, size.1, offset.0, offset.1] }
}

@_spi(LoomDesktop) public class LoomShaderAtlas {
    public final var glyphCells: [String: LoomAtlasCell] = [:]
    public final var orderedCells: [LoomAtlasCell] = []

    public init() {}

    public final func cell(index: Int, glyph: String?) -> LoomAtlasCell? {
        if let glyph { return glyphCells[glyph] }
        return orderedCells.indices.contains(index) ? orderedCells[index] : nil
    }
}
