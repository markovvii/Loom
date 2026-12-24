#if os(Linux) || os(Windows)
import CLoomHost
import Foundation
import Loom2D
import LoomCore

final class GamePictures {
    private enum Key: Hashable {
        case sprite(atlas: String, part: LoomPixelRect, flipped: Bool, width: Int, height: Int)
        case tiles(map: ObjectIdentifier, chunk: Int, part: LoomPixelRect)
    }

    private final class Raster {
        private var image: UInt32?
        private(set) var width = 0
        private(set) var height = 0
        var tiles = (change: 0, atlases: 0)
        var asked = (width: 0, height: 0)
        var turn = 0
        var bytes: Int { image == nil ? 0 : width * height * 4 }

        func show(_ pixels: LoomGamePixels?, width: Int, height: Int) {
            (self.width, self.height) = (width, height)
            guard let pixels else { return close() }
            let shown = image ?? loom_image_create()
            image = shown
            if !loom_image_show(shown, UInt32(width), UInt32(height), pixels.bytes, pixels.bytes.count) { close() }
        }

        func paint(_ canvas: Canvas, _ place: CGRect) {
            guard let image else { return }
            var flat = canvas
            flat.t = Affine()
            _ = flat.image(image, place, picture: place, Radii(), time: 0, tint: nil)
        }

        private func close() {
            if let image { loom_image_close(image) }
            image = nil
        }

        deinit { close() }
    }

    private struct Place {
        let rect: CGRect
        let width: Int
        let height: Int
    }

    static let longestSide = 2048
    static let longestPart = 1024
    static let spareBytes = 32 << 20

    private let simulation: LoomPhysicsSimulation
    private let images: Images
    private var rasters: [Key: Raster] = [:]
    private var atlases: [String: LoomGamePixels] = [:]
    private var isDrawn = false
    private(set) var drawn = 0

    init(_ simulation: LoomPhysicsSimulation, _ images: Images) { (self.simulation, self.images) = (simulation, images) }

    var count: Int { rasters.count }

    func paint(_ element: Element, _ canvas: Canvas, _ bounds: CGRect, turn: Int, visible: Area) -> Bool {
        if let sprite = simulation.sprite(of: element) {
            paint(sprite, canvas, bounds, turn: turn, visible: visible)
        } else if let map = simulation.tilemap(of: element) {
            return paint(map, ObjectIdentifier(element), canvas, turn: turn, visible: visible)
        }
        return true
    }

    func finish(turn: Int) {
        defer { isDrawn = false }
        guard isDrawn else {
            rasters.removeAll()
            atlases.removeAll()
            return
        }
        guard rasters.values.reduce(0, { $0 + ($1.turn == turn ? 0 : $1.bytes) }) > Self.spareBytes else { return }
        var spare = 0
        for (key, raster) in rasters.filter({ $0.value.turn != turn }).sorted(by: { $0.value.turn > $1.value.turn }) {
            spare += raster.bytes
            if spare > Self.spareBytes { rasters[key] = nil }
        }
    }

    private func place(_ rect: CGRect, _ canvas: Canvas, visible: Area) -> Place? {
        let area = canvas.t.area(rect), scale = canvas.scale, limit = Double(Self.longestSide)
        let width = (area.width * scale - 0.01).rounded(.up), height = (area.height * scale - 0.01).rounded(.up)
        guard area.touches(visible), width > 0, height > 0, width.isFinite, height.isFinite else { return nil }
        let shown = CGRect(x: (area.left * scale).rounded() / scale, y: (area.top * scale).rounded() / scale, width: width / scale, height: height / scale)
        return Place(rect: shown, width: Int(min(limit, width)), height: Int(min(limit, height)))
    }

    private func paint(_ sprite: LoomSpritePicture, _ canvas: Canvas, _ bounds: CGRect, turn: Int, visible: Area) {
        isDrawn = true
        guard let place = place(bounds, canvas, visible: visible), let atlas = pixels(sprite.atlas) else { return }
        let key = Key.sprite(atlas: sprite.atlas.key, part: sprite.part, flipped: sprite.flipped, width: place.width, height: place.height)
        let raster = rasters[key] ?? Raster()
        if rasters[key] == nil {
            drawn += 1
            raster.show(atlas.scaled(sprite.part, width: place.width, height: place.height, flipped: sprite.flipped), width: place.width, height: place.height)
            rasters[key] = raster
        }
        raster.turn = turn
        raster.paint(canvas, place.rect)
    }

    private func paint(_ map: LoomTilemapPicture, _ id: ObjectIdentifier, _ canvas: Canvas, turn: Int, visible: Area) -> Bool {
        isDrawn = true
        var left = LoomTilemapPicture.chunkDrawsPerFrame, isDone = true
        let sheets = map.atlases.map(pixels), loaded = sheets.count { $0 != nil }
        for chunk in map.chunks {
            for (part, rect) in parts(of: chunk, map, canvas) {
                guard let place = place(rect, canvas, visible: visible) else { continue }
                let key = Key.tiles(map: id, chunk: chunk.index, part: part), known = rasters[key], raster = known ?? Raster()
                if known == nil || raster.tiles != (chunk.change, loaded) || (raster.width, raster.height) != (place.width, place.height) {
                    let rests = raster.tiles != (chunk.change, loaded) || raster.asked == (place.width, place.height)
                    raster.asked = (place.width, place.height)
                    if known == nil || GlassHost.capturing || rests && left > 0 {
                        left -= 1
                        drawn += 1
                        raster.show(map.pixels(of: chunk, part, width: place.width, height: place.height, atlases: sheets), width: place.width, height: place.height)
                        raster.tiles = (chunk.change, loaded)
                    } else {
                        isDone = false
                    }
                }
                rasters[key] = raster
                raster.turn = turn
                raster.paint(canvas, place.rect)
            }
        }
        return isDone
    }

    private func parts(of chunk: LoomTilemapPicture.Chunk, _ map: LoomTilemapPicture, _ canvas: Canvas) -> [(LoomPixelRect, CGRect)] {
        let area = canvas.t.area(chunk.frame), limit = Double(Self.longestPart)
        func cuts(_ side: Double, _ texels: Int) -> [Int] {
            let pixels = side * canvas.scale
            let count = pixels.isFinite ? min(texels, max(1, Int(min(Double(texels), (pixels / limit).rounded(.up))))) : 1
            return (0...count).map { $0 * texels / count }
        }
        let columns = cuts(area.width, map.chunkWidth), rows = cuts(area.height, map.chunkHeight)
        let x = chunk.frame.width / CGFloat(map.chunkWidth), y = chunk.frame.height / CGFloat(map.chunkHeight)
        return zip(rows, rows.dropFirst()).flatMap { top, bottom in
            zip(columns, columns.dropFirst()).map { left, right in
                (LoomPixelRect(x: left, y: top, width: right - left, height: bottom - top),
                 CGRect(x: chunk.frame.minX + CGFloat(left) * x, y: chunk.frame.minY + CGFloat(top) * y, width: CGFloat(right - left) * x, height: CGFloat(bottom - top) * y))
            }
        }
    }

    private func pixels(_ atlas: LoomGameAtlas) -> LoomGamePixels? {
        if let known = atlases[atlas.key] { return known }
        let made = atlas.isDrawnInDocument ? atlas.pixels() : pixels(ofImage: atlas.image)
        if let made { atlases[atlas.key] = made }
        return made
    }

    private func pixels(ofImage name: String) -> LoomGamePixels? {
        guard case let .bitmap(id, _)? = images.art(name), loom_image_state(id) == 1 else { return nil }
        let width = Int(loom_image_width(id)), height = Int(loom_image_height(id))
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard loom_image_copy(id, &bytes, bytes.count) else { return nil }
        for pixel in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(pixel, pixel + 2) }
        return LoomGamePixels(width: width, height: height, bytes: bytes)
    }
}
#endif
