import Foundation
import LoomCore
import LoomGame
import LoomSIMD

protocol P2GameDrawing: AnyObject {
    func remove()
}

class LoomGameRules2D {
    struct Sprite {
        let element: Element
        var spec: Value = .null
        var sheet: LoomSpriteSheet
        var atlas: String
        var animator = LoomSpriteAnimator(clip: 0)
        var clip: String?
        var flip: Bool?
        var playing = true
        var drawing: P2GameDrawing?
    }

    struct Tilemap {
        weak var element: Element?
        var spec: Value = .null
        var mapValue: Value
        var map: LoomTilemap
        var scale: Float = 1
        var origin: CGPoint
        var draw: Set<String>?
        var collide = true
        var category: UInt32 = 1
        var mask: UInt32 = .max
        var friction: Float = 0.6
        var atlasKeys: [String]
        var bodies: [Int32] = []
        var dirty: [Bool] = []
        var anyDirty = true
        var changes: [Int] = []
        private(set) var lastChange = 0
        var triggers: [String] = []
        var blocked: [UInt8]?
        var collisionCodes: LoomTileCodeTable?
        var drawing: P2GameDrawing?
        var layout: P2TileLayout { P2TileLayout(map, origin: origin, scale: scale) }
        var columns: Int { layout.columns }
        var rows: Int { layout.rows }

        private static var changeCount = 0

        mutating func changed(chunk: Int? = nil) {
            Self.changeCount += 1
            lastChange = Self.changeCount
            if let chunk { changes[chunk] = lastChange } else { changes = Array(repeating: lastChange, count: columns * rows) }
        }
    }

    static let chunkTiles = P2TileLayout.chunkTiles

    var clock = LoomFixedClock(hz: 120)
    var tickEvery = Int.max
    var fixedTicking = false
    var declaredLayers: [String] = []
    var layerNames: [String] = []
    var worldSize: CGSize?
    var controllers: [P2Controller] = []
    private var controllerIndices: [Int32: Int] = [:]
    var heldKeys: Set<String> = []
    var notes: [(String, [Value])] = []
    var camera: P2Camera?
    var rig = LoomCameraRig()
    var cameraShown = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    var cameraZoomShown: CGFloat = 1
    var cameraSizeShown = CGSize.zero
    var sprites: [Sprite] = []
    var spriteIndex: [ObjectIdentifier: Int] = [:]
    var tilemaps: [Tilemap] = []
    var tilemapIndex: [ObjectIdentifier: Int] = [:]
    var tileBodies: [Int32: Int] = [:]
    var arts: [String: LoomPixelArt] = [:]
    let pathfinder = LoomGridPathfinder()
    var pathScratch: [SIMD2<Int32>] = []

    var wantsClock: Bool {
        !controllers.isEmpty || fixedTicking || sprites.contains(where: Self.animates) || (camera != nil && !rig.settled)
    }

    private static func animates(_ sprite: Sprite) -> Bool {
        guard sprite.playing, sprite.animator.speed > 0, !sprite.animator.finished, sprite.sheet.clips.indices.contains(sprite.animator.clip) else { return false }
        return sprite.sheet.clips[sprite.animator.clip].fps > 0
    }

    var atlasArea: Int { arts.values.reduce(0) { $0 + $1.width * $1.height } }
    func holdsAtlas(_ key: String) -> Bool { arts[key] != nil }

    func bits(_ v: Value?) -> UInt32? {
        LoomGameValues.layerBits(v, names: &layerNames, limit: 29)
    }

    func controllerIndex(_ body: Int32) -> Int? {
        controllerIndices[body]
    }

    func setController(_ controller: P2Controller) {
        if let index = controllerIndices[controller.body] {
            controllers[index] = controller
        } else {
            controllerIndices[controller.body] = controllers.count
            controllers.append(controller)
        }
    }

    func removeController(_ body: Int32) {
        guard let index = controllerIndices.removeValue(forKey: body) else { return }
        controllers.remove(at: index)
        for shifted in index..<controllers.count {
            controllerIndices[controllers[shifted].body] = shifted
        }
    }
}
