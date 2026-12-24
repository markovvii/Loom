@_exported import LoomGlassHosting
import LoomCore
import LoomCoreAnimationCA
import LoomGeometry

public typealias LoomSlotViewProvider = LoomViewProvider
public typealias LoomSlotHostProvider = LoomNativeHostProvider

public extension LoomNativeControl {
    var mountHost: LoomHost { view }
}

extension LoomNativeControl {
    func removeHostedView() { view.removeFromSuperview() }
}

public extension LoomNativeSlot {
    func applySlot(_ element: Element) { LoomSlotSurface.apply(element, to: mountHost) }

    func move(to frame: CGRect, curve: LoomCurve?) {
        let host = mountHost
        guard let curve, curve.duration > 0, let layer = host.hostLayer else {
            host.frame = frame
            return
        }
        LoomCurve.update(layer, properties: [.position, .bounds], curve: curve) { host.frame = frame }
    }
}

extension LoomViewSlot: LoomNativeHostProvider {}
extension LoomHostedControl: LoomNativeHostSlot {}

public protocol LoomNativeTextInput: LoomNativeControl, LoomResponderProvider {
    var onSubmit: ((String) -> Void)? { get set }
    func shake()
    func shake(silent: Bool)
}

public extension LoomNativeTextInput {
    func shake(silent: Bool) { shake() }
}

open class LoomHostedArtwork: LoomInlineMedia, LoomLayerProvider, LoomAttachedContent {
    public let nativeContent: LoomHostLayer
    public let playsMedia: Bool
    public let playbackVisibleAncestorID: String?
    public private(set) weak var attachedHost: LoomHost?
    public private(set) var isPlayable = false
    public private(set) var colorSpace = CGColorSpaceCreateDeviceRGB()

    public init(_ layer: LoomHostLayer = SimpleLayer(), playsMedia: Bool = true, visibleAncestor: String? = nil) {
        (nativeContent, self.playsMedia, playbackVisibleAncestorID) = (layer, playsMedia, visibleAncestor)
    }

    open func arrange(_ element: Element, size: CGSize, scale: CGFloat, theme: LoomTheme) {}
    open func hostChanged() {}
    open func playbackChanged() {}

    public func update(_ element: Element, size: CGSize, scale: CGFloat, space: CGColorSpace, theme: LoomTheme) {
        colorSpace = space
        arrange(element, size: size, scale: scale, theme: theme)
    }

    public func attached(to host: LoomHost?) {
        attachedHost = host
        hostChanged()
    }

    public func setPlayable(_ playable: Bool) {
        isPlayable = playable
        playbackChanged()
    }

    public func containsPointer(exposed: Bool = true) -> Bool {
        guard let host, let window = host.window, let root = host.layer, layer.superlayer != nil else { return false }
        let location = window.mouseLocationOutsideOfEventStream, point = host.convert(location, from: nil)
        guard host.visibleRect.contains(point), layer.convert(layer.bounds, to: root).contains(point) else { return false }
        return !exposed || window.contentView?.hitTest(location)?.isDescendant(of: host) == true
    }
}

public extension Element {
    var isMounted: Bool { (renderObject as? LoomHostLayer)?.appKitLayer?.superlayer != nil }
}

extension LoomView {
    var ownHit: AnyObject { self }
    var isHosted: Bool { superview != nil }

    func routedHit(_ point: CGPoint, standard: () -> LoomHost?) -> LoomHost? {
        let hit = routeHit(at: convert(point, from: superview), overflowing: { overflowingChildHit(point) },
                           native: { resolveNativeHit(standard(), point: point, root: self, rootHit: self) })
        return hit as? LoomHost
    }

    private func overflowingChildHit(_ point: CGPoint) -> LoomHost? {
        guard !childDocuments.isEmpty else { return nil }
        for control in natives.values {
            guard let control = control as? LoomChildDocumentControl, control.drawsOutsideFrame, control.hitPolicy != .none else { continue }
            let child = control.child
            guard let host = child.superview, !child.isHiddenOrHasHiddenAncestor else { continue }
            let inHost = host.convert(point, from: superview)
            guard !child.frame.contains(inHost) else { continue }
            let local = child.convert(inHost, from: host)
            for sub in child.subviews.reversed() where !sub.isHidden {
                if let hit = sub.hitTest(local) { return hit }
            }
            if control.hitPolicy == .view, child.interactiveElement(at: local) != nil { return child }
        }
        return nil
    }

    func resolveNativeHit(_ hit: LoomHost?, point: CGPoint, root: LoomHost, rootHit: LoomHost?) -> LoomHost? {
        guard let hit, hit !== root, !natives.isEmpty else { return hit }
        guard let hit = hit.appKitView, let root = root.appKitView else { return nil }
        let outer = root.superview, clippedAt = root === self && !clipOwners.isEmpty ? convert(point, from: superview) : nil
        return LoomNativeHitWalk(
            root: root, rootHit: rootHit?.appKitView, owner: self,
            parent: { $0.superview },
            children: { $0.subviews },
            passes: { view, isHitItself in
                self.natives.first { $0.value.view === view }.map { self.passesHits($0.key, $0.value.hitPolicy, isHitItself: isHitItself, clippedAt: clippedAt) }
            },
            hit: { $0.hitTest($1.convert(point, from: outer)) },
            raisedHit: { view in
                guard let raised = view as? LoomRaisedView, let owner = raised.owner as? LoomView, !raised.isHidden else { return nil }
                return owner.renderer.raisedHit(raised.convert(point, from: outer), in: raised.content) ? owner : nil
            }
        ).resolve(hit)
    }
}
