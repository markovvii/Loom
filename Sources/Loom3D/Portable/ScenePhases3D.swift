import Foundation
import LoomSIMD

struct ScenePhases3D {
    static let clockWrap: Double = 4096
    private static let gustEase: Double = 0.6

    private var time: Double?
    private(set) var gust: Double = 1
    private(set) var wind: Double = 1
    private(set) var gustTurns: Double = 0
    private(set) var sway: Double = 0
    private(set) var clouds = SIMD2<Double>(0, 0)
    private(set) var direction = F3(0.94, 0, 0.34)

    mutating func advance(_ scene: Scene3DModel, gust target: Float, cloudSpeed: F3? = nil) {
        let flat = F3(scene.wind.x, 0, scene.wind.z)
        let strength = simd_length(flat)
        direction = strength > 1e-3 ? simd_normalize(flat) : F3(0.94, 0, 0.34)
        let factor = Double(strength > 1e-3 ? min(2, 0.4 + strength * 0.3) : 1)
        func cloudVelocity(_ gust: Double) -> SIMD2<Double> {
            if let speed = cloudSpeed { return SIMD2(Double(speed.x), Double(speed.z)) }
            guard simd_length(scene.wind) > 1e-3 else { return SIMD2(1.2, 0.4) }
            return SIMD2(Double(scene.wind.x), Double(scene.wind.z)) * gust
        }
        let now = scene.time
        if let last = time, now >= last, now - last < 5 {
            let dt = now - last
            let ease = 1 - exp(-dt / Self.gustEase)
            wind += (factor - wind) * ease
            gust += (Double(target) - gust) * ease
            gustTurns += 0.55 * wind * gust * dt
            sway = (sway + 1.05 * gust * dt).truncatingRemainder(dividingBy: 2 * .pi)
            clouds -= cloudVelocity(gust) * dt
        } else {
            wind = factor
            gust = Double(target)
            gustTurns = 0.55 * wind * gust * now
            sway = (1.05 * gust * now).truncatingRemainder(dividingBy: 2 * .pi)
            clouds = -cloudVelocity(gust) * now
        }
        time = now
    }
}
