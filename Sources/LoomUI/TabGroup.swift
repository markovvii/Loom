import Foundation
import LoomCore
import LoomCoreAnimationCA

public enum LoomTabGroup {
    public static var lensEnabled: () -> Bool = { !LoomView.input.reducesTransparency }
    public static var reduceMotion: () -> Bool = { LoomView.input.reducesMotion }
    public static var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    public static var eventTime: () -> TimeInterval = { LoomView.input.eventTime }
    static let settleDuration: TimeInterval = 0.22
    static let selectionDuration: TimeInterval = 0.4
    static let restingBlurRadius: CGFloat = 16
    private static var installed = false

    public static func install() {
        guard !installed else { return }
        installed = true
        LoomPlugins.register { view, document in
            LoomTabGroupPlugin.applies(to: document) ? LoomTabGroupPlugin(view: view, document: document) : nil
        }
    }
}

final class LoomTabGroupPlugin: LoomViewPlugin {
    static func applies(to document: Document) -> Bool {
        !(document.meta["tabGroup"]?.asString ?? "").isEmpty
    }

    weak var view: LoomView?
    let groupId: String
    let stateName: String
    private weak var elasticElement: Element?
    private weak var elasticLayer: LoomLayer?
    private var barLiftEnd: TimeInterval = 0
    private(set) weak var group: Element?
    private weak var itemsContainer: Element?
    private(set) var items: [Element] = []
    private var state: LoomTabGroupState
    private var poses = TabGroupPoses()
    let host = LoomLensLayers.plain()
    let pill = LoomLensLayers.plain()
    let liftedPlate = LoomLensLayers.plain()
    private(set) var lens: LoomLensLayers?
    private var requestedLensMode: Bool?
    private var pickupLens: LoomLensLayers?
    private var pickupPlate: LoomPluginLayer?
    private weak var pickupItem: Element?
    private var pickupCleanup: DispatchWorkItem?
    private var escapeMonitor: LoomEventMonitor?
    private var resignMonitor: LoomEventMonitor?
    private var displayMonitor: LoomEventMonitor?
    private var cursorPushed = false
    private var tint: CGColor?
    private let overlap: CGFloat
    private let inks: (neutral: String, selected: String)?
    private var isDark = false

    init(view: LoomView, document: Document) {
        self.view = view
        groupId = document.meta["tabGroup"]?.asString ?? ""
        stateName = document.meta["tabGroupState"]?.asString ?? "tabGroup"
        state = LoomTabGroupState(elastic: document.meta["tabGroupElasticSelection"] == .bool(true))
        overlap = CGFloat(document.meta["tabGroupOverlap"]?.asDouble ?? 0)
        inks = document.meta["tabGroupInk"]?.asString.flatMap { neutral in document.meta["tabGroupSelectedInk"]?.asString.map { (neutral, $0) } }
        pill.masksToBounds = true
        pill.loomContinuousCorners = true
        liftedPlate.opacity = 0
        liftedPlate.loomContinuousCorners = true
        liftedPlate.borderWidth = 0.5
        liftedPlate.shadowOpacity = 0.2
        liftedPlate.shadowRadius = 10
        liftedPlate.shadowOffset = CGSize(width: 0, height: 2)
        liftedPlate.shadowColor = CGColor(gray: 0, alpha: 1)
        host.addSublayer(pill)
        host.addSublayer(liftedPlate)
        displayMonitor = LoomView.input.onAccessibilityChange { [weak self] in
            self?.cancelSelection(animated: false)
            self?.updateSelection(animated: false)
        }
    }

    deinit {
        pickupCleanup?.cancel()
        if cursorPushed { LoomGrabCursor.pop() }
        for monitor in [escapeMonitor, resignMonitor, displayMonitor] { monitor?.cancel() }
    }

    var needs: LoomPluginNeeds { [.transforms] }

    var count: Int { state.count }
    var selectedIndex: Int { state.selectedIndex }
    var gesture: LoomTabGroupGesture? { state.gesture }
    private var size: CGSize { state.contents.size }
    private var settings: LoomTabGroupState.Settings { LoomTabGroupState.Settings(view?.runtime.value(of: stateName) ?? .null) }

    private var scale: CGFloat { view?.window?.loomRasterScale ?? 2 }

    private var layout: LoomTabGroupLayout { LoomTabGroupLayout(size: size, count: items.count, scale: scale, rightToLeft: view?.layoutEngine.rightToLeft == true, overlap: overlap) }

    private var reduceMotion: Bool { LoomTabGroup.reduceMotion() }

    private var reorderTransition: LoomSegmentsTransition {
        reduceMotion ? .immediate : .easeOut(LoomTabGroup.settleDuration)
    }

    var selectionFrame: CGRect { lens?.currentFrame ?? pill.frame }

    var isLifted: Bool { state.isLifted(reduceMotion: reduceMotion) }

    func transform(for element: Element) -> LoomPluginTransform? {
        let pose = poses[ObjectIdentifier(element)]
        guard pose != TabGroupPoses.Pose() else { return nil }
        return LoomPluginTransform(pose.transform)
    }

    func didRender(_ view: LoomView) {
        sync(view)
    }

    func detach(_ view: LoomView) {
        finishGesture()
        clearPickup()
        lens?.reset()
        lens?.root.removeFromSuperlayer()
        lens = nil
        requestedLensMode = nil
        host.removeFromSuperlayer()
        poses.reset()
    }

    func sync(_ view: LoomView) {
        guard let root = view.runtime.root as Element? else { return }
        guard let found = LoomTabGroupElements(groupId, in: root) else {
            if group != nil || !items.isEmpty || elasticLayer != nil {
                cancelSelection(animated: false)
                items = []
                state.removeItems()
                group = nil
                host.removeFromSuperlayer()
                lens?.reset()
            }
            return
        }
        if found.group.style.disabled || view.isBusy(found.group) { cancelSelection(animated: false) }
        itemsContainer = found.container
        let settings = self.settings
        let contents = LoomTabGroupState.Contents(size: view.absoluteFrame(found.group).size, keys: found.items.map(ObjectIdentifier.init), ids: found.items.map(\.style.id))
        let change = state.change(to: settings, contents, groupChanged: group !== found.group)
        if change.cancels { cancelSelection(animated: false) }
        group = found.group
        items = found.items
        state.apply(settings, contents)
        if change.rebuilds { poses.keep(contents.keys) }
        attachHost(view, container: found.container)
        updateTheme(view)
        if settings.hidden { return }
        let lensChanged = updateLensMode()
        let refresh = state.refresh(after: change, lensChanged: lensChanged, pickedUp: pickupItem != nil) { !poses.isPlaced(restingCenters(), pixelScale: scale) }
        if refresh.placesItems { updateItemFrames(transition: .immediate) }
        switch refresh.selection {
        case .jumps: updateSelection(animated: false)
        case .slides: updateSelection(animated: true)
        case let .follows(reordering): updateLens(transition: reordering ? reorderTransition : .immediate)
        }
    }

    private func attachHost(_ view: LoomView, container: Element) {
        guard let containerLayer = container.renderObject as? LoomPluginLayer else { return }
        LoomLayerTransaction.begin(animated: false)
        if container === group {
            if host.superlayer !== containerLayer || containerLayer.sublayers?.first !== host {
                containerLayer.insertSublayer(host, at: 0)
            }
            host.frame = containerLayer.bounds
        } else if let parent = containerLayer.superlayer {
            if host.superlayer !== parent || parent.sublayers.flatMap({ $0.firstIndex(of: host) }).map({ $0 + 1 }) != parent.sublayers?.firstIndex(of: containerLayer) {
                parent.insertSublayer(host, below: containerLayer)
            }
            host.frame = containerLayer.frame
            host.bounds = CGRect(origin: .zero, size: containerLayer.bounds.size)
        }
        lens?.layoutHost(host.bounds)
        raiseLens()
        LoomLayerTransaction.commit()
    }

    private func raiseLens() {
        if let lens { raise(lens) }
    }

    private func raise(_ lens: LoomLensLayers, picked: Bool = false) {
        guard let container = itemsContainer, container !== group, let layer = container.renderObject as? LoomPluginLayer else { return }
        lens.raise(over: layer, picked: picked)
    }

    private func updateTheme(_ view: LoomView) {
        let theme = view.theme
        let text = theme.color(.token("text"), default: "text")
        isDark = theme.isDark
        let next = text.copy(alpha: isDark ? 0.12 : 0.08) ?? text
        guard tint != next else { return }
        tint = next
        LoomLayerTransaction.begin(animated: false)
        pill.backgroundColor = next
        liftedPlate.backgroundColor = theme.color(.token("card"), default: "card").copy(alpha: 0.85)
        liftedPlate.borderColor = text.copy(alpha: 0.1)
        pickupPlate?.backgroundColor = liftedPlate.backgroundColor
        pickupPlate?.borderColor = liftedPlate.borderColor
        LoomLayerTransaction.commit()
    }

    private func layer(_ e: Element) -> LoomPluginLayer? { e.renderObject as? LoomPluginLayer }

    private func restFrame(_ e: Element) -> CGRect {
        guard let view, let group else { return e.frame }
        let g = view.absoluteFrame(group)
        let f = view.absoluteFrame(e)
        let base = hostOrigin()
        return f.offsetBy(dx: -g.minX - base.x, dy: -g.minY - base.y)
    }

    private func hostOrigin() -> CGPoint {
        guard let view, let group, let container = itemsContainer, container !== group else { return .zero }
        let g = view.absoluteFrame(group)
        let c = view.absoluteFrame(container)
        return CGPoint(x: c.minX - g.minX, y: c.minY - g.minY)
    }

    private func displayedOffset(_ e: Element) -> CGFloat {
        guard let l = layer(e), l.animation(forKey: "loom.tabGroup.transform") != nil, let shown = l.presentation()?.transform else { return poses[ObjectIdentifier(e)].offset }
        return shown.m41 - e.style.offsetX * shown.m11
    }

    private func displayedCenter(_ index: Int) -> CGFloat {
        let e = items[index]
        return restFrame(e).midX + hostOrigin().x + displayedOffset(e)
    }

    private func set(_ e: Element, offset: CGFloat?, scale: CGFloat?, transition: LoomSegmentsTransition, fromCenter: CGFloat? = nil) {
        guard let view, poses.set(ObjectIdentifier(e), offset: offset, scale: scale) || fromCenter != nil else { return }
        let l = layer(e)
        let previous = l.flatMap { layer -> LoomPluginTransform? in
            guard fromCenter == nil else { return nil }
            if layer.animation(forKey: "loom.tabGroup.transform") != nil, let shown = layer.presentation() {
                return shown.transform
            }
            return layer.transform
        }
        LoomLayerTransaction.begin(animated: false)
        view.refreshTransform(e)
        LoomLayerTransaction.commit()
        guard let l else { return }
        var from = previous ?? l.transform
        if let fromCenter {
            from.m41 += fromCenter - l.convert(l.bounds, to: host).midX
        }
        l.removeAnimation(forKey: "loom.tabGroup.transform")
        guard LoomTransform3D(from) != LoomTransform3D(l.transform) else { return }
        animate(l, "transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: l.transform), transition, forKey: "loom.tabGroup.transform")
    }

    private func updateItemFrames(transition: LoomSegmentsTransition, from centers: [String: CGFloat] = [:]) {
        let layout = self.layout
        guard layout.itemFrames.count == items.count else { return }
        let dragged = state.reorderGesture?.sourceIndex
        let base = hostOrigin().x
        for (index, e) in items.enumerated() {
            let rest = restFrame(e)
            let target = state.itemCenter(index, width: rest.width, in: layout)
            set(e, offset: target - (rest.midX + base), scale: nil, transition: index == dragged ? .immediate : transition, fromCenter: centers[e.style.id])
            if index == dragged { updatePickupFrame() }
        }
        poses.place(restingCenters(), pixelScale: scale)
    }

    private func restingCenters() -> [(item: ObjectIdentifier, center: CGFloat)] {
        items.map { (ObjectIdentifier($0), restFrame($0).midX) }
    }

    func local(_ p: CGPoint) -> CGPoint? {
        guard let view, let group else { return nil }
        let g = view.absoluteFrame(group)
        return CGPoint(x: p.x - g.minX, y: p.y - g.minY)
    }

    func hits(_ p: CGPoint) -> Bool {
        guard let group, !group.style.disabled, view?.isBusy(group) != true, let local = local(p), !settings.hidden, !items.isEmpty else { return false }
        let bounds = CGRect(origin: .zero, size: size)
        return CGPath(roundedRect: bounds, cornerWidth: min(size.width, size.height) / 2, cornerHeight: min(size.width, size.height) / 2, transform: nil).contains(local)
    }

    func mouseDown(_ view: LoomView, at point: CGPoint, event: LoomInputEvent) -> Bool {
        guard hits(point), let local = local(point) else { return false }
        beginSelection(at: local, timestamp: event.timestamp)
        return gesture != nil
    }

    func mouseDragged(_ view: LoomView, at point: CGPoint) -> Bool {
        guard gesture != nil, let local = local(point) else { return false }
        updateSelection(at: local, timestamp: LoomTabGroup.eventTime())
        return true
    }

    func mouseUp(_ view: LoomView, at point: CGPoint) -> Bool {
        guard gesture != nil, let local = local(point) else { return false }
        endSelection(at: local)
        return true
    }

    func beginSelection(at point: CGPoint, timestamp: TimeInterval) {
        _ = updateLensMode()
        state.stretchesUntilReorder = lens?.metal != nil
        let layout = self.layout
        guard !settings.hidden, let index = state.item(at: point, in: layout, shownCenter: displayedCenter) else { return }
        finishGesture()
        clearPickup()
        let item = items[index]
        let center = state.allowsReordering ? displayedCenter(index) : layout.itemFrames[index].midX
        let resting = restFrame(item).midX + hostOrigin().x + poses[ObjectIdentifier(item)].offset
        state.press(index, at: point, center: center, resting: resting, timestamp: timestamp, in: layout)
        if gesture?.heldPosition != nil {
            set(item, offset: center - restFrame(item).midX - hostOrigin().x, scale: nil, transition: .immediate)
        }
        if let window = view?.window {
            escapeMonitor = LoomView.input.monitor([.keyDown]) { [weak self] event in
                guard let self, self.gesture != nil, event.eventWindow === self.view?.window, event.keyCode == 53 else { return false }
                self.cancelSelection(animated: true)
                return true
            }
            resignMonitor = LoomView.input.onKeyLoss(of: window) { [weak self] in self?.cancelSelection(animated: true) }
        }
        updateSelection(animated: true)
        if gesture != nil, state.stretches, !reduceMotion, let group, let layer = group.renderObject as? LoomLayer {
            elasticElement = group
            elasticLayer = layer
            updateElasticSelection(at: point, stretch: .zero, spring: lens?.metal == nil ? .liftOn : .barLiftOn)
            barLiftEnd = timestamp + LoomGlassTouchPlan.barLiftDuration
            glow(at: point, tracking: true)
        }
    }

    private func updateElasticSelection(at point: CGPoint, stretch: CGPoint, spring: LoomSpring? = nil) {
        guard let element = elasticElement, let layer = elasticLayer, layer.owner === element, element.renderObject === layer else { return }
        let press = lens?.metal == nil ? LoomGlassTouch.transform(size: size, tracking: true, stretch: stretch)
            : LoomGlassTouch.transform(LoomGlassTouchPlan.barStretch(size: size, start: CGPoint(x: point.x - stretch.x, y: point.y - stretch.y), point: point))
        LoomGlassTouch.apply(layer, press, spring: spring)
        view?.renderer.markMetalGlassDirty()
        view?.followGlassPress(element, press: press, spring: spring)
    }

    private func glow(at point: CGPoint = .zero, tracking: Bool) {
        guard lens?.metal != nil, let layer = elasticLayer else { return }
        view?.renderer.metalPress(layer, local: layer.convert(point, from: host), tracking: tracking,
                                  glow: tracking ? LoomGlassTouchPlan.barGlow(height: Double(size.height)) : nil)
    }

    private func resetElasticSelection(animated: Bool = false) {
        guard let element = elasticElement, let layer = elasticLayer, layer.owner === element, element.renderObject === layer else {
            if let element = elasticElement { view?.followGlassPress(element, press: nil, spring: nil) }
            elasticElement = nil
            elasticLayer = nil
            return
        }
        glow(tracking: false)
        let spring: LoomSpring? = animated && layer.pressTransform != nil ? (lens?.metal == nil ? .liftOff : .barLiftOff) : nil
        LoomGlassTouch.apply(layer, nil, spring: spring)
        view?.renderer.markMetalGlassDirty()
        view?.followGlassPress(element, press: nil, spring: spring)
        if !animated {
            elasticElement = nil
            elasticLayer = nil
        }
    }

    func updateSelection(at touch: CGPoint, timestamp: TimeInterval, updatesFrames: Bool = true) {
        guard let start = gesture?.start else { return }
        let point = lens?.metal != nil && state.stretches ? CGPoint(x: start.x + (touch.x - start.x).rounded(), y: touch.y) : touch
        if let stretch = state.stretch(at: point) {
            if reduceMotion { resetElasticSelection() } else {
                if lens?.metal == nil { updateElasticSelection(at: point, stretch: stretch) } else if timestamp >= barLiftEnd {
                    updateElasticSelection(at: point, stretch: stretch, spring: .barLiftOn)
                }
                glow(at: point, tracking: true)
            }
        }
        switch state.drag(to: point, timestamp: timestamp, in: layout) {
        case .none:
            break
        case .still:
            if state.stretches { updateLens(transition: .immediate) }
        case let .selects(moved):
            if moved || state.stretches { updateSelection(animated: false) }
        case let .reorders(started):
            guard updatesFrames, let source = gesture?.sourceIndex else { return }
            if started {
                resetElasticSelection(animated: !reduceMotion)
                if !cursorPushed {
                    LoomGrabCursor.push()
                    cursorPushed = true
                }
                updateSelection(animated: false)
                startPickup(for: items[source])
            }
            updateItemFrames(transition: reorderTransition)
            updateLens(transition: source == selectedIndex ? .immediate : reorderTransition)
        }
    }

    func endSelection(at point: CGPoint) {
        guard let gesture else { return }
        if gesture.reordersTabs {
            endReorder(at: point)
            return
        }
        if gesture.isDragging {
            updateSelection(at: point, timestamp: LoomTabGroup.now())
        }
        let released = self.gesture ?? gesture
        finishGesture(transition: reorderTransition)
        let choice = state.choose(released)
        updateSelection(animated: true, emitsPreview: false)
        switch choice {
        case let .repeated(index): emit("tabRepeat", [.int(index)])
        case let .selected(index): emit("tabSelect", [.int(index), .bool(gesture.isDragging)])
        }
        emitPreview(animated: true)
    }

    private func endReorder(at point: CGPoint) {
        guard layout.keepsReorder(at: point) else {
            cancelSelection()
            return
        }
        let presentedHost = host.presentation()
        var shown: [String: CGFloat] = [:]
        for e in items {
            guard let l = layer(e) else { continue }
            if let presented = l.presentation(), let presentedHost {
                shown[e.style.id] = presented.convert(presented.bounds, to: presentedHost).midX
            } else {
                shown[e.style.id] = l.convert(l.bounds, to: host).midX
            }
        }
        updateSelection(at: point, timestamp: LoomTabGroup.now(), updatesFrames: false)
        guard let drag = state.reorderGesture else { return }
        LoomLayerTransaction.begin(animated: false)
        defer { LoomLayerTransaction.commit() }
        let source = drag.sourceIndex
        let destination = drag.destination
        let draggedId = items[source].style.id
        let transition = reorderTransition
        state.reorder(drag)
        finishGesture(transition: transition, updateFrames: false)
        if source != destination {
            emit("tabReorder", [.int(source), .int(destination)])
            if let pickupItem, let dragged = items.first(where: { $0.style.id == draggedId }), pickupItem !== dragged {
                layer(pickupItem)?.zPosition = 0
                layer(dragged)?.zPosition = 1
                self.pickupItem = dragged
            }
        }
        updateItemFrames(transition: transition, from: shown)
        updateLens(transition: transition)
    }

    func cancelSelection(animated: Bool = true) {
        guard let gesture else {
            if !animated { resetElasticSelection() }
            if !animated, pickupItem != nil || pickupLens != nil || pickupPlate != nil {
                clearPickup()
                updateLens(transition: .immediate)
            }
            return
        }
        let transition = animated ? reorderTransition : .immediate
        finishGesture(transition: transition)
        if gesture.reordersTabs {
            updateLens(transition: transition)
        } else {
            updateSelection(animated: animated)
        }
    }

    private func finishGesture(transition: LoomSegmentsTransition = .immediate, updateFrames: Bool = true) {
        let previous = state.endGesture()
        resetElasticSelection(animated: transition.duration > 0 && previous != nil && state.stretches && !reduceMotion)
        if let previous {
            if updateFrames, previous.reordersTabs || previous.heldPosition != nil {
                updateItemFrames(transition: transition)
            }
            if previous.reordersTabs {
                if cursorPushed {
                    LoomGrabCursor.pop()
                    cursorPushed = false
                }
                settlePickup(transition: transition)
            }
        }
        for monitor in [escapeMonitor, resignMonitor] { monitor?.cancel() }
        escapeMonitor = nil
        resignMonitor = nil
    }

    private func emit(_ name: String, _ args: [Value]) {
        _ = view?.handle(name, args)
    }

    private func emitPreview(animated: Bool) {
        guard let preview = state.updatePreview() else { return }
        emit("tabPreview", [.int(preview), .bool(animated)])
    }

    func updateSelection(animated: Bool, emitsPreview: Bool = true) {
        let modeChanged = updateLensMode()
        let reduceMotion = self.reduceMotion
        let animated = animated && !reduceMotion && !modeChanged
        for (index, e) in items.enumerated() {
            set(e, offset: nil, scale: state.itemScale(index, nativeLens: lens != nil, reduceMotion: reduceMotion), transition: animated ? .spring(LoomTabGroup.selectionDuration) : .immediate)
        }
        updateLens(transition: animated ? .spring(LoomTabGroup.selectionDuration) : .immediate)
        if emitsPreview { emitPreview(animated: animated) }
    }

    private func lensAnimation(_ transition: LoomSegmentsTransition) -> LoomLensAnimation {
        if case let .easeOut(duration) = transition { return .animated(duration: duration, timingFunction: .easeOut) }
        return transition.lens
    }

    private func updateLens(transition: LoomSegmentsTransition) {
        guard group != nil else { return }
        pill.isHidden = items.isEmpty
        let press = elasticLayer?.pressTransform.map { LoomGlassStretch(scaleX: $0.m11, scaleY: $0.m22, tx: $0.m41, ty: $0.m42) }
        let look = state.pill(in: layout, nativeLens: lens != nil, reachesEdges: lens?.metal != nil, reduceMotion: reduceMotion, origin: hostOrigin(), press: press) { index in
            (restFrame(items[index]), poses[ObjectIdentifier(items[index])].offset)
        }
        let frame = look.isLifted ? fitted(look.frame) : look.frame
        if let lens {
            let sources: [LoomLensSource] = state.reorderGesture != nil || pickupItem != nil ? [] : items.compactMap { e in
                guard let l = layer(e), l.animation(forKey: "loom.tabGroup.transform") == nil else { return nil }
                let f = l.convert(l.bounds, to: host)
                return LoomLensSource(layer: l, frame: f, bounds: l.bounds, magnificationCenter: CGPoint(x: f.midX, y: f.midY))
            }
            lens.layoutHost(host.bounds)
            inkIcons(lens)
            lens.metal?.restShown = look.lens > 0
            lens.update(lensFrame: frame, progress: look.isLifted ? 1 : 0, backingScale: scale, animation: lensAnimation(transition), restingBlurRadius: LoomTabGroup.restingBlurRadius, restingTint: tint, sources: sources)
            fade(lens.root, to: Float(look.lens), transition: transition)
            pill.opacity = Float(look.pill)
            liftedPlate.opacity = Float(look.plate)
            return
        }
        LoomLayerTransaction.begin(animated: false)
        pill.cornerRadius = frame.height / 2
        move(pill, to: frame, transition: transition)
        liftedPlate.cornerRadius = frame.height / 2
        move(liftedPlate, to: frame, transition: transition)
        LoomLayerTransaction.commit()
        fade(pill, to: Float(look.pill), transition: transition)
        fade(liftedPlate, to: Float(look.plate), transition: transition)
    }

    private func inkIcons(_ lens: LoomLensLayers) {
        guard let metal = lens.metal else { return }
        metal.redraws = { [weak view] in view?.renderer.markMetalGlassDirty() }
        guard let view, let inks, !items.isEmpty else { return metal.ink = nil }
        func color(_ name: String) -> [Double] {
            (view.theme.color(.token(name), default: name).converted(to: LoomRasterSpace.sRGB, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0]).map(Double.init)
        }
        metal.ink = LoomTabInk(icons: LoomTabGroupElements.icons(groupId, in: items).compactMap { layer($0) }, neutral: color(inks.neutral), selected: color(inks.selected))
    }

    private func fade(_ l: LoomPluginLayer, to opacity: Float, transition: LoomSegmentsTransition) {
        guard l.opacity != opacity else { return }
        let from = l.animation(forKey: "opacity") != nil ? (l.presentation()?.opacity ?? l.opacity) : l.opacity
        LoomLayerTransaction.begin(animated: false)
        l.opacity = opacity
        LoomLayerTransaction.commit()
        l.removeAnimation(forKey: "opacity")
        if transition.duration > 0 { animate(l, "opacity", from: from, to: opacity, .easeOut(transition.duration), forKey: "opacity") }
    }

    private func move(_ l: LoomPluginLayer, to frame: CGRect, transition: LoomSegmentsTransition) {
        guard l.position != frame.origin || l.bounds.size != frame.size else { return }
        let presented = l.presentation()
        let fromPosition = l.animation(forKey: "position") != nil ? (presented?.position ?? l.position) : l.position
        let fromBounds = l.animation(forKey: "bounds") != nil ? (presented?.bounds ?? l.bounds) : l.bounds
        l.position = frame.origin
        l.bounds = CGRect(origin: .zero, size: frame.size)
        l.removeAnimation(forKey: "position")
        l.removeAnimation(forKey: "bounds")
        guard transition.duration > 0 else { return }
        if fromPosition != frame.origin {
            animate(l, "position", from: NSValue(point: fromPosition), to: NSValue(point: frame.origin), transition, forKey: "position")
        }
        if fromBounds.size != frame.size {
            animate(l, "bounds", from: NSValue(rect: CGRect(origin: .zero, size: fromBounds.size)), to: NSValue(rect: l.bounds), transition, forKey: "bounds")
        }
    }

    private func animate(_ l: LoomPluginLayer, _ keyPath: String, from: Any, to: Any, _ transition: LoomSegmentsTransition, forKey key: String) {
        switch transition {
        case .immediate: break
        case let .spring(duration): l.add(SegmentsLayer.spring(keyPath, from: from, to: to, duration: duration), forKey: key)
        case let .easeOut(duration): l.add(LoomCurve(kind: .timing("easeOut"), duration: duration, delay: 0).animation(keyPath: keyPath, from: from, to: to), forKey: key)
        }
    }

    @discardableResult
    func updateLensMode() -> Bool {
        let enabled = LoomLensLayers.available && LoomTabGroup.lensEnabled()
        guard requestedLensMode != enabled else { return false }
        requestedLensMode = enabled
        finishGesture()
        clearPickup()
        LoomLayerTransaction.begin(animated: false)
        if let lens {
            lens.reset()
            lens.root.removeFromSuperlayer()
            self.lens = nil
        }
        if enabled, let lens = LoomLensLayers.make() {
            self.lens = lens
            host.addSublayer(lens.root)
            lens.layoutHost(host.bounds)
            raiseLens()
        }
        LoomLayerTransaction.commit()
        for e in items { set(e, offset: nil, scale: 1, transition: .immediate) }
        return true
    }

    private func pickupFrame(for e: Element) -> CGRect? {
        guard let l = layer(e) else { return nil }
        return fitted(LoomTabGroupLayout.lifted(l.convert(l.bounds, to: host), nativeLens: lens != nil))
    }

    private func fitted(_ frame: CGRect) -> CGRect { lens?.metal == nil ? frame : frame.insetBy(dx: 2, dy: 0) }

    private func startPickup(for e: Element) {
        guard !reduceMotion else { return }
        clearPickup()
        pickupItem = e
        layer(e)?.zPosition = 1
        guard let frame = pickupFrame(for: e) else { return }
        if lens != nil, let glass = LoomLensLayers.make() {
            pickupLens = glass
            host.addSublayer(glass.root)
            glass.layoutHost(host.bounds)
            raise(glass, picked: true)
            glass.update(lensFrame: frame, progress: 1, backingScale: scale, animation: .immediate, restingBlurRadius: 0, restingTint: nil, sources: [])
        } else {
            let plate = LoomLensLayers.plain()
            plate.frame = frame
            plate.cornerRadius = 28
            plate.loomContinuousCorners = true
            plate.backgroundColor = liftedPlate.backgroundColor
            plate.borderColor = liftedPlate.borderColor
            plate.borderWidth = liftedPlate.borderWidth
            plate.shadowColor = liftedPlate.shadowColor
            plate.shadowOpacity = liftedPlate.shadowOpacity
            plate.shadowRadius = liftedPlate.shadowRadius
            plate.shadowOffset = liftedPlate.shadowOffset
            pickupPlate = plate
            host.addSublayer(plate)
        }
    }

    private func updatePickupFrame() {
        guard let e = pickupItem, let frame = pickupFrame(for: e) else { return }
        if let pickupLens {
            pickupLens.update(lensFrame: frame, progress: 1, backingScale: scale, animation: .immediate, restingBlurRadius: 0, restingTint: nil, sources: [])
        }
        if let pickupPlate {
            LoomLayerTransaction.begin(animated: false)
            pickupPlate.frame = frame
            LoomLayerTransaction.commit()
        }
    }

    private func settlePickup(transition: LoomSegmentsTransition) {
        guard pickupLens != nil || pickupPlate != nil, transition.duration > 0 else {
            clearPickup()
            return
        }
        if let pickupLens, let frame = pickupLens.currentFrame {
            pickupLens.update(lensFrame: TabGroupPill.dropped(frame), progress: 0, backingScale: scale, animation: lensAnimation(transition), restingBlurRadius: 0, restingTint: nil, sources: [])
        }
        if let pickupPlate { fade(pickupPlate, to: 0, transition: transition) }
        let cleanup = DispatchWorkItem { [weak self] in self?.clearPickup() }
        pickupCleanup = cleanup
        DispatchQueue.main.asyncAfter(deadline: .now() + transition.duration, execute: cleanup)
    }

    private func clearPickup() {
        pickupCleanup?.cancel()
        pickupCleanup = nil
        pickupLens?.reset()
        pickupLens?.root.removeFromSuperlayer()
        pickupLens = nil
        pickupPlate?.removeFromSuperlayer()
        pickupPlate = nil
        if let e = pickupItem { layer(e)?.zPosition = 0 }
        pickupItem = nil
    }
}

extension LoomView {
    func tabGroupChildren(of group: Element, parent: LoomAccessibilityElement) -> [Any] {
        var out: [Any] = []
        var live: [ObjectIdentifier: LoomAccessibilityElement] = [:]
        let exposed = LoomTabGroupElements.exposed(in: group, hasPagers: runtime.hasPagers) { ($0.kind == .segments && $0.renderObject is SegmentsLayer) || accessibilityRole(for: $0) != nil }
        for e in exposed {
            if e.kind == .segments, let layer = e.renderObject as? SegmentsLayer {
                out.append(contentsOf: layer.accessibilityItems(view: self, element: e, parent: parent))
                continue
            }
            let id = ObjectIdentifier(e)
            let ax: LoomAccessibilityElement
            if let cached = parent.tabChildren[id], cached.element === e {
                ax = cached
            } else {
                ax = LoomAccessibilityElement()
                ax.view = self
                ax.element = e
                ax.setAccessibilityParent(parent)
            }
            live[id] = ax
            out.append(ax)
        }
        parent.tabChildren = live
        return out
    }
}
