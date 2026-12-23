import Foundation
import LoomSIMD
import LoomCore

extension LoomScenePlugin {
    func queryCustom(_ name: String, _ args: [Value]) -> Value? {
        guard name == "g3d.tickBudget" else { return nil }
        let b = game.budget
        return .record(["budgetMs": .double(b.budgetMs), "lastMs": .double(b.lastMs), "maxMs": .double(b.maxMs),
                        "frozen": .bool(b.frozen), "diagnostic": .string(b.diagnostic)])
    }

    func performCustom(_ name: String, _ args: [Value]) -> Bool {
        guard name == "g3d.setCamera" else { return false }
        if let eye = Scene3DModel.commandVector(args.first), let target = Scene3DModel.commandVector(args.count > 1 ? args[1] : nil) {
            var up = Scene3DModel.commandVector(args.count > 2 ? args[2] : nil) ?? F3(0, 1, 0)
            up = simd_length(up) > 1e-6 ? simd_normalize(up) : F3(0, 1, 0)
            let fov = args.clampedFloat(at: 3, in: 1...170)
            cameraOverride = (eye, target, up, fov)
        } else {
            cameraOverride = nil
        }
        needsDraw = true
        schedule()
        return true
    }
}
