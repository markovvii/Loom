import CLoomBridge
import Foundation
import LoomCore

struct LoomGlyphAtlas {
    let image: CGImage
    let glyphs: [LoomTextMorphLetter]
    let cells: [LoomTextMorphCell]
    let at: CGPoint

    static let side = 4096

    static func supports(_ box: TextBox) -> Bool {
        guard box.key.host == nil else { return box.hostSplitsLetters }
        return box.spoilers.isEmpty && box.images.isEmpty && box.backgrounds.isEmpty && box.quotes.isEmpty && box.emojis.isEmpty
            && !box.underlined && !box.key.strike && box.legacyStrikes.isEmpty && !box.lines.isEmpty
    }

    enum BuildResult {
        case atlas(LoomGlyphAtlas)
        case empty
        case failed
    }

    static func make(box: TextBox, color: CGColor, bounds: CGRect, scale rawScale: CGFloat, inset: Insets, align: Align, space: CGColorSpace, limit: Int, range: NSRange? = nil) -> LoomGlyphAtlas? {
        if case .atlas(let atlas) = makeResult(box: box, color: color, bounds: bounds, scale: rawScale, inset: inset, align: align, space: space, limit: limit, range: range) {
            return atlas
        }
        return nil
    }

    static func makeResult(box: TextBox, color: CGColor, bounds: CGRect, scale rawScale: CGFloat, inset: Insets, align: Align, space: CGColorSpace, limit: Int, range: NSRange? = nil) -> BuildResult {
        guard supports(box) else { return .failed }
        let hosted = box.key.host != nil
        let scale = max(1, rawScale)
        let at = TextLayer.origin(box, bounds: bounds, inset: inset, align: align)
        let smooth = box.smoothFonts(at: scale)
        guard let probe = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: LoomBitmap.bgra) else { return .failed }
        probe.textMatrix = .identity
        guard let plan = LoomTextAtlasPlan(lines: box.lines.map(\.characterRange), origins: box.origins, text: box.string, range: range, at: at, scale: scale,
                                           smooth: smooth, limit: limit, side: Self.side,
                                           runs: { box.lines[$0].glyphRuns },
                                           style: { style(font: $0.font, ink: LoomCoreTextBackend.ink($0.attributes)) },
                                           bounds: { run, glyphs in
                                               probe.textPosition = .zero
                                               return run.imageBounds(of: glyphs, in: probe)
                                           }) else { return .failed }
        guard !plan.clusters.isEmpty else { return .empty }
        guard let bitmap = LoomBitmap(width: plan.width, height: plan.height, space: space) else { return .failed }
        let ctx = bitmap.context
        ctx.translateBy(x: 0, y: CGFloat(plan.height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.configureGlyphs(smooth: smooth)
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        let h = box.size.height
        for c in plan.clusters {
            let o = box.origins[c.line]
            ctx.saveGState()
            ctx.clip(to: c.clip)
            ctx.translateBy(x: c.shift.x, y: c.shift.y)
            ctx.scaleBy(x: scale, y: scale)
            if hosted {
                ctx.translateBy(x: at.x, y: at.y)
                ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                box.drawHostRun(c.run, at: o, range: CFRange(location: c.glyphs.lowerBound, length: c.glyphs.count), in: ctx)
            } else {
                ctx.translateBy(x: at.x, y: at.y + h)
                ctx.scaleBy(x: 1, y: -1)
                ctx.textMatrix = .identity
                c.run.draw(in: ctx, at: CGPoint(x: o.x, y: h - o.y), glyphs: c.glyphs)
            }
            ctx.restoreGState()
        }
        guard let image = bitmap.makeImage() else { return .failed }
        return .atlas(LoomGlyphAtlas(image: image, glyphs: plan.glyphs, cells: plan.cells, at: at))
    }

    private static func style(font: LoomFont?, ink: Any?) -> Int {
        var hash = 0
        if let font { hash = Int(bitPattern: UInt(CFHash(font))) }
        if let ink {
            hash = hash &* 31 &+ Int(bitPattern: UInt(CFHash(ink as CFTypeRef)))
            hash = hash &* 31 &+ (LoomCoreTextBackend.color(ink)?.components ?? []).hashValue
        }
        return hash
    }
}

struct LoomGlyphAtlasLayout {
    let glyphs: [String: Int]
    let outlines: [(path: CGPath, rect: CGRect)]
    private let lines: [LoomShapedLine]
    private let grid: LoomGlyphGrid
    let placements: [LoomGlyphCell]

    var pixelWidth: Int { grid.width }
    var pixelHeight: Int { grid.height }
    var columns: Int { grid.columns }
    var cellPixels: (width: Int, height: Int) { (grid.cell_width, grid.cell_height) }

    private static func path(_ glyph: String, font: LoomFont) -> CGPath {
        let label = LoomCoreTextBackend.Label(glyph, font: font)
        let advance = label.size.width
        let path = CGMutablePath()
        for run in label.line.glyphRuns {
            let count = run.glyphCount
            guard count > 0, let runFont = run.font else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            run.read(&glyphs, &positions)
            for i in 0..<count {
                if let outline = runFont.outline(of: glyphs[i]) {
                    path.addPath(outline, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: positions[i].x - advance / 2, ty: -positions[i].y))
                }
            }
        }
        return path
    }

    init?(outlines glyphs: [String], font: LoomFont, scale: CGFloat) {
        self.init(glyphs, font: font, scale: scale, outline: true)
    }

    init?(glyphs: [String], font: LoomFont, scale: CGFloat) {
        self.init(glyphs, font: font, scale: scale, outline: false)
    }

    private init?(_ glyphs: [String], font: LoomFont, scale: CGFloat, outline: Bool) {
        guard !glyphs.isEmpty else { return nil }
        var paths: [CGPath] = [], lines: [LoomShapedLine] = []
        let input = glyphs.map { glyph in
            var metric = LoomGlyphMeasure()
            let ink: CGRect
            if outline {
                let path = Self.path(glyph, font: font)
                paths.append(path)
                ink = path.isEmpty ? .null : path.boundingBoxOfPath
            } else {
                let line = LoomCoreTextBackend.line(glyph, font: font, ink: .white)
                lines.append(line)
                let metrics = line.metrics
                metric.advance = metrics.width
                metric.ascent = metrics.ascent
                metric.descent = metrics.descent
                ink = line.imageBounds
            }
            if !ink.isNull {
                metric.has_ink = 1
                metric.x = ink.minX
                metric.y = ink.minY
                metric.width = ink.width
                metric.height = ink.height
            }
            return metric
        }
        var cells = [LoomGlyphCell](repeating: LoomGlyphCell(), count: input.count)
        let grid = loom_shader_glyph_plan(input, input.count, outline, scale, &cells, input.count)
        guard grid.count > 0 else { return nil }
        cells.removeLast(input.count - grid.count)
        self.grid = grid
        placements = cells
        self.glyphs = Dictionary(cells.indices.lazy.map { (glyphs[cells[$0].source], $0) }, uniquingKeysWith: { $1 })
        self.lines = lines
        outlines = outline ? cells.map { cell in
            let r = cell.rect
            return (paths[cell.source], CGRect(x: r.0, y: r.1, width: r.2, height: r.3))
        } : []
    }

    func render() -> CGImage? {
        guard let ctx = LoomRasterSpace.context(width: pixelWidth, height: pixelHeight) else { return nil }
        let scale = CGFloat(grid.scale)
        if !outlines.isEmpty {
            ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            for (cell, outline) in zip(placements, outlines) {
                ctx.saveGState()
                ctx.translateBy(x: CGFloat(cell.x), y: CGFloat(cell.y))
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -outline.rect.minX, y: -outline.rect.minY)
                ctx.addPath(outline.path)
                ctx.fillPath()
                ctx.restoreGState()
            }
            return ctx.makeImage()
        }
        ctx.setShouldSmoothFonts(false)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.textMatrix = .identity
        ctx.scaleBy(x: scale, y: scale)
        for (cell, line) in zip(placements, lines) {
            ctx.textPosition = CGPoint(x: CGFloat(cell.x) / scale, y: CGFloat(pixelHeight - cell.y) / scale)
            line.draw(in: ctx)
        }
        return ctx.makeImage()
    }
}
