import Foundation
import LoomCore
import LoomGame
import LoomSIMD

enum P2Spec {
    static func float(_ v: Value?, _ fallback: Float, _ range: ClosedRange<Float>) -> Float {
        guard let d = v?.asDouble, d.isFinite else { return fallback }
        return min(max(Float(d), range.lowerBound), range.upperBound)
    }

    static func vec(_ v: Value?) -> V2? {
        guard let l = v?.asList, l.count == 2, let x = l[0].asDouble, let y = l[1].asDouble, x.isFinite, y.isFinite else { return nil }
        return V2(Float(max(-20_000, min(20_000, x))), Float(max(-20_000, min(20_000, y))))
    }

    static func worldSize(_ v: Value?) -> CGSize? {
        guard let w = v?.asList, w.count == 2, let x = w[0].asDouble, let y = w[1].asDouble, x.isFinite, y.isFinite, x > 0, y > 0 else { return nil }
        return CGSize(width: min(x, 1_000_000), height: min(y, 1_000_000))
    }
}

struct P2Camera: Equatable {
    var target = ""
    var fixed: V2?
    var zoom: Float = 1
    var boundsRect: SIMD4<Float>?

    init(_ v: Value, worldSize: CGSize?, rig: inout LoomCameraRig) {
        rig.smoothing = 0.15
        rig.deadZone = .zero
        rig.lookAhead = .zero
        rig.lookAheadSmoothing = 0.3
        rig.shakeAmplitude = SIMD3(10, 10, 0)
        rig.shakeDecay = 1.6
        var kind = v.asString ?? "follow"
        if case let .record(cr) = v {
            kind = cr["case"]?.asString ?? kind
            target = cr["_0"]?.asString ?? ""
            rig.smoothing = P2Spec.float(cr["smoothing"], 0.15, 0...5)
            if let d = P2Spec.vec(cr["deadZone"]) { rig.deadZone = SIMD3(abs(d.x), abs(d.y), 0) }
            if let d = P2Spec.vec(cr["lookAhead"]) { rig.lookAhead = SIMD3(d.x, d.y, 0) } else if let n = cr["lookAhead"]?.asDouble, n.isFinite { rig.lookAhead = SIMD3(Float(n), 0, 0) }
            rig.lookAheadSmoothing = P2Spec.float(cr["lookAheadSmoothing"], 0.3, 0...5)
            zoom = P2Spec.float(cr["zoom"], 1, 0.1...8)
            if let s = cr["shake"]?.asDouble, s.isFinite { rig.shakeAmplitude = SIMD3(repeating: Float(max(0, min(s, 400)))) * SIMD3(1, 1, 0) }
            rig.shakeDecay = P2Spec.float(cr["shakeDecay"], 1.6, 0.01...20)
            if let b = cr["bounds"]?.asList, b.count == 4 {
                let n = b.map { Float($0.asDouble ?? 0) }
                if n.allSatisfy({ $0.isFinite }), n[2] > 0, n[3] > 0 { boundsRect = SIMD4(n[0], n[1], n[2], n[3]) }
            }
            if kind == "fixed" { fixed = P2Spec.vec(cr["at"]) ?? P2Spec.vec(cr["_0"]) }
        }
        if kind == "fixed" && fixed == nil { fixed = .zero }
        if boundsRect == nil, let w = worldSize { boundsRect = SIMD4(0, 0, Float(w.width), Float(w.height)) }
        rig.boundsMin = boundsRect.map { SIMD3($0.x, $0.y, 0) }
        rig.boundsMax = boundsRect.map { SIMD3($0.x + $0.z, $0.y + $0.w, 0) }
    }

    func viewHalf(_ size: CGSize) -> SIMD3<Float> {
        SIMD3(Float(size.width) / (2 * zoom), Float(size.height) / (2 * zoom), 0)
    }

    func snapped(_ center: CGPoint, scale: CGFloat) -> CGPoint {
        let step = CGFloat(zoom) * scale
        return CGPoint(x: (center.x * CGFloat(zoom) * scale).rounded() / step, y: (center.y * CGFloat(zoom) * scale).rounded() / step)
    }
}

struct P2CameraView: Equatable {
    var center: CGPoint
    var size: CGSize
    var zoom: Float

    var offset: CGPoint {
        let z = CGFloat(zoom)
        return CGPoint(x: -z * (center.x - size.width / 2), y: -z * (center.y - size.height / 2))
    }

    var contentOrigin: CGPoint {
        let z = CGFloat(zoom)
        return CGPoint(x: center.x - size.width / 2 / z, y: center.y - size.height / 2 / z)
    }

    var visible: CGRect {
        let w = size.width / CGFloat(zoom), h = size.height / CGFloat(zoom)
        return CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
    }

    func content(_ q: CGPoint) -> CGPoint {
        let z = CGFloat(zoom)
        return CGPoint(x: center.x + (q.x - size.width / 2) / z, y: center.y + (q.y - size.height / 2) / z)
    }

    func shown(_ p: V2) -> V2 {
        let half = V2(Float(size.width), Float(size.height)) / 2
        return (p - V2(Float(center.x), Float(center.y))) * zoom + half
    }
}

extension LoomPhysicsSimulation {
    func applyCameraConfig(_ v: Value?) {
        let g = game
        guard let v, v != .null else {
            if g.camera != nil { showCamera(nil) }
            g.camera = nil
            return
        }
        var rig = g.rig
        let cam = P2Camera(v, worldSize: g.worldSize, rig: &rig)
        rig.seed(config.seed)
        if g.camera?.target != cam.target || g.camera?.fixed != cam.fixed { g.cameraShown = CGPoint(x: CGFloat.nan, y: CGFloat.nan) }
        let restart = g.camera == nil || g.camera?.target != cam.target
        let moved = g.camera?.fixed != cam.fixed
        g.camera = cam
        g.rig = rig
        placeCamera(snap: restart || moved && config.paused, aim: moved)
    }

    func placeCamera(snap: Bool, aim: Bool) {
        guard let cam = game.camera else { return }
        game.rig.fit(viewHalf: cam.viewHalf(containerSize))
        guard snap || aim, let p = cameraTargetPoint() else { return }
        let target = SIMD3(Float(p.x), Float(p.y), 0)
        if snap { game.rig.reset(to: target) } else { game.rig.aim(at: target) }
    }

    func resizeCamera() {
        guard let cam = game.camera else { return }
        let centred = cam.target.isEmpty
        placeCamera(snap: game.rig.viewHalf == .zero || centred && config.paused, aim: centred)
    }

    var cameraView: P2CameraView? {
        guard let cam = game.camera, !game.cameraShown.x.isNaN else { return nil }
        return P2CameraView(center: game.cameraShown, size: containerSize, zoom: cam.zoom)
    }

    func cameraTargetPoint() -> CGPoint? {
        guard let cam = game.camera else { return nil }
        if let f = cam.fixed { return CGPoint(x: CGFloat(f.x), y: CGFloat(f.y)) }
        guard !cam.target.isEmpty else { return CGPoint(x: containerSize.width / 2, y: containerSize.height / 2) }
        if let i = body(named: cam.target) {
            let p = world.position(bodies[i].id) * config.scale
            return CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
        }
        if let e = host?.element(withId: cam.target), let c = container {
            var o = CGPoint(x: e.frame.midX + e.style.offsetX, y: e.frame.midY + e.style.offsetY)
            var p = e.parent
            while let x = p, x !== c { o.x += x.frame.minX; o.y += x.frame.minY; p = x.parent }
            return o
        }
        return nil
    }

    func stepCamera(_ h: Float) {
        guard let cam = game.camera else { return }
        game.rig.viewHalf = cam.viewHalf(containerSize)
        guard let p = cameraTargetPoint() else { return }
        var v = SIMD3<Float>(0, 0, 0)
        if !cam.target.isEmpty, let i = body(named: cam.target) {
            let bv = world.linearVelocity(bodies[i].id) * config.scale
            v = SIMD3(bv.x, bv.y, 0)
        }
        game.rig.step(target: SIMD3(Float(p.x), Float(p.y), 0), velocity: v, dt: h)
    }

    func cameraCenter(_ alpha: Float) -> CGPoint? {
        guard game.camera != nil, game.rig.started else { return nil }
        let c = game.rig.interpolated(alpha)
        return CGPoint(x: CGFloat(c.x), y: CGFloat(c.y))
    }

    func applyCamera(_ alpha: Float) {
        guard let cam = game.camera, container != nil else { return }
        if !game.rig.started, let p = cameraTargetPoint() {
            game.rig.viewHalf = cam.viewHalf(containerSize)
            game.rig.reset(to: SIMD3(Float(p.x), Float(p.y), 0))
        }
        guard let center = cameraCenter(alpha) else { return }
        let z = CGFloat(cam.zoom)
        let snapped = cam.snapped(center, scale: host?.pixelsPerPoint ?? 2)
        guard snapped != game.cameraShown || z != game.cameraZoomShown || containerSize != game.cameraSizeShown,
              showCamera(P2CameraView(center: snapped, size: containerSize, zoom: cam.zoom)) else { return }
        game.cameraShown = snapped
        game.cameraSizeShown = containerSize
        game.cameraZoomShown = z
    }

    func shownPoint(_ p: V2) -> V2 { cameraView?.shown(p) ?? p }

    func visibleRect() -> CGRect { cameraView?.visible ?? CGRect(origin: .zero, size: containerSize) }
}
