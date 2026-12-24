import Foundation
import LoomCore

#if LOOM_PORTABLE
public typealias LoomHostedLayerPlatform = AnyObject
public typealias LoomLayerProviderPlatform = AnyObject
#endif

public protocol LoomHostedLayer: LoomHostedLayerPlatform {
    var mountLayer: LoomHostLayer { get }
    func mount(in host: LoomHost?)
    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomColorSpace, theme: LoomTheme)
    var playsMedia: Bool { get }
    var playbackVisibleAncestorID: String? { get }
    var playsInBackgroundWindow: Bool { get }
    func setPlayable(_ playable: Bool)
}

public extension LoomHostedLayer {
    var playsMedia: Bool { false }
    var playbackVisibleAncestorID: String? { nil }
    var playsInBackgroundWindow: Bool { false }
    func setPlayable(_ playable: Bool) {}
}

public protocol LoomLayerProvider: LoomHostedLayer, LoomLayerProviderPlatform {
    var nativeContent: LoomHostLayer { get }
    func attached(to host: LoomHost?)
}

public extension LoomLayerProvider {
    var mountLayer: LoomHostLayer { nativeContent }

#if LOOM_PORTABLE
    func mount(in host: LoomHost?) { attached(to: host) }
    func attached(to host: LoomHost?) {}
#endif
}

public protocol LoomHostedPlaybackLayer: LoomHostedLayer {
    var onPlaybackEvent: ((Value) -> Void)? { get set }
}

public protocol LoomHostedHitShape: LoomHostedLayer {
    func takesPointer(at point: CGPoint) -> Bool
}

public protocol LoomHostedMotionLayer: LoomHostedLayer {
    func resize(to size: CGSize, curve: LoomCurve?)
    func setShown(_ shown: Bool)
}

public extension LoomHostedMotionLayer {
    func setShown(_ shown: Bool) {}
}

public typealias LoomHostedLayerFactory = (_ element: Element) -> LoomHostedLayer?
public typealias LoomHostedLayerFilter = (_ element: Element) -> Bool
