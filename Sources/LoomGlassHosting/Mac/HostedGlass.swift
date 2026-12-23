import AppKit

public struct LoomGlassTransition {
    public var duration: Double
    public var timingFunction: CAMediaTimingFunction

    public init(duration: Double, timingFunction: CAMediaTimingFunction) {
        self.duration = duration
        self.timingFunction = timingFunction
    }
}

public protocol LoomHostedGlass: AnyObject {
    var providesHost: Bool { get }
    var view: NSView { get }
    func update(_ spec: LoomGlassSpec, size: CGSize, transition: LoomGlassTransition?)
    func update(_ spec: LoomGlassSpec, size: CGSize, transition: LoomGlassTransition?, layout: LoomHostedGlassLayout)
}

public extension LoomHostedGlass {
    var providesHost: Bool { false }

    func update(_ spec: LoomGlassSpec, size: CGSize, transition: LoomGlassTransition?, layout: LoomHostedGlassLayout) {
        update(spec, size: size, transition: transition)
    }
}

public typealias LoomGlassFactory = (_ spec: LoomGlassSpec) -> LoomHostedGlass?

public protocol LoomHostedGlassGroup: AnyObject {
    var view: NSView { get }
    func add(_ glass: LoomHostedGlass)
    func remove(_ glass: LoomHostedGlass)
    func setOrder(_ glasses: [LoomHostedGlass]) -> Bool
    func place(_ glass: LoomHostedGlass, frame: CGRect, transition: LoomGlassTransition?) -> [CALayer]
    func press(_ glass: LoomHostedGlass, transform: CATransform3D, spring: LoomSpring?)
    func layout(size: CGSize)
}

public typealias LoomGlassGroupFactory = (_ spacing: CGFloat) -> LoomHostedGlassGroup?
