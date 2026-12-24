import Foundation
import LoomCore
import LoomGame
import LoomUI
import LoomSIMD

final class LoomSpriteLayer: P2GameDrawing {
    let layer: LoomPluginLayer
    var shown: Int32 = -1
    var shownFlip = false
    var shownAtlas = false

    init() {
        layer = LoomPlainLayer.make()
        layer.magnificationFilter = .nearest
        layer.minificationFilter = .nearest
        layer.contentsGravity = .resize
        layer.actions = ["contents": NSNull(), "contentsRect": NSNull(), "transform": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }

    func remove() { layer.removeFromSuperlayer() }
}

final class LoomTilemapLayers: P2GameDrawing {
    struct Chunk {
        let layer: LoomPluginLayer
        var change = 0
        var attached = false
        var lastSeen = 0
    }

    let root: LoomPluginLayer
    var chunks: [Int: Chunk] = [:]
    var visible = SIMD4<Int32>(0, 0, -1, -1)
    var pendingChunks = false
    var change = 0

    init() {
        root = LoomPlainLayer.make()
        root.actions = ["sublayers": NSNull(), "bounds": NSNull(), "position": NSNull()]
        root.anchorPoint = .zero
    }

    func redraw() {
        for k in chunks.keys { chunks[k]?.change = 0 }
        change = 0
    }

    func remove() { root.removeFromSuperlayer() }
}

extension LoomGameRules2D.Sprite {
    var picture: LoomSpriteLayer? { drawing as? LoomSpriteLayer }
}

extension LoomGameRules2D.Tilemap {
    var layers: LoomTilemapLayers? { drawing as? LoomTilemapLayers }
}

final class LoomGame2D: LoomGameRules2D {
    static let maxChunkImages: [LoomTrust: Int] = [.untrusted: 48, .user: 160, .app: 512]
    static let chunkDrawsPerFrame = LoomTilemapPicture.chunkDrawsPerFrame

    var atlases: [String: CGImage] = [:]
    struct TileCrops {
        let layout: (Int, Int, Int, Int, Int, Int)
        var images: [CGImage?] = []
    }
    var crops: [String: TileCrops] = [:]
    var loading: [String: LoomImageRequest] = [:]
    var frame = 0

    override var atlasArea: Int { atlases.values.reduce(0) { $0 + $1.width * $1.height } }
    override func holdsAtlas(_ key: String) -> Bool { atlases[key] != nil }
}

extension LoomPhysicsPlugin {
    func moveContent(_ shown: P2CameraView?) -> Bool {
        guard let layer = container?.renderObject as? LoomPluginLayer else { return false }
        guard let shown else {
            LoomLayerTransaction.begin(animated: false)
            layer.sublayerTransform = LoomPluginLayerPose.identity
            LoomLayerTransaction.commit()
            return true
        }
        let z = CGFloat(shown.zoom)
        let wasDisabled = LoomLayerTransaction.actionsDisabled
        LoomLayerTransaction.disableActions()
        layer.sublayerTransform = LoomPluginLayerPose.scale(x: z, y: z, movedBy: shown.offset)
        LoomLayerTransaction.actionsDisabled = wasDisabled
        return true
    }

    func contentTransformHere(for element: Element) -> CGAffineTransform? {
        guard element === container, let shown = cameraView else { return nil }
        let origin = shown.contentOrigin, z = CGFloat(shown.zoom)
        return CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: 1 / z, y: 1 / z)
    }

    func attachSpriteLayer(_ i: Int) {
        let s = game.sprites[i]
        guard let picture = s.picture, let host = s.element.renderObject as? LoomPluginLayer else { return }
        if picture.layer.superlayer !== host {
            LoomLayerTransaction.begin(animated: false)
            host.addSublayer(picture.layer)
            LoomLayerTransaction.commit()
            picture.shown = -1
        }
        if picture.layer.frame != host.bounds {
            LoomLayerTransaction.begin(animated: false)
            picture.layer.frame = host.bounds
            LoomLayerTransaction.commit()
        }
        drawSprite(i)
    }

    func drawSprite(_ i: Int) {
        let s = game.sprites[i]
        guard let picture = s.picture, let atlas = game.atlases[s.atlas] else { return }
        let frame = s.animator.frame(in: s.sheet), flip = facesLeft(s)
        guard frame != picture.shown || flip != picture.shownFlip || !picture.shownAtlas else { return }
        guard let rect = P2Atlas.unitRect(s.sheet.sourceRect(frame: frame), width: atlas.width, height: atlas.height) else {
            picture.layer.contents = nil
            picture.shownAtlas = false
            return
        }
        picture.layer.contents = atlas
        picture.layer.contentsRect = rect
        picture.layer.transform = flip ? LoomPluginLayerPose.scale(x: -1, y: 1) : LoomPluginLayerPose.identity
        picture.shown = frame
        picture.shownFlip = flip
        picture.shownAtlas = true
    }

    func readAtlas(_ key: String, _ image: String, _ pixels: LoomPixelArt?) {
        guard game.atlases[key] == nil else { return }
        if let pixels {
            game.atlases[key] = LoomPhysicsPlugin.image(pixels)
            return
        }
        guard game.loading[key] == nil, let source = view?.images else { return }
        var delivered: CGImage?
        var sync = true
        let request = source.loadImage(image, size: .zero, scale: 1) { [weak self] img, _ in
            guard let img else { return }
            if sync {
                delivered = img
            } else {
                self?.atlasLoaded(key, img)
            }
        }
        sync = false
        if let delivered { game.atlases[key] = delivered } else if let request { game.loading[key] = request }
    }

    func atlasLoaded(_ key: String, _ image: CGImage) {
        game.loading[key] = nil
        game.atlases[key] = image
        game.crops[key] = nil
        for i in game.sprites.indices where game.sprites[i].atlas == key {
            game.sprites[i].picture?.shownAtlas = false
            drawSprite(i)
        }
        for t in game.tilemaps { t.layers?.redraw() }
        cullTilemaps()
    }

    static func image(_ art: LoomPixelArt) -> CGImage? {
        let bytes = art.premultipliedRGBA()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: art.width, height: art.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: art.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    func crop(_ key: String, _ ts: LoomTileset, _ local: UInt32) -> CGImage? {
        guard let atlas = game.atlases[key], local < 1 << 20 else { return nil }
        let i = Int(local)
        let layout = (ts.tileWidth, ts.tileHeight, ts.columns, ts.margin, ts.spacing, ts.tileCount)
        if let cache = game.crops[key], cache.layout == layout, cache.images.indices.contains(i), let image = cache.images[i] {
            return image
        }
        let r = ts.sourceRect(local: local)
        guard P2Atlas.contains(r, width: atlas.width, height: atlas.height) else { return nil }
        let c = atlas.cropping(to: CGRect(x: r.x, y: r.y, width: r.width, height: r.height))
        guard i < 16_384 else { return c }
        if game.crops[key].map({ $0.layout == layout }) != true {
            game.crops[key] = LoomGame2D.TileCrops(layout: layout)
        }
        let have = game.crops[key]?.images.count ?? 0
        if have <= i { game.crops[key]?.images.append(contentsOf: repeatElement(nil, count: i + 1 - have)) }
        game.crops[key]?.images[i] = c
        return c
    }

    func attachTilemapRoot(_ i: Int) {
        let t = game.tilemaps[i]
        guard let root = t.layers?.root, let host = t.element?.renderObject as? LoomPluginLayer else { return }
        LoomLayerTransaction.begin(animated: false)
        if root.superlayer !== host { host.addSublayer(root) }
        let size = t.layout.size
        if root.bounds.size != size { root.bounds = CGRect(origin: .zero, size: size) }
        if root.position != .zero { root.position = .zero }
        LoomLayerTransaction.commit()
        cullTilemap(i)
    }

    func cullTilemaps() {
        for i in game.tilemaps.indices { cullTilemap(i) }
    }

    func cullTilemap(_ i: Int) {
        let t = game.tilemaps[i]
        let layout = t.layout, columns = layout.columns
        guard let layers = t.layers, let range = layout.chunks(in: visibleRect()) else { return }
        guard range != layers.visible || layers.pendingChunks || layers.change != t.lastChange else { return }
        layers.visible = range
        layers.change = t.lastChange
        layers.pendingChunks = false
        game.frame += 1
        LoomLayerTransaction.begin(animated: false)
        var draws = 0
        if range.x <= range.z && range.y <= range.w {
            for cy in Int(range.y)...Int(range.w) {
                for cx in Int(range.x)...Int(range.z) {
                    let k = cy * columns + cx
                    var chunk = layers.chunks[k] ?? LoomTilemapLayers.Chunk(layer: makeChunkLayer(layout.chunkFrame(cx, cy)))
                    if chunk.change != t.changes[k] {
                        if draws < LoomGame2D.chunkDrawsPerFrame {
                            chunk.layer.contents = renderChunk(t, cx, cy)
                            chunk.change = t.changes[k]
                            draws += 1
                        } else {
                            layers.pendingChunks = true
                        }
                    }
                    if !chunk.attached {
                        layers.root.addSublayer(chunk.layer)
                        chunk.attached = true
                    }
                    chunk.lastSeen = game.frame
                    layers.chunks[k] = chunk
                }
            }
        }
        for (k, chunk) in layers.chunks where chunk.attached && chunk.lastSeen != game.frame {
            chunk.layer.removeFromSuperlayer()
            layers.chunks[k]?.attached = false
        }
        let budget = LoomGame2D.maxChunkImages[view?.trust ?? .untrusted] ?? 48
        if layers.chunks.count > budget {
            let old = layers.chunks.filter { !$0.value.attached }.sorted { $0.value.lastSeen < $1.value.lastSeen }
            for (k, _) in old.prefix(layers.chunks.count - budget) { layers.chunks[k] = nil }
        }
        LoomLayerTransaction.commit()
        startChunkFramesIfNeeded()
    }

    func startChunkFramesIfNeeded() {
        guard stopFrames == nil, stopChunkFrames == nil, let view, game.tilemaps.contains(where: { $0.layers?.pendingChunks == true }) else { return }
        stopChunkFrames = view.loomFrames(maxFps: config.displayHz) { [weak self] _ in self?.drawPendingChunks() }
    }

    func drawPendingChunks() {
        guard stopChunkFrames != nil else { return }
        cullTilemaps()
        if !game.tilemaps.contains(where: { $0.layers?.pendingChunks == true }) { endChunkFrames() }
    }

    func endChunkFrames() {
        stopChunkFrames?()
        stopChunkFrames = nil
    }

    func makeChunkLayer(_ frame: CGRect) -> LoomPluginLayer {
        let l = LoomPlainLayer.make()
        l.frame = frame
        l.magnificationFilter = .nearest
        l.minificationFilter = .nearest
        l.contentsGravity = .resize
        l.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull()]
        return l
    }

    func renderChunk(_ t: LoomGameRules2D.Tilemap, _ cx: Int, _ cy: Int) -> CGImage? {
        let n = LoomGame2D.chunkTiles
        let tw = t.map.tileWidth, th = t.map.tileHeight
        let w = n * tw, h = n * th
        guard w > 0, h > 0, w <= 16_384, h <= 16_384,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        var any = false
        for layer in t.map.layers where layer.visible && layer.hasValidExtent && (t.draw?.contains(layer.name) ?? true) {
            ctx.setAlpha(CGFloat(layer.opacity))
            for ty in 0..<n {
                let y = cy * n + ty
                guard y < layer.height else { break }
                for tx in 0..<n {
                    let x = cx * n + tx
                    guard x < layer.width else { break }
                    let gid = layer.gids[y * layer.width + x]
                    guard gid != 0, let (k, local) = t.map.tileset(for: gid) else { continue }
                    let ts = t.map.tilesets[k]
                    guard k < t.atlasKeys.count, let img = crop(t.atlasKeys[k], ts, local) else { continue }
                    let rect = CGRect(x: tx * tw, y: h - (ty + 1) * th, width: ts.tileWidth, height: ts.tileHeight)
                    let flags = gid & (LoomTilemap.flipHorizontal | LoomTilemap.flipVertical | LoomTilemap.flipDiagonal)
                    if flags == 0 {
                        ctx.draw(img, in: rect)
                    } else {
                        ctx.saveGState()
                        ctx.translateBy(x: rect.midX, y: rect.midY)
                        ctx.scaleBy(x: 1, y: -1)
                        var m = CGAffineTransform.identity
                        if flags & LoomTilemap.flipDiagonal != 0 { m = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0) }
                        if flags & LoomTilemap.flipHorizontal != 0 { m = m.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
                        if flags & LoomTilemap.flipVertical != 0 { m = m.concatenating(CGAffineTransform(scaleX: 1, y: -1)) }
                        ctx.concatenate(m)
                        ctx.scaleBy(x: 1, y: -1)
                        ctx.draw(img, in: CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height))
                        ctx.restoreGState()
                    }
                    any = true
                }
            }
        }
        return any ? ctx.makeImage() : nil
    }

    func renderGame(_ alpha: Float) {
        applyCamera(alpha)
        for i in game.sprites.indices { drawSprite(i) }
        if !game.tilemaps.isEmpty { cullTilemaps() }
    }
}
