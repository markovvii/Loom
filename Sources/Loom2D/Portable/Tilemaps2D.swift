import Foundation
import LoomCore
import LoomGame
import LoomSIMD

extension LoomPhysicsSimulation {
    func syncTilemap(_ e: Element, origin: CGPoint) -> Bool {
        guard case let .record(r) = e.style.game, r["kind"]?.asString == "tilemap" else { return false }
        guard host?.effectBudget == nil else {
            recordAdmissionFailure("Tilemap", "Tilemaps are not available under an effect budget")
            return false
        }
        let key = ObjectIdentifier(e)
        let o = CGPoint(x: origin.x + e.style.offsetX, y: origin.y + e.style.offsetY)
        guard abs(o.x) <= 1e7, abs(o.y) <= 1e7 else {
            recordAdmissionFailure("Tilemap", "Tilemap origin is outside the supported range")
            return false
        }
        if let i = game.tilemapIndex[key], game.tilemaps[i].element === e {
            if game.tilemaps[i].mapValue == r["map"] {
                if game.tilemaps[i].spec != e.style.game || game.tilemaps[i].origin != o {
                    configureTilemap(i, r, origin: o)
                }
                showTilemap(i)
                return true
            }
            removeTilemap(i)
        }
        guard let parsed = LoomGameValues.tilemap(r["map"]) else {
            recordAdmissionFailure("Tilemap", "Tilemap dimensions or cell data are invalid")
            return false
        }
        let keys = parsed.map.tilesets.map { registerAtlas($0.image, pixels: parsed.pixels[$0.image]) }
        var t = LoomGameRules2D.Tilemap(element: e, mapValue: r["map"] ?? .null, map: parsed.map, origin: o, atlasKeys: keys, drawing: tilemapDrawing())
        let chunks = t.columns * t.rows
        t.bodies = Array(repeating: -1, count: chunks)
        t.dirty = Array(repeating: true, count: chunks)
        t.changed()
        game.tilemaps.append(t)
        let i = game.tilemaps.count - 1
        game.tilemapIndex[key] = i
        configureTilemap(i, r, origin: o)
        showTilemap(i)
        return true
    }

    func configureTilemap(_ i: Int, _ r: LoomRecord, origin: CGPoint) {
        var t = game.tilemaps[i]
        let scale = P2Spec.float(r["scale"], 1, 0.01...64)
        let draw = r["draw"]?.asList.map { Set($0.compactMap { $0.asString }) }
        let collide = r["collide"]?.isTruthy ?? true
        let category = game.bits(r["layer"]) ?? 1
        let mask = game.bits(r["collidesWith"]) ?? .max
        let friction = P2Spec.float(r["friction"], 0.6, 0...10)
        let geometry = scale != t.scale || origin != t.origin || collide != t.collide || category != t.category || mask != t.mask || friction != t.friction
        let redraw = scale != t.scale || draw != t.draw
        t.spec = .record(r)
        t.scale = scale
        t.draw = draw
        t.collide = collide
        t.category = category
        t.mask = mask
        t.friction = friction
        t.origin = origin
        if geometry {
            for k in t.dirty.indices { t.dirty[k] = true }
            t.anyDirty = true
        }
        if redraw { t.changed() }
        game.tilemaps[i] = t
        rebuildTileColliders(i)
    }

    func removeTilemap(_ i: Int) {
        let t = game.tilemaps[i]
        for b in t.bodies where b >= 0 {
            world.destroyBody(b)
            game.tileBodies[b] = nil
        }
        t.drawing?.remove()
        game.tilemaps.remove(at: i)
        for shifted in i..<game.tilemaps.count {
            for body in game.tilemaps[shifted].bodies where body >= 0 { game.tileBodies[body] = shifted }
        }
        game.tilemapIndex = Dictionary(uniqueKeysWithValues: game.tilemaps.enumerated().compactMap { entry in entry.element.element.map { (ObjectIdentifier($0), entry.offset) } })
    }

    func pruneTilemaps(_ seen: Set<ObjectIdentifier>) {
        var i = game.tilemaps.count - 1
        while i >= 0 {
            let live = game.tilemaps[i].element.map { seen.contains(ObjectIdentifier($0)) } ?? false
            if !live { removeTilemap(i) }
            i -= 1
        }
    }

    func rebuildTileColliders(_ i: Int) {
        guard game.tilemaps[i].anyDirty else { return }
        let n = LoomGameRules2D.chunkTiles
        var t = game.tilemaps[i]
        t.anyDirty = false
        if t.collide && t.collisionCodes == nil {
            t.collisionCodes = LoomTileCodeTable(t.map, cells: n * n)
        }
        let s = config.scale
        let layout = t.layout, columns = layout.columns
        var shape = P2ShapeDef()
        shape.friction = t.friction
        shape.categoryBits = t.category
        shape.maskBits = t.mask
        for k in t.dirty.indices where t.dirty[k] {
            t.dirty[k] = false
            if t.bodies[k] >= 0 {
                world.destroyBody(t.bodies[k])
                game.tileBodies[t.bodies[k]] = nil
                t.bodies[k] = -1
            }
            guard t.collide else { continue }
            let cx = k % columns, cy = k / columns
            let c = t.map.colliders(region: LoomTileRect(x: cx * n, y: cy * n, width: n, height: n), codeTable: t.collisionCodes)
            let b = world.createTileBody(c, layout: layout, scale: s, shape: shape) { name in
                if let known = t.triggers.firstIndex(of: name) { return Int32(known + 1) }
                guard t.triggers.count < 4096 else { return 0 }
                t.triggers.append(name)
                return Int32(t.triggers.count)
            }
            guard b >= 0 else { continue }
            t.bodies[k] = b
            game.tileBodies[b] = i
        }
        game.tilemaps[i] = t
        for c in game.controllers { world.wake(c.body) }
        for b in bodies where b.dynamic { world.wake(b.id) }
    }

    func tilemapAt(_ p: CGPoint, layer: String?) -> (index: Int, layer: Int, x: Int, y: Int)? {
        for (i, t) in game.tilemaps.enumerated() {
            guard let at = t.layout.tile(at: p), let l = t.map.layerIndex(named: layer) else { continue }
            return (i, l, at.x, at.y)
        }
        return nil
    }

    func setTile(_ p: CGPoint, gid: UInt32, layer: String?) {
        guard let hit = tilemapAt(p, layer: layer) else { return }
        let i = hit.index
        guard game.tilemaps[i].map.layers[hit.layer].gid(hit.x, hit.y) != gid else { return }
        let k = game.tilemaps[i].layout.chunk(ofTile: hit.x, hit.y)
        guard game.tilemaps[i].dirty.indices.contains(k) else { return }
        game.tilemaps[i].map.setGid(layer: hit.layer, x: hit.x, y: hit.y, gid: gid)
        game.tilemaps[i].dirty[k] = true
        game.tilemaps[i].anyDirty = true
        game.tilemaps[i].changed(chunk: k)
        if game.tilemaps[i].blocked != nil, game.tilemaps[i].map.layers[hit.layer].collides {
            let cell = hit.y * game.tilemaps[i].map.width + hit.x
            if game.tilemaps[i].blocked?.indices.contains(cell) == true {
                let blocked = game.tilemaps[i].map.cellBlocksPath(hit.x, hit.y)
                game.tilemaps[i].blocked?[cell] = blocked ? LoomGridPathfinder.blockedValue : 0
            }
        }
        rebuildTileColliders(i)
        showTilemap(i)
    }

    func path(from a: CGPoint, to b: CGPoint, diagonal: Bool) -> Value {
        guard let i = game.tilemaps.firstIndex(where: { t in t.map.layers.contains { $0.collides } }) ?? (game.tilemaps.isEmpty ? nil : 0) else { return .null }
        var t = game.tilemaps[i]
        if t.blocked == nil { t.blocked = t.map.blockedGrid().map { $0 == 0 ? 0 : LoomGridPathfinder.blockedValue } }
        game.tilemaps[i] = t
        let layout = t.layout
        guard let from = layout.cell(at: a), let to = layout.cell(at: b), let blocked = t.blocked else { return .null }
        let budget = (host?.trust ?? .untrusted) == .untrusted ? 65_536 : 1 << 20
        guard game.pathfinder.findPath(width: t.map.width, height: t.map.height, blocked: blocked, from: from, to: to, diagonal: diagonal, smooth: true, maxExpanded: budget, into: &game.pathScratch) else { return .null }
        return .list(game.pathScratch.map { c in
            let p = layout.center(of: c)
            return .list([.double(Double(p.x)), .double(Double(p.y))])
        })
    }

    func mapObjects(_ type: String?) -> Value {
        var out: [Value] = []
        for t in game.tilemaps {
            let s = CGFloat(t.scale)
            for o in t.map.objects where type == nil || o.type == type || o.name == type {
                guard out.count < 4096 else { break }
                out.append(.record(LoomRecord(pairs: [
                    ("id", .int(o.id)), ("name", .string(o.name)), ("type", .string(o.type)),
                    ("x", .double(Double(t.origin.x + CGFloat(o.x) * s))), ("y", .double(Double(t.origin.y + CGFloat(o.y) * s))),
                    ("w", .double(Double(CGFloat(o.width) * s))), ("h", .double(Double(CGFloat(o.height) * s))),
                    ("props", .record(LoomRecord(o.properties.mapValues { .string($0) }))),
                ])))
            }
        }
        return .list(out)
    }
}
