import Foundation
import LoomGeometry

struct LoomGlyphOutline<Path> {
    let glyph: String
    let path: Path
    let rect: CGRect
    let width: Int
    let height: Int

    init?(glyph: String, path: Path, bounds: CGRect, scale: CGFloat) {
        guard scale.isFinite, scale > 0 else { return nil }
        let ink = bounds.insetBy(dx: -2 / scale, dy: -2 / scale)
        rect = CGRect(x: floor(ink.minX * scale) / scale, y: floor(ink.minY * scale) / scale,
                      width: ceil(ink.width * scale + 1) / scale, height: ceil(ink.height * scale + 1) / scale)
        guard Float(rect.midX).isFinite, Float(rect.midY).isFinite,
              let w = Int(exactly: (rect.width * scale).rounded()),
              let h = Int(exactly: (rect.height * scale).rounded()) else { return nil }
        width = max(1, w)
        height = max(1, h)
        self.glyph = glyph
        self.path = path
    }
}

struct LoomGlyphAtlasPlan<Line, Path> {
    let glyphs: [String]
    let lines: [Line]
    let outlines: [LoomGlyphOutline<Path>]
    let columns: Int
    let rows: Int
    let cellPixels: (width: Int, height: Int)
    let originPixels: (x: Int, y: Int)
    let scale: CGFloat

    var pixelWidth: Int { columns * cellPixels.width }
    var pixelHeight: Int { rows * cellPixels.height }

    private static func grid(count: Int, width: Int, height: Int) -> (columns: Int, rows: Int)? {
        let limit = LoomTexturePixels.shaderSideLimit
        guard count > 0, (1...limit).contains(width), (1...limit).contains(height) else { return nil }
        let columns = min(count, limit / width, 16)
        let rows = 1 + (count - 1) / columns
        guard rows <= limit / height,
              LoomTexturePixels.validShaderSize(columns * width, rows * height) else { return nil }
        return (columns, rows)
    }

    init?(outlines glyphs: [String], scale rawScale: CGFloat, makeOutline: (String, CGFloat) -> LoomGlyphOutline<Path>?) {
        guard !glyphs.isEmpty, rawScale.isFinite else { return nil }
        let scale = max(1, min(4, rawScale))
        let cells = glyphs.compactMap { makeOutline($0, scale) }
        guard !cells.isEmpty else { return nil }
        var width = 1, height = 1
        for cell in cells {
            width = max(width, cell.width)
            height = max(height, cell.height)
        }
        guard width <= LoomTexturePixels.shaderSideLimit - 2, height <= LoomTexturePixels.shaderSideLimit - 2,
              let grid = Self.grid(count: cells.count, width: width + 2, height: height + 2) else { return nil }
        self.glyphs = cells.map(\.glyph)
        lines = []
        outlines = cells
        columns = grid.columns
        rows = grid.rows
        cellPixels = (width + 2, height + 2)
        originPixels = (1, 1)
        self.scale = scale
    }

    init?(glyphs: [String], scale rawScale: CGFloat,
          measure: (String) -> (line: Line, advance: CGFloat, ascent: CGFloat, descent: CGFloat, ink: CGRect)) {
        guard !glyphs.isEmpty, rawScale.isFinite else { return nil }
        let scale = max(1, min(4, rawScale))
        var minX: CGFloat = 0, maxX: CGFloat = 0, minY: CGFloat = 0, maxY: CGFloat = 0
        var lines: [Line] = []
        lines.reserveCapacity(glyphs.count)
        for glyph in glyphs {
            let (line, advance, ascent, descent, ink) = measure(glyph)
            guard advance.isFinite, ascent.isFinite, descent.isFinite,
                  ink.isNull || (ink.minX.isFinite && ink.minY.isFinite && ink.maxX.isFinite && ink.maxY.isFinite) else { return nil }
            minX = min(minX, ink.isNull ? 0 : ink.minX)
            maxX = max(maxX, advance, ink.isNull ? 0 : ink.maxX)
            minY = min(minY, -descent, ink.isNull ? 0 : ink.minY)
            maxY = max(maxY, ascent, ink.isNull ? 0 : ink.maxY)
            lines.append(line)
        }
        let pad: CGFloat = 1
        guard let left = Int(exactly: ((-minX + pad) * scale).rounded(.up)),
              let top = Int(exactly: ((maxY + pad) * scale).rounded(.up)),
              let right = Int(exactly: ((maxX + pad) * scale).rounded(.up)),
              let bottom = Int(exactly: ((-minY + pad) * scale).rounded(.up)),
              max(left, right, top, bottom) <= LoomTexturePixels.shaderSideLimit,
              let grid = Self.grid(count: glyphs.count, width: left + right, height: top + bottom) else { return nil }
        self.glyphs = glyphs
        self.lines = lines
        outlines = []
        columns = grid.columns
        rows = grid.rows
        cellPixels = (left + right, top + bottom)
        originPixels = (left, top)
        self.scale = scale
    }

    func cells() -> (byGlyph: [String: LoomAtlasCell], ordered: [LoomAtlasCell]) {
        let w = Float(pixelWidth), h = Float(pixelHeight)
        if !outlines.isEmpty {
            var byGlyph: [String: LoomAtlasCell] = [:]
            var ordered: [LoomAtlasCell] = []
            for (i, outline) in outlines.enumerated() {
                let x = (i % columns) * cellPixels.width + originPixels.x, y = (i / columns) * cellPixels.height + originPixels.y
                let cell = LoomAtlasCell(uv: [Float(x) / w, Float(y) / h, Float(outline.width) / w, Float(outline.height) / h],
                                         size: (Float(outline.rect.width), Float(outline.rect.height)),
                                         offset: (Float(outline.rect.midX), Float(outline.rect.midY)))
                byGlyph[outline.glyph] = cell
                ordered.append(cell)
            }
            return (byGlyph, ordered)
        }
        let size = (Float(cellPixels.width) / Float(scale), Float(cellPixels.height) / Float(scale))
        let offset = (size.0 / 2 - Float(originPixels.x) / Float(scale), size.1 / 2 - Float(originPixels.y) / Float(scale))
        var byGlyph: [String: LoomAtlasCell] = [:]
        var ordered: [LoomAtlasCell] = []
        for (i, glyph) in glyphs.enumerated() {
            let c = i % columns, r = i / columns
            let cell = LoomAtlasCell(uv: [Float(c * cellPixels.width) / w, Float(r * cellPixels.height) / h, Float(cellPixels.width) / w, Float(cellPixels.height) / h], size: size, offset: offset)
            byGlyph[glyph] = cell
            ordered.append(cell)
        }
        return (byGlyph, ordered)
    }
}
