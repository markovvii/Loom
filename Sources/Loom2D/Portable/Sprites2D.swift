import Foundation
import LoomCore
import LoomGame
import LoomSIMD
import LoomUI

extension LoomPhysicsSimulation {
    func syncSprites(_ root: Element, skipping: Set<ObjectIdentifier> = []) {
        var seen = Set<ObjectIdentifier>()
        func visit(_ e: Element) {
            guard skipping.isEmpty || !skipping.contains(ObjectIdentifier(e)) else { return }
            if !e.style.hidden, case let .record(g) = e.style.game, g["kind"]?.asString == "sprite", syncSprite(e) { seen.insert(ObjectIdentifier(e)) }
            for c in e.children { visit(c) }
        }
        visit(root)
        pruneSprites(seen)
    }

    func syncSprite(_ e: Element) -> Bool {
        let key = ObjectIdentifier(e)
        guard case let .record(r) = e.style.game, r["kind"]?.asString == "sprite" else { return false }
        if let i = game.spriteIndex[key], game.sprites[i].element === e {
            if game.sprites[i].spec != e.style.game { updateSprite(i, r) }
            showSprite(i)
            return true
        }
        guard let parsed = LoomGameValues.spriteSheet(r["sheet"]) else { return false }
        if host?.effectBudget != nil, !admitsSprite(parsed.sheet, parsed.pixels) { return false }
        let atlas = registerAtlas(parsed.sheet.image, pixels: parsed.pixels)
        game.sprites.append(LoomGameRules2D.Sprite(element: e, sheet: parsed.sheet, atlas: atlas, drawing: spriteDrawing()))
        let i = game.sprites.count - 1
        game.spriteIndex[key] = i
        updateSprite(i, r)
        showSprite(i)
        return true
    }

    func admitsSprite(_ sheet: LoomSpriteSheet, _ art: LoomPixelArt?) -> Bool {
        let caps = host?.effectBudget?.continuous ?? LoomContinuousBudget.plugin
        let all = worlds
        let shown = all.reduce(0) { $0 + $1.game.sprites.count }
        let frames = sheet.clips.reduce(0) { $0 + $1.frames.count }
        guard let art, art.width * art.height <= caps.spritePixels, frames <= caps.spriteFrames, shown < caps.sprites else {
            recordAdmissionFailure("Sprite", "Plugin sprites draw pixels art of at most \(caps.spritePixels) pixels and \(caps.spriteFrames) frames, \(caps.sprites) sprites at once")
            return false
        }
        guard !game.holdsAtlas(atlasKey(sheet.image, art)) else { return true }
        let drawn = all.reduce(0) { $0 + $1.game.atlasArea }
        guard drawn + art.width * art.height <= caps.spritePixels * 4 else {
            recordAdmissionFailure("Sprite", "Plugin sprite sheets hold at most \(caps.spritePixels * 4) pixels together")
            return false
        }
        return true
    }

    func updateSprite(_ i: Int, _ r: LoomRecord) {
        var s = game.sprites[i]
        s.spec = .record(r)
        let clip = r["clip"]?.asString
        if clip != s.clip {
            s.clip = clip
            if let clip, let k = s.sheet.clipIndex(clip) {
                s.animator.play(k)
                var fired: [(Int, String)] = []
                s.animator.start(s.sheet) { fired.append(($0, $1)) }
                for (c, n) in fired { queueSpriteEvent(s, c, n) }
            }
        }
        s.flip = r["flip"].flatMap { $0 == .null ? nil : $0.isTruthy }
        s.playing = r["playing"]?.isTruthy ?? true
        s.animator.speed = P2Spec.float(r["speed"], 1, 0...16)
        game.sprites[i] = s
    }

    func queueSpriteEvent(_ s: LoomGameRules2D.Sprite, _ clip: Int, _ name: String) {
        guard handlers.contains("spriteEvent"), game.notes.count < Self.maxEventsPerFrame else { return }
        game.notes.append(("spriteEvent", [.string(name), .string(s.element.style.id), .string(s.sheet.clips[clip].name)]))
    }

    func stepSprites(_ h: Double) {
        for i in game.sprites.indices {
            var s = game.sprites[i]
            if s.clip == nil, let at = index[ObjectIdentifier(s.element)] {
                var mode: String?
                if let c = game.controllerIndex(bodies[at].id) {
                    mode = game.controllers[c].state.mode.name
                } else if bodies[at].steering != nil || bodies[at].walking {
                    mode = "walk"
                } else if s.sheet.clipIndex("walk") == s.animator.clip {
                    mode = "idle"
                }
                if let mode, let k = s.sheet.clipIndex(mode), k != s.animator.clip {
                    let current = s.sheet.clips.indices.contains(s.animator.clip) ? s.sheet.clips[s.animator.clip] : nil
                    if current?.loop != false || s.animator.finished {
                        s.animator.play(k)
                        let sprite = s
                        s.animator.start(s.sheet) { clip, name in queueSpriteEvent(sprite, clip, name) }
                    }
                }
            }
            guard s.playing else {
                game.sprites[i].animator = s.animator
                continue
            }
            let sprite = s
            var animator = s.animator
            animator.advance(h, sheet: sprite.sheet, event: { clip, name in self.queueSpriteEvent(sprite, clip, name) }, ended: { clip in
                if self.handlers.contains("spriteEnd"), self.game.notes.count < Self.maxEventsPerFrame {
                    self.game.notes.append(("spriteEnd", [.string(sprite.element.style.id), .string(sprite.sheet.clips[clip].name)]))
                }
            })
            game.sprites[i].animator = animator
        }
    }

    func facesLeft(_ s: LoomGameRules2D.Sprite) -> Bool {
        if let flip = s.flip { return flip }
        guard let at = index[ObjectIdentifier(s.element)] else { return false }
        if let c = game.controllerIndex(bodies[at].id) { return game.controllers[c].state.facing < 0 }
        return bodies[at].facing < 0
    }

    func pruneSprites(_ seen: Set<ObjectIdentifier>) {
        guard game.sprites.count != seen.count else { return }
        var kept: [LoomGameRules2D.Sprite] = []
        for s in game.sprites {
            if seen.contains(ObjectIdentifier(s.element)) { kept.append(s) } else { s.drawing?.remove() }
        }
        game.sprites = kept
        game.spriteIndex = Dictionary(uniqueKeysWithValues: kept.enumerated().map { (ObjectIdentifier($0.element.element), $0.offset) })
    }

    func atlasKey(_ image: String, _ pixels: LoomPixelArt?) -> String {
        guard let pixels else { return "image:" + image }
        return "pixels:" + image + ":" + String(pixels.indices.count) + ":" + String(pixels.palette.count)
    }

    func registerAtlas(_ image: String, pixels: LoomPixelArt?) -> String {
        let key = atlasKey(image, pixels)
        loadAtlas(key, image, pixels)
        return key
    }

    func playSprite(_ id: String, _ clip: String, restart: Bool) {
        for i in game.sprites.indices where game.sprites[i].element.style.id == id {
            guard let k = game.sprites[i].sheet.clipIndex(clip) else { continue }
            game.sprites[i].animator.play(k, restart: restart)
            let sprite = game.sprites[i]
            game.sprites[i].animator.start(sprite.sheet) { c, n in self.queueSpriteEvent(sprite, c, n) }
            showSprite(i)
        }
    }
}
