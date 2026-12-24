import Foundation
import LoomCore
import LoomGame

extension LoomPhysicsSimulation {
    func performGame(_ name: String, _ args: [Value]) -> Bool {
        switch name {
        case "p2d.play":
            guard let id = args.first?.asString, let clip = args.count > 1 ? args[1].asString : nil else { return true }
            playSprite(id, clip, restart: args.count > 2 && args[2].isTruthy)
        case "p2d.cameraShake":
            game.rig.shake(max(0, min(1, args.finiteFloat(at: 0) ?? 0.5)))
        case "p2d.setTile":
            guard let x = args.finiteFloat(at: 0), let y = args.finiteFloat(at: 1), let gid = args.finiteFloat(at: 2), gid >= 0, gid < Float(1 << 28) else { return true }
            setTile(CGPoint(x: CGFloat(x), y: CGFloat(y)), gid: UInt32(gid), layer: args.count > 3 ? args[3].asString : nil)
        default:
            return false
        }
        startIfNeeded()
        host?.physicsPictureChanged()
        return true
    }

    func queryGame(_ name: String, _ args: [Value]) -> Value? {
        switch name {
        case "p2d.camera":
            guard game.camera != nil else { return .null }
            let r = visibleRect()
            return .record(LoomRecord(pairs: [("x", .double(Double(r.minX))), ("y", .double(Double(r.minY))), ("w", .double(Double(r.width))), ("h", .double(Double(r.height)))]))
        case "p2d.path":
            guard let x1 = args.finiteDouble(at: 0), let y1 = args.finiteDouble(at: 1), let x2 = args.finiteDouble(at: 2), let y2 = args.finiteDouble(at: 3) else { return .null }
            return path(from: CGPoint(x: x1, y: y1), to: CGPoint(x: x2, y: y2), diagonal: args.count > 4 ? args[4].isTruthy : true)
        case "p2d.tile":
            guard let x = args.finiteDouble(at: 0), let y = args.finiteDouble(at: 1), let hit = tilemapAt(CGPoint(x: x, y: y), layer: args.count > 2 ? args[2].asString : nil) else { return .int(0) }
            return .int(Int(game.tilemaps[hit.index].map.layers[hit.layer].gid(hit.x, hit.y) & LoomTilemap.gidMask))
        case "p2d.objects":
            return mapObjects(args.first?.asString)
        default:
            return nil
        }
    }
}
