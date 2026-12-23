import Foundation
import LoomSIMD

struct AsciiMasks3D {
    let slot: SIMD2<Int>
    let key: Ascii3DConfig.GlyphKey
    let glyphs: AsciiGlyphSet
    private let alpha: [UInt8]

    var bytes: Int { alpha.capacity }

    init(slot: SIMD2<Int>, config: Ascii3DConfig, mask: SceneGlyph3D) {
        self.slot = slot
        key = config.glyphKey
        let count = slot.x * slot.y
        var images: [Character: [UInt8]] = [:]
        func contains(_ character: Character) -> Bool {
            if let pixels = images[character] { return !pixels.isEmpty }
            guard let pixels = mask(String(character), slot.x, slot.y, config.bold), pixels.count == count else {
                images[character] = []
                return false
            }
            images[character] = pixels
            return true
        }
        glyphs = AsciiGlyphSet(config: config, contains: contains)
        let characters = glyphs.all
        var atlas = [UInt8](repeating: 0, count: count * characters.count)
        for (i, character) in characters.enumerated() {
            if contains(character), let image = images[character] {
                atlas.replaceSubrange((i * count)..<((i + 1) * count), with: image)
            }
        }
        alpha = atlas
    }

    func coverage(_ glyph: Int, _ x: Int, _ y: Int) -> Float {
        let i = (glyph * slot.y + y) * slot.x + x
        return alpha.indices.contains(i) ? Float(alpha[i]) / 255 : 0
    }
}

final class AsciiPass3D {
    private var atlas: AsciiMasks3D?
    private var fine: AsciiMasks3D?
    private var cells = AsciiCells3D()
    private(set) var pixels: [UInt8] = []
    private(set) var width = 0
    private(set) var height = 0

    var bytes: Int {
        pixels.capacity + (atlas?.bytes ?? 0) + (fine?.bytes ?? 0) + cells.bytes
    }

    func draw(_ scene: Scene3DModel, _ view: SceneView3D, _ raster: SceneRaster3D, config: Ascii3DConfig, fogColor: UInt32,
              width: Int, height: Int, scale: Float, mask: SceneGlyph3D) -> Bool {
        let target = SIMD2(width, height)
        let shadowBytes = view.shadow == nil ? 0 : 4 << 20
        let budget = scene.limits.textureBytes - width * height * 4 - shadowBytes
        guard let grid = AsciiGrid3D.desktop(drawable: target, scale: scale, config: config, budget: budget) else { return false }
        let slot = grid.cellPixels
        if slot != atlas?.slot || config.glyphKey != atlas?.key {
            atlas = AsciiMasks3D(slot: slot, config: config, mask: mask)
        }
        guard let atlas else { return false }
        let (detail, level) = scene.asciiDetailRects(view.viewProj)
        let rects = AsciiGrid3D.fineCellRects(cellPixels: slot, grid: grid.grid, detail, target: target)
        let factor = rects.isEmpty ? 1 : max(2, min(4, level))
        if factor > 1 {
            let small = SIMD2(max(2, slot.x / factor), max(2, slot.y / factor))
            if small != fine?.slot || config.glyphKey != fine?.key {
                fine = AsciiMasks3D(slot: small, config: config, mask: mask)
            }
        } else {
            fine = nil
        }

        var sample = view
        sample.ascii = true
        sample.viewProj = AsciiGrid3D.projection(gridPixels: grid.gridPixels, view: target) * view.viewProj
        guard raster.draw(scene, sample, width: grid.sceneSize.x, height: grid.sceneSize.y) else { return false }
        let input = AsciiInput3D(width: raster.width, height: raster.height, cols: grid.grid.x, rows: grid.grid.y,
                                 pixels: raster.pixels, depth: raster.asciiDepth, info: raster.asciiInfo, config: config,
                                 cellWidth: slot.x, cellHeight: slot.y, time: config.animate ? Float(scene.time) : 0,
                                 background: view.background, fogColor: fogColor, sets: raster.asciiSets,
                                 tints: raster.asciiTints, fineLevel: factor, fineRects: rects)
        let coarse = cells.analyze(input, glyphs: atlas.glyphs)
        guard coarse.count == grid.grid.x * grid.grid.y else { return false }
        let detailCells = fine.map { cells.refine(input, glyphs: $0.glyphs, parent: coarse) } ?? []
        self.width = width
        self.height = height
        let image = AsciiImage3D(frame: input, atlas: atlas, coarse: coarse, fine: fine, detail: detailCells)
        image.compose(width: width, height: height, pixels: &pixels)
        return true
    }
}
