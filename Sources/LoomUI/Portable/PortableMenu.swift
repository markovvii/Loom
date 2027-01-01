#if LOOM_PORTABLE
import CLoomBridge
import Foundation
import LoomCore
import LoomCoreAnimation
import LoomGeometry
import LoomNavigation

public final class LoomMenuPanel: LoomHostView {
    public typealias Backdrop = LoomMenuBackdrop
    public typealias Shadow = LoomMenuShadow

    public static let cornerRadius: CGFloat = LoomMenuSubtree.cornerRadius
    public static let appearScale = LoomMenuBubble.appearScale
    public static let submenuAppearScale: CGFloat = LoomMenuSubtree.submenuAppearScale
    public static let fadeDuration = LoomMenuBubble.fadeDuration
    public static var motion: LoomMenuMotion?
    package static var dismissDuration: Double { motion?.hide ?? fadeDuration }
    public static var supportsGlass: Bool { false }

    public let content: LoomHostView
    public let backdrop: Backdrop
    public var view: LoomHostView { self }
    public let materialView: LoomHostView?
    public var clipsContentHitsToReveal = false
    public var bodyRect: CGRect? { didSet { if bodyRect != oldValue { relayout() } } }
    public var backdropRect: CGRect? { didSet { if backdropRect != oldValue { relayout() } } }
    private var dark: Bool, limit: CGRect?
    private let fill = LoomHostView(frame: .zero)
    private let shadow: LoomMenuShadowLayer?
    private let edges: [SimpleLayer]
    package var moved: ((LoomInputEvent) -> Void)?
    package var exited: ((LoomInputEvent) -> Void)?

    public init(content: LoomHostView, backdrop: Backdrop, dark: Bool = false, fill: LoomColor, glassTint: LoomColor? = nil, scale: CGFloat = 2, cornerRadius: CGFloat = LoomMenuPanel.cornerRadius, rim: Bool = true, shadow: Shadow? = .menu, glassHostsContent: Bool = true, rasterizesVeil: Bool = true) {
        (self.content, self.dark) = (content, dark)
        self.backdrop = backdrop == .glass ? .blur : backdrop
        self.shadow = shadow.map { LoomMenuShadowLayer(radius: $0.radius, opacity: $0.opacity, drop: $0.drop) }
        edges = rim ? [SimpleLayer(), SimpleLayer()] : []
        materialView = self.backdrop == .blur ? LoomMenuMaterial(frame: .zero) : nil
        super.init(frame: CGRect(origin: .zero, size: content.frame.size))
        (self.cornerRadius, masksToBounds) = (cornerRadius, false)
        self.fill.backgroundColor = fill
        for part in [materialView, self.fill].compactMap({ $0 }) {
            (part.cornerRadius, part.isEventLess) = (cornerRadius, true)
            addSubview(part)
        }
        (content.cornerRadius, content.masksToBounds) = (cornerRadius, true)
        addSubview(content)
        for edge in edges { edge.zPosition = 1 }
        for part in [self.shadow].compactMap({ $0 }) + edges { layer?.addSublayer(part) }
        relayout()
    }

    required convenience init(frame: CGRect) { self.init(content: LoomHostView(frame: frame), backdrop: .veil, fill: .clear, cornerRadius: Self.cornerRadius) }

    package func wear(dark: Bool, fill: LoomColor) {
        self.dark = dark
        self.fill.backgroundColor = fill
        relayout()
    }

    public override func frameSizeDidChange(from previous: CGSize) {
        super.frameSizeDidChange(from: previous)
        relayout()
    }

    private func relayout() {
        func gray(_ white: Double, _ alpha: Double = 1) -> LoomColor { .loomSRGB(red: white, green: white, blue: white, alpha: alpha) }
        let layout = LoomMenuPanelLayout(bounds: bounds, body: bodyRect, collapsed: backdropRect, radius: cornerRadius, glass: false, hosts: false, dark: dark)
        limit = layout.limit
        materialView?.frame = layout.effect.tokenRect
        (materialView as? LoomMenuMaterial)?.dark = dark
        fill.frame = layout.content.tokenRect
        content.frame = layout.content.tokenRect
        shadow?.update(roundedRect: layout.shape.tokenRect, cornerRadius: cornerRadius)
        for (line, edge) in zip(edges, [layout.rim, layout.hairline]) {
            (line.frame, line.cornerRadius) = (edge.frame.tokenRect, edge.radius)
            (line.borderWidth, line.borderColor) = (edge.width, gray(edge.gray, edge.alpha))
        }
    }

    public override func hitTest(_ point: CGPoint) -> LoomHostView? {
        guard let hit = super.hitTest(point) else { return nil }
        guard clipsContentHitsToReveal, hit === content || hit.isDescendant(of: content) else { return hit }
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        let mask = content.shownMask
        if limit?.contains(local) != false, content.shownFrame.contains(local),
           LoomHitClip.contains(content.convert(local, from: self), in: mask?.frame ?? content.bounds, radius: mask?.radius ?? content.cornerRadius) { return hit }
        return limit == nil ? subviews.reversed().lazy.filter { $0 !== self.content }.compactMap { $0.hitTest(local) }.first ?? self : self
    }

    public func animateReveal(_ track: LoomKeyframes, completion: (() -> Void)? = nil) {
        let options = LoomKeyframeMirrorOptions(maximumDuration: track.duration, maximumRepeats: 1)
        materialView?.applyKeyframes(track, options, completion: nil)
        content.applyKeyframes(track, options) { [weak content, weak materialView] in
            materialView?.removeKeyframes()
            content?.removeKeyframes()
            completion?()
        }
    }

    public func animateShow(anchor: CGPoint, fromScale: CGFloat = LoomMenuPanel.appearScale) {
        if let show = Self.motion?.show { return appear(from: 0, in: show) }
        var growth = LoomMenuGrowth(from: anchor, in: bounds, flipped: true)
        (growth.scale, growth.radius) = (fromScale, cornerRadius)
        LoomMenuPlayer(growth).grow(layer, parts: [materialView?.layer, fill.layer, content.layer, edges.first], hairline: edges.last)
    }
}

package final class LoomMenuMaterial: LoomHostView {
    package var dark = false { didSet { if dark != oldValue { LoomHostMotion.requestFrame(in: window, reason: 134) } } }
}

public final class LoomMenuShadowLayer: SimpleLayer {
    package private(set) var look = LoomMenuShadow.menu
    package private(set) var corner: CGFloat = 0 { didSet { if corner != oldValue { changed() } } }

    public init(radius: CGFloat, opacity: Float, drop: CGFloat = 0) {
        (look.radius, look.opacity, look.drop) = (radius, opacity, drop)
        super.init()
    }

    public func update(roundedRect shape: CGRect, cornerRadius: CGFloat) {
        isHidden = shape.isEmpty
        (frame, corner) = (shape.insetBy(dx: -LoomMenuPlacement.shadowInset, dy: -LoomMenuPlacement.shadowInset), min(cornerRadius, shape.width / 2, shape.height / 2))
    }

    package var hole: LoomShownMask { LoomShownMask(frame: CGRect(origin: .zero, size: bounds.size).insetBy(dx: LoomMenuPlacement.shadowInset, dy: LoomMenuPlacement.shadowInset), radius: corner, isInverted: true) }
}

private struct LoomMenuPlayer {
    private let grown: LoomMenuGrown, frames: [LoomMenuFrame]

    init(_ growth: LoomMenuGrowth) { (grown, frames) = growth.frames() }

    private func play(_ layer: SimpleLayer?, _ values: [String: (LoomMenuFrame) -> Double]) {
        let shown = LoomKeyframes(values: values.mapValues { frames.map($0) }, times: frames.map(\.fraction), duration: grown.seconds)
        layer?.applyKeyframes(shown, LoomKeyframeMirrorOptions(maximumDuration: grown.seconds, maximumRepeats: 1), completion: nil)
    }

    func grow(_ layer: SimpleLayer?, parts: [SimpleLayer?] = [], hairline: SimpleLayer? = nil) {
        play(layer, ["x": { $0.x }, "y": { $0.y }, "scale": { $0.scale }, "opacity": { $0.opacity }])
        guard grown.morphs else { return }
        for part in parts { play(part, ["cornerRadius": { $0.radius }]) }
        play(hairline, ["cornerRadius": { $0.outer }])
    }
}

public final class LoomMenuSurface {
    public static let inset = LoomMenuPlacement.inset
    public let panel: LoomMenuPanel
    package let view = LoomHostView(frame: .zero)

    package init(content: LoomHostView, style: (backdrop: LoomMenuPanel.Backdrop, dark: Bool, fill: LoomColor, radius: CGFloat, rim: Bool), size: CGSize, scale: CGFloat) {
        panel = LoomMenuPanel(content: content, backdrop: style.backdrop, dark: style.dark, fill: style.fill, scale: scale, cornerRadius: style.radius, rim: style.rim)
        (view.isEventLess, view.masksToBounds) = (true, false)
        view.addSubview(panel)
        frame = CGRect(origin: .zero, size: LoomMenuPlacement.surfaceSize(content: size))
    }

    public var frame: CGRect {
        get { view.frame }
        set {
            view.frame = newValue
            panel.frame = LoomMenuPlacement.panelFrame(in: view.bounds.size)
        }
    }

    package func contains(_ screenPoint: CGPoint) -> Bool { panel.bounds.contains(panel.point(fromScreen: screenPoint)) }
    package func fadeIn() { panel.appear() }

    package func dismiss(completion: @escaping () -> Void) {
        view.userInteractionEnabled = false
        view.leave(after: LoomMenuPanel.dismissDuration, completion)
    }
}

extension LoomAnimationTiming {
    static func named(_ curve: String, _ seconds: Double) -> LoomAnimationTiming { LoomAnimationTiming(kind: .timing(curve), duration: seconds, delay: 0) }
}

extension LoomHostView {
    func appear(from start: Double = LoomMenuBubble.fadeStart, in seconds: Double = LoomMenuBubble.fadeDuration) {
        guard seconds > 0 else { return }
        fade(from: start, to: 1, .named("easeOut", seconds), completion: nil)
    }

    func leave(after seconds: Double, _ completion: @escaping () -> Void) {
        fade(from: Double(shownOpacity), to: 0, .named("linear", seconds)) { [self] _ in
            removeFromSuperview()
            completion()
        }
    }
}

public final class LoomMenuWindow: NSObject, LoomHostWindow {
    private final class Overlay: LoomHostView {}

    private weak var parent: LoomViewWindow?
    private let overlay = Overlay(frame: .zero)
    private weak var topPanel: LoomHostView?
    private weak var hovered: LoomMenuPanel?
    private var isLeaving = false
    private static var leaving: [LoomMenuWindow] = []

    package init(over parent: LoomHostWindow?, dark: Bool) {
        self.parent = parent as? LoomViewWindow
        super.init()
        (overlay.isEventLess, overlay.autoresizingMask) = (true, [.width, .height])
        overlay.frame = self.parent?.root.bounds ?? .zero
    }

    public var frame: CGRect { parent?.frame ?? .zero }
    public var windowNumber: Int { parent?.windowNumber ?? 0 }
    public var backingScaleFactor: CGFloat { parent?.backingScaleFactor ?? 1 }
    public var isKeyWindow: Bool { parent?.isKeyWindow == true }
    public var focusTarget: LoomFocusTarget? { parent?.focusTarget }
    public func convertPoint(toScreen point: CGPoint) -> CGPoint { parent?.convertPoint(toScreen: point) ?? point }
    public func convertPoint(fromScreen point: CGPoint) -> CGPoint { parent?.convertPoint(fromScreen: point) ?? point }
    public func makeKeyAndOrderFront(_ sender: Any?) { parent?.makeKeyAndOrderFront(sender) }

    private var corner: CGPoint { parent?.root.frame.origin ?? .zero }
    func convertToScreen(_ rect: CGRect) -> CGRect { LoomMenuScreen.flipped(CGRect(origin: convertPoint(toScreen: CGPoint(x: rect.minX + corner.x, y: rect.minY + corner.y)), size: rect.size)) }

    func convertFromScreen(_ rect: CGRect) -> CGRect {
        let shown = LoomMenuScreen.flipped(rect)
        let origin = convertPoint(fromScreen: shown.origin)
        return CGRect(origin: CGPoint(x: origin.x - corner.x, y: origin.y - corner.y), size: shown.size)
    }

    package func show(asMain: Bool) { parent?.root.addSubview(overlay) }
    package static func holds(_ view: LoomHostView) -> Bool { sequence(first: view, next: \.superview).contains { $0 is Overlay } }
    package static func accessibilityChildren(of root: LoomHostView) -> [LoomHostView]? { root.subviews.last { $0 is Overlay && $0.userInteractionEnabled }.map { [$0] } }
    package func add(_ surface: LoomMenuSurface) { overlay.addSubview(surface.view) }
    package func fit() {}

    package func dismiss(over owner: LoomHostWindow?, animated: Bool) {
        overlay.userInteractionEnabled = false
        guard animated else { return finishDismissal() }
        isLeaving = true
        Self.leaving.append(self)
        overlay.leave(after: LoomMenuPanel.dismissDuration) { [weak self] in self?.finishDismissal() }
    }

    private func finishDismissal() {
        Self.leaving.removeAll { $0 === self }
        overlay.removeFromSuperview()
        for view in overlay.subviews { view.removeFromSuperview() }
    }

    package static func finishDismissals(over owner: LoomHostWindow) {
        for window in leaving where window.parent === owner { window.finishDismissal() }
    }

    package func addTopPanel(_ panel: LoomHost, frame: CGRect, content: CGRect, below surface: LoomMenuSurface) {
        guard let view = panel.hostView else { return }
        let container = LoomHostView(frame: convertFromScreen(frame))
        (container.isEventLess, container.masksToBounds) = (true, false)
        view.removeFromSuperview()
        view.frame = CGRect(x: content.minX, y: frame.height - content.maxY, width: content.width, height: content.height)
        container.addSubview(view)
        overlay.addSubview(container, positioned: .below, relativeTo: surface.view)
        topPanel = container
    }

    package func moveTopPanel(to frame: CGRect) { topPanel?.frame = convertFromScreen(frame) }

    package func showTopPanel(from anchor: CGPoint) {
        guard let topPanel else { return }
        LoomMenuPlayer(LoomMenuGrowth(from: anchor, in: topPanel.bounds, flipped: true, strip: true)).grow(topPanel.layer)
    }

    private func hit(_ event: LoomInputEvent) -> LoomHostView? {
        guard event.eventWindow === parent, overlay.superview != nil else { return nil }
        return overlay.hitTest(CGPoint(x: event.locationInWindow.x - corner.x, y: event.locationInWindow.y - corner.y))
    }

    package func takes(_ event: LoomInputEvent) -> Bool { hit(event) != nil }
    package func isTopPanel(_ event: LoomInputEvent, view: LoomHost?) -> Bool { view?.hostView.flatMap { view in hit(event).map { $0.isDescendant(of: view) } } ?? false }

    package func route(_ event: LoomInputEvent) -> LoomInputEvent? {
        guard event.eventKind == .moved else { return event }
        let panel = hit(event).flatMap { hit in sequence(first: hit) { $0.superview }.lazy.compactMap { $0 as? LoomMenuPanel }.first }
        if hovered !== panel { hovered?.exited?(event) }
        hovered = panel
        panel?.moved?(event)
        return event
    }
}

package struct LoomMenuScreen {
    package let visibleFrame: CGRect
    package let scale: CGFloat
    package var menuHeight: CGFloat { visibleFrame.height + LoomMenuSizing.screenMargin - 2 * LoomMenuPlacement.inset }
    package var menuWidth: CGFloat { visibleFrame.width + LoomMenuSizing.screenMargin - 2 * LoomMenuPlacement.inset }

    package static var main: LoomMenuScreen? { nil }
    package static var pointer: CGPoint { flipped(LoomPortableInput.shared.pointer) }
    static func flipped(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: -point.y) }
    static func flipped(_ rect: CGRect) -> CGRect { CGRect(x: rect.minX, y: -rect.maxY, width: rect.width, height: rect.height) }
}

extension LoomHostWindow {
    package var menuFrame: CGRect {
        let page = (self as? LoomViewWindow)?.root.frame.origin ?? .zero
        return LoomMenuScreen.flipped(frame.offsetBy(dx: page.x, dy: page.y))
    }
    package var menuScreen: LoomMenuScreen? { LoomMenuScreen(visibleFrame: menuFrame, scale: backingScaleFactor) }
    package var fillsScreen: Bool { false }
    package func menuPoint(_ point: CGPoint) -> CGPoint { LoomMenuScreen.flipped(convertPoint(toScreen: point)) }
}

extension LoomHost {
    package var owningWindow: LoomHostWindow? { hostView?.window }

    package func windowScreenRect(_ rect: CGRect) -> CGRect {
        guard let view = hostView, let window = view.window else { return rect }
        return CGRect(origin: window.convertPoint(toScreen: view.convert(rect.origin, to: nil)), size: rect.size)
    }

    package var screenFrame: CGRect? { owningWindow == nil ? nil : screenRect(bounds) }
    package func screenRect(_ rect: CGRect) -> CGRect { LoomMenuScreen.flipped(windowScreenRect(rect)) }

    package func point(fromScreen point: CGPoint) -> CGPoint {
        guard let view = hostView, let window = view.window else { return point }
        return view.convert(window.convertPoint(fromScreen: LoomMenuScreen.flipped(point)), from: nil)
    }

    package func isInside(_ host: LoomHost) -> Bool { host.hostView.map { hostView?.isDescendant(of: $0) == true } ?? false }
    package func postLayoutChange() {}
}

package final class LoomMenuMonitor: LoomEventMonitor {
    private var monitors: [LoomEventMonitor] = []
    private static var press: LoomEventMonitor?

    package init(over parent: LoomHostWindow?, source: LoomHost?, crossings: Bool, owns: @escaping (LoomHostWindow) -> Bool, handle: @escaping (LoomInputEvent) -> LoomInputEvent?,
                 sourceMoved: @escaping () -> Void, closeAll: @escaping () -> Void, close: @escaping () -> Void) {
        let input = LoomPortableInput.shared
        monitors = [input.monitor([.keyDown, .primaryDown, .primaryUp, .secondaryDown, .secondaryUp, .otherDown, .moved, .scroll]) { handle($0) == nil },
                    input.onDeactivation(closeAll)]
        if let source { monitors.append(input.observe(LoomHostView.didMoveToWindowNotification, of: source, sourceMoved)) }
        if let parent { monitors.append(input.onKeyLoss(of: parent, closeAll)) }
        if let window = parent as? LoomViewWindow { monitors.append(input.onResize(of: window, closeAll)) }
    }

    package func cancel() {
        monitors.forEach { $0.cancel() }
        monitors = []
    }

    deinit { cancel() }

    package static func followPress(_ event: LoomInputEvent, _ decide: @escaping (_ sameButton: Bool, _ drag: Bool, _ up: Bool) -> (swallows: Bool, ends: Bool)) {
        let kinds: [LoomEventKind: [LoomEventKind]] = [.primaryDown: [.primaryDown, .primaryDragged, .primaryUp], .secondaryDown: [.secondaryDown, .secondaryDragged, .secondaryUp],
                                                      .otherDown: [.otherDown, .otherDragged, .otherUp]]
        guard let own = kinds[event.eventKind] else { return }
        press = LoomPortableInput.shared.monitor(Set(kinds.values.joined())) { next in
            let decision = decide(own.contains(next.eventKind), [.primaryDragged, .secondaryDragged, .otherDragged].contains(next.eventKind),
                                  [.primaryUp, .secondaryUp, .otherUp].contains(next.eventKind))
            if decision.ends { press = nil }
            return decision.swallows
        }
    }
}
#endif
