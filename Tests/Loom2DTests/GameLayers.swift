import LoomUI
@testable import Loom2D

extension LoomGameRules2D.Sprite {
    var layer: LoomPluginLayer { (drawing as! LoomSpriteLayer).layer }
    var shown: Int32 { (drawing as! LoomSpriteLayer).shown }
}

extension LoomGameRules2D.Tilemap {
    var chunks: [Int: LoomTilemapLayers.Chunk] { (drawing as! LoomTilemapLayers).chunks }
}
