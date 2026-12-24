import Foundation
import LoomCore
import LoomUI

public protocol LoomPhysicsHost: LoomFrameDriver {
    var runtime: LoomRuntime { get }
    var trust: LoomTrust { get }
    var effectBudget: LoomEffectBudget? { get }
    var physicsSimulation: LoomPhysicsSimulation? { get }
    var pixelsPerPoint: CGFloat { get }
    func physicsPoint(_ point: CGPoint, in container: Element) -> CGPoint?
    func interactiveElement(at point: CGPoint) -> Element?
    func element(withId id: String) -> Element?
    func handlePhysics(_ name: String, _ arguments: [Value])
    func physicsPictureChanged()
    func updateNow()
}

extension LoomPhysicsHost {
    public var pixelsPerPoint: CGFloat { 2 }
    public func physicsPictureChanged() {}
}

public enum Loom2D {
    public static let maxBodies: [LoomTrust: Int] = [.untrusted: 200, .user: 1000, .app: 4000]
    public static let maxTicksPerSecond: [LoomTrust: Double] = [.untrusted: 15, .user: 30, .app: 60]
    public static let minReadBackMs: [LoomTrust: Double] = [.untrusted: 100, .user: 16, .app: 0]
    public static let maxJointsPerWorld: [LoomTrust: Int] = [.untrusted: 100, .user: 1000, .app: 4000]
    private static var registered = false

    public static func registerFunctions() {
        guard !registered else { return }
        registered = true
        for f in LoomStandardLibrary.p2d.functions {
            let name = f.name
            switch f.kind {
            case .action:
                LoomStandardLibrary.pluginActions[name] = { args, call in
                    (call.origin as? LoomPhysicsHost)?.physicsSimulation?.perform(name, args)
                }
            case .pure:
                LoomStandardLibrary.scopedPluginQueries[name] = { args, origin in
                    (origin as? LoomPhysicsHost)?.physicsSimulation?.query(name, args) ?? .null
                }
            case .source:
                LoomStandardLibrary.pluginSources[name] = { args, call, emit in
                    (call.origin as? LoomPhysicsHost)?.physicsSimulation?.watch(name, args, emit) ?? {}
                }
            case .async:
                break
            }
        }
    }
}

public struct LoomPhysicsStats {
    public var bodies = 0
    public var awake = 0
    public var frames = 0
    public var steps = 0
    public var lastFrameMs: Double = 0
    public var maxFrameMs: Double = 0
    public var totalFrameMs: Double = 0
    public var running = false
    public var paused = false
    public var particles = 0
    public var metalParticles = false
    public var joints = 0
    public var ticks = 0
    public var readBacks = 0
    public var drawableWaitMs: Double = 0
    public var runs = 0
    public var refusedRuns = 0
    public var runSeconds: Double = 0
    public var frozen = false
    public var continuous = false
    public var pause = ""
    public var cpuMillisecondsLastSecond: Double = 0
    public var movingBodies = 0
    public var refusedBodies = 0
    public var worlds = 1
}
