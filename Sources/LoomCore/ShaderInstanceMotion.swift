public final class LoomInstanceMotion {
    public private(set) var shown: [[Float]] = []
    private var velocity: [[Float]] = []
    private var from: [[Float]] = []
    private var target: [[Float]] = []
    private var curve: LoomCurve?
    private var elapsed: Double = 0

    public init() {}

    public var isMoving: Bool { curve != nil }

    public func retarget(old: [LoomShaderInstanceSpec], new: [LoomShaderInstanceSpec], curve: LoomCurve?) {
        let targets = new.map { $0.values.count == LoomShaderInstanceSpec.fieldCount ? $0.values : LoomShaderInstanceSpec.defaults }
        let zero = [Float](repeating: 0, count: LoomShaderInstanceSpec.fieldCount)
        guard let curve, !shown.isEmpty else {
            shown = targets
            from = targets
            target = targets
            velocity = Array(repeating: zero, count: targets.count)
            self.curve = nil
            return
        }
        var index: [String: Int] = [:]
        index.reserveCapacity(old.count)
        for (i, instance) in old.enumerated() { index[instance.key ?? "#\(i)"] = i }
        var starts: [[Float]] = []
        var speeds: [[Float]] = []
        starts.reserveCapacity(new.count)
        speeds.reserveCapacity(new.count)
        for (i, instance) in new.enumerated() {
            if let j = index[instance.key ?? "#\(i)"], j < shown.count {
                starts.append(shown[j])
                speeds.append(j < velocity.count ? velocity[j] : zero)
            } else {
                starts.append(targets[i])
                speeds.append(zero)
            }
        }
        shown = starts
        from = starts
        velocity = speeds
        target = targets
        elapsed = 0
        self.curve = starts == targets ? nil : curve
    }

    public func step(_ dt: Double) {
        guard let curve, dt.isFinite, dt >= 0 else { return }
        elapsed += dt
        if case let .spring(mass, stiffness, damping, _) = curve.kind {
            guard elapsed >= curve.delay else { return }
            let seconds = min(dt, 1)
            let substeps = max(1, Int((seconds * 240).rounded(.up)))
            let h = Float(seconds) / Float(substeps)
            let m = Float(max(0.01, mass)), k = Float(stiffness), c = Float(damping)
            var moving = false
            for i in shown.indices {
                for j in 0..<LoomShaderInstanceSpec.fieldCount {
                    let goal = target[i][j]
                    var x = shown[i][j], v = velocity[i][j]
                    guard x != goal || v != 0 else { continue }
                    for _ in 0..<substeps {
                        v += (-k * (x - goal) - c * v) / m * h
                        x += v * h
                    }
                    if !x.isFinite || !v.isFinite || (abs(x - goal) < 0.001 * max(1, abs(goal)) && abs(v) < 0.01 * max(1, abs(goal))) {
                        x = goal
                        v = 0
                    } else {
                        moving = true
                    }
                    shown[i][j] = x
                    velocity[i][j] = v
                }
            }
            if !moving { self.curve = nil }
            return
        }
        let total = curve.duration + curve.delay
        if elapsed >= total {
            shown = target
            self.curve = nil
            return
        }
        let p = Float(curve.progress(at: elapsed))
        let previous = shown
        for i in shown.indices {
            for j in 0..<LoomShaderInstanceSpec.fieldCount {
                shown[i][j] = from[i][j] + (target[i][j] - from[i][j]) * p
                if dt > 0 { velocity[i][j] = (shown[i][j] - previous[i][j]) / Float(dt) }
            }
        }
    }
}
