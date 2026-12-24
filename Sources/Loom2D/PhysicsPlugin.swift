import Foundation
import LoomCore
import LoomDeformables
import LoomGame
import LoomSIMD
import LoomUI

extension Loom2D {
    private static var installed = false

    public static func install() {
        guard !installed else { return }
        installed = true
        LoomPlugins.register { view, document in
            LoomPhysicsPlugin.applies(to: document) ? LoomPhysicsPlugin(view: view) : nil
        }
        registerFunctions()
    }

    public static let maxParticles: [LoomTrust: Int] = [.untrusted: 300, .user: 2000, .app: 6000]
    public static var forceLayerParticles = false
}

extension LoomView: LoomPhysicsHost {
    public var physicsSimulation: LoomPhysicsSimulation? { plugin(LoomPhysicsPlugin.self) }

    public func physicsPoint(_ point: CGPoint, in container: Element) -> CGPoint? {
        (container.renderObject as? LoomPluginLayer)?.convert(point, from: contentLayer)
    }

    public var pixelsPerPoint: CGFloat { window?.backingScaleFactor ?? 2 }

    public func handlePhysics(_ name: String, _ arguments: [Value]) { _ = handle(name, arguments) }
}

extension LoomRopeShape: P2RopeDrawing {}

extension LoomPhysicsSimulation.JointRecord {
    var rope: LoomRopeShape? { drawing as? LoomRopeShape }
}

public final class LoomPhysicsPlugin: LoomPhysicsSimulation, LoomViewPlugin {
    enum ContinuousPause: String {
        case idle, cpu, focus
    }

    struct ContinuousRun {
        var active = false
        var seenActions: UInt64 = 0
        var idleSeconds: Double = 0
        var windowSeconds: Double = 0
        var windowMilliseconds: Double = 0
        var overSeconds = 0
        var paused: ContinuousPause?
        var pausedActions: UInt64 = 0
    }

    struct BoundedRun {
        var active = false
        var seconds: Double = 0
        var frames = 0
        var steps = 0
        var milliseconds: Double = 0
        var slowFrames = 0
    }

    struct LetterHost {
        unowned let element: Element
        var origin: CGPoint
    }

    struct LetterSet {
        unowned let element: Element
        let letters: LoomLetters
        var ids: [Int32]
        var joints: [Int32]
        var rest: [CGPoint]
        var origin: CGPoint
        var started: Double
        var spring: LetterSpring
        var snap: [(dx: CGFloat, dy: CGFloat, angle: CGFloat)]?
        var snapStart: Double = 0
    }

    static let letterCategory: UInt32 = 0x2000_0000
    static let letterSnapSeconds = 0.12
    static let letterTimeout = 6.0
    static let letterCatchBand: CGFloat = 1

    struct LetterSpring {
        var hertz: Float
        var damping: Float
        var catchAfter: Double
        var gravityScale: Float
    }

    weak var view: LoomView?
    private let layered: LoomGame2D
    override var game: LoomGame2D { layered }
    var deformables: [P2Deformable] = []
    var deformableTime = 0.0
    var deformableAlpha: Float = 1
    var grabbedDeformable: (model: P2Deformable, offset: SIMD3<Float>)?
    var stopChunkFrames: (() -> Void)?
    var particles: P2Particles?
    var particleRenderer: P2ParticleRenderer?
    var movesHostedViews = false
    var keysDown: Set<UInt16> = []
    var letterHosts: [ObjectIdentifier: LetterHost] = [:]
    var letterSets: [LetterSet] = []
    var run = BoundedRun()
    var live = ContinuousRun()
    var focusObservers: [NSObjectProtocol] = []
    @_spi(Benchmark) public var isFocused: (LoomView) -> Bool = LoomPhysicsPlugin.focused
    var runGate = LoomUserActionGate(runsPerAction: 1)
    private var deformableSeen = Set<ObjectIdentifier>()
    private var pausedAnimations = false
    let usesCamera: Bool

    init(view: LoomView) {
        self.view = view
        layered = LoomGame2D()
        usesCamera = view.runtime.document.nodes.contains { n in
            n.props.contains { p in
                guard p.key == .physics else { return false }
                if case let .constant(.record(r)) = p.value { return r["camera"] != nil }
                return p.value != .constant(.null)
            }
        }
        super.init(host: view, document: view.runtime.document, rules: layered)
        uptimeNanoseconds = { DispatchTime.now().uptimeNanoseconds }
    }

    deinit {
        stopChunkFrames?()
        focusObservers.forEach { NotificationCenter.default.removeObserver($0) }
        for set in letterSets { set.letters.end() }
    }

    var peers: [LoomPhysicsPlugin] { worlds.compactMap { $0 as? LoomPhysicsPlugin } }
    var secondaries: [LoomPhysicsPlugin] { followers.compactMap { $0 as? LoomPhysicsPlugin } }

    public var needs: LoomPluginNeeds { usesBodies || usesCamera ? [.transforms, .hitMapping] : [] }
    public var transformOrder: Int { 100 }
    public var ownsPose: Bool { true }

    public func detach(_ view: LoomView) { detach() }
    public func didRender(_ view: LoomView) { sync() }
    public func didScroll(_ view: LoomView, _ scroll: Element) { for w in worlds { w.scrolled(scroll) } }

    override func makeSecondary(_ host: LoomPhysicsHost) -> LoomPhysicsSimulation {
        guard let view else { return super.makeSecondary(host) }
        let made = LoomPhysicsPlugin(view: view)
        made.isFocused = isFocused
        made.uptimeNanoseconds = uptimeNanoseconds
        return made
    }

    override func detachExtras() {
        if config.pauseAnimations { view?.loomPauseAnimationsWhenHidden(in: nil) }
        endChunkFrames()
        dropFocusObservers()
        endAllLetters()
        releaseParticles()
        for r in records { r.rope?.remove() }
        while !deformables.isEmpty { removeDeformable(deformables.count - 1) }
    }

    override var hasExtras: Bool { (particles?.count ?? 0) > 0 || !letterSets.isEmpty || deformablesAwake }
    override var extraBodies: Int { deformables.count }

    override func beginSync() {
        letterHosts.removeAll(keepingCapacity: true)
        deformableSeen.removeAll(keepingCapacity: true)
        super.beginSync()
    }

    override func containerLeft() {
        if config.pauseAnimations { view?.loomPauseAnimationsWhenHidden(in: nil) }
        if !game.sprites.isEmpty { startIfNeeded() }
    }

    override func budgetChanged() {
        run = BoundedRun()
        live = ContinuousRun()
    }

    override func configurationChanges(to next: Config) {
        guard next.continuous != config.continuous else { return }
        stop()
        live = ContinuousRun()
        run = BoundedRun()
    }

    override func containerFound(_ c: Element) {
        guard let view else { return }
        if pausedAnimations && !config.pauseAnimations { view.loomPauseAnimationsWhenHidden(in: nil) }
        pausedAnimations = config.pauseAnimations
        if config.continuous, live.paused != nil, stopFrames == nil, !config.paused { startIfNeeded() }
        if config.pauseAnimations { view.loomPauseAnimationsWhenHidden(in: c.renderObject as? LoomPluginLayer) }
        movesHostedViews = view.pluginHasHostedViews(in: c)
    }

    override func spriteDrawing() -> P2GameDrawing? { LoomSpriteLayer() }
    override func tilemapDrawing() -> P2GameDrawing? { LoomTilemapLayers() }
    override func showSprite(_ i: Int) { attachSpriteLayer(i) }
    override func showTilemap(_ i: Int) { attachTilemapRoot(i) }
    override func loadAtlas(_ key: String, _ image: String, _ pixels: LoomPixelArt?) { readAtlas(key, image, pixels) }
    override func showCamera(_ view: P2CameraView?) -> Bool { moveContent(view) }

    override func takesExtraBody(_ e: Element, spec: LoomRecord, parent: CGPoint, at origin: CGPoint, changed: inout Bool) -> Bool {
        if P2BodyPlan.isLetters(e.style.body) {
            letterHosts[ObjectIdentifier(e)] = LetterHost(element: e, origin: CGPoint(x: origin.x + e.style.offsetX, y: origin.y + e.style.offsetY))
            return true
        }
        guard let kind = spec["type"]?.asString.flatMap(ParticleKind.init(rawValue:)) else { return false }
        if syncDeformable(e, origin: parent, kind: kind, spec: spec) { changed = true }
        deformableSeen.insert(ObjectIdentifier(e))
        return true
    }

    override func finishElements() {
        super.finishElements()
        guard !deformables.isEmpty else { return }
        for i in deformables.indices.reversed() {
            guard let e = deformables[i].element, deformableSeen.contains(ObjectIdentifier(e)) else { removeDeformable(i); continue }
        }
        LoomLayerTransaction.begin(animated: false)
        renderDeformables(alpha: 1)
        LoomLayerTransaction.commit()
    }

    override func finishSync() { if !letterSets.isEmpty { syncLetters() } }

    override func restingFrameChanged() {
        guard game.camera != nil else { return }
        LoomLayerTransaction.begin(animated: false)
        applyCamera(1)
        cullTilemaps()
        LoomLayerTransaction.commit()
    }

    override func isPlain(_ e: Element) -> Bool { !(view?.hasLocalTransform(e) ?? false) }

    override func bodyAdded(_ e: Element) {
        if let l = e.renderObject as? LoomPluginLayer, l.opacity == 0 { l.opacity = Float(e.style.opacity) }
    }

    override func bodyReleased(_ b: Body) {
        guard let l = b.element.renderObject as? LoomPluginLayer, b.shown else { return }
        LoomLayerTransaction.begin(animated: false)
        l.transform = view?.localTransform(b.element) ?? LoomPluginLayerPose.identity
        LoomLayerTransaction.commit()
    }

    override func bodyPlaced(_ e: Element) {
        LoomLayerTransaction.begin(animated: false)
        view?.refreshTransform(e)
        LoomLayerTransaction.commit()
    }

    override func hideBrokenBody(_ e: Element) { (e.renderObject as? LoomPluginLayer)?.opacity = 0 }

    override func willStart() {
        deformableTime = 0
        endChunkFrames()
    }

    override func didStop() { startChunkFramesIfNeeded() }
    override func stopExtras() { endAllLetters() }

    override func releaseExtras() {
        while !deformables.isEmpty { removeDeformable(deformables.count - 1) }
        endChunkFrames()
    }

    override func wakeExtras() { wakeDeformables() }

    override func advanceExtras(_ elapsed: Double) -> [(String, [Value])] {
        let deformation = stepDeformables(elapsed)
        deformableAlpha = deformation.alpha
        if let p = particles, p.count > 0 { stepParticles(p, Float(min(elapsed, 0.05))) }
        return deformation.events
    }

    override func didRest(stopped: Bool) {
        if stopped || (particles?.count ?? 0) == 0 && particleRenderer != nil { releaseParticles() }
    }

    override func pressPoint(_ p: CGPoint) -> CGPoint? {
        guard let view, let l = container?.renderObject as? LoomPluginLayer else { return nil }
        let q = l.convert(p, from: view.contentLayer)
        guard l.bounds.contains(q) else { return nil }
        return contentPoint(CGPoint(x: q.x - l.bounds.minX, y: q.y - l.bounds.minY))
    }

    override func pointerWillPress() {
        guard let view else { return }
        if handlers.contains("key") || handlers.contains("keyUp") || drivesKeys, view.window?.firstResponder !== view { view.window?.makeFirstResponder(view) }
    }

    override func grabsExtra(at q: CGPoint) -> Bool {
        let point = SIMD3(Float(q.x), Float(q.y), 0)
        guard let model = hitDeformable(point), model.drag, let e = model.element else { return false }
        let wasSleeping = model.body.sleeping
        guard let offset = model.body.beginGrab(at: point) else { return false }
        grabbedDeformable = (model, offset)
        if wasSleeping { queueDeformableWake(model) }
        pressed = (e, q, false)
        startIfNeeded()
        return true
    }

    override func dragExtra(to q: CGPoint) {
        if let grab = grabbedDeformable { grab.model.body.updateGrab(SIMD3(Float(q.x), Float(q.y), 0) + grab.offset) }
    }

    override func releaseExtra() {
        grabbedDeformable?.model.body.updateGrab(nil)
        grabbedDeformable = nil
    }

    override func knowsExtra(_ id: String) -> Bool {
        letterSet(id) != nil || deformables.contains { $0.element?.style.id == id } || super.knowsExtra(id)
    }

    override func extraTargets(_ id: String) -> [Int32]? {
        letterSet(id).map { letterSets[$0].snap == nil ? letterSets[$0].ids : [] }
    }

    override func performExtra(_ name: String, _ args: [Value]) -> Bool {
        if performDeformable(name, args) {
            startIfNeeded()
            return true
        }
        return super.performExtra(name, args) || performConfetti(name, args)
    }

    override func queryExtra(_ name: String, _ args: [Value]) -> Value? { queryDeformable(name, args) ?? super.queryExtra(name, args) }

    override func appendExtraIDs(from a: V2, to b: V2, into result: inout [String]) { appendDeformableIDs(from: a, to: b, into: &result) }

    override func nearestExtra(from a: V2, to b: V2, mask: UInt32, within fraction: Float) -> (fraction: Float, normal: V2, id: String)? {
        var nearest: (fraction: Float, normal: V2, id: String)?
        for model in deformables where model.body.category & mask != 0 {
            if let hit = model.body.raycast(from: SIMD3(a.x, a.y, 0), to: SIMD3(b.x, b.y, 0)), hit.fraction < nearest?.fraction ?? fraction {
                nearest = (hit.fraction, V2(hit.normal.x, hit.normal.y), model.element?.style.id ?? "")
            }
        }
        return nearest
    }

    override func ropeDrawing(_ record: JointRecord) -> P2RopeDrawing? {
        guard let host = container?.renderObject as? LoomPluginLayer else { return nil }
        let color = record.color.flatMap(ColorRef.init).flatMap { view?.theme.colorOrNil($0) }
        return LoomRopeShape(width: CGFloat(record.linkWidth), color: color ?? view?.theme.colorOrNil(.token("secondaryText")), in: host)
    }

    override func ropeReleased(_ rope: P2RopeDrawing) {
        LoomLayerTransaction.begin(animated: false)
        rope.remove()
        LoomLayerTransaction.commit()
    }

    override func admitRun() -> Bool {
        guard let view else { return false }
        return admitRun(view)
    }

    override func admitsFrame() -> Bool {
        guard let view else { return false }
        if config.continuous { return live.active && live.paused == nil && isFocused(view) || admitContinuous(view, fromFrame: true) }
        return view.effectBudget == nil || run.active && !runGate.isFresh(userActions) || admitRun(view)
    }

    override func accountsFrame(_ ms: Double, dt: Double, steps: Int) -> Bool {
        if config.continuous { return false }
        guard let budget = view?.effectBudget else { return super.accountsFrame(ms, dt: dt, steps: steps) }
        return accountRun(budget, dt: dt, steps: steps, ms: ms)
    }

    override func accountsHandlers(_ ms: () -> Double, dt: Double) -> Bool {
        guard config.continuous, let game = view?.effectBudget?.continuous else { return false }
        return accountContinuous(game, dt: dt, ms: ms())
    }

    override func showBodies(moved: Bool, settling: Bool, alpha: Float) -> Int {
        guard let view else { return 0 }
        LoomLayerTransaction.begin(animated: false)
        var awake = 0
        if moved || settling {
            let extras = view.composesExtras
            for i in 0..<bodies.count where bodies[i].dynamic {
                let b = bodies[i]
                let isAwake = world.isAwake(b.id)
                guard isAwake || !b.shown || settling else { continue }
                if isAwake { awake += 1 }
                guard let l = b.element.renderObject as? LoomPluginLayer else { continue }
                let t = transform(b, alpha: settling ? 1 : alpha)
                l.transform = b.plain && !extras ? t : view.composedTransform(b.element, from: self, t)
                bodies[i].shown = true
            }
            if !records.isEmpty { drawRopes(alpha: settling ? 1 : alpha) }
        }
        if !letterSets.isEmpty { awake += stepLetters(alpha: alpha) }
        if !deformables.isEmpty { renderDeformables(alpha: deformableAlpha) }
        if usesGame || game.camera != nil { renderGame(alpha) }
        LoomLayerTransaction.commit()
        if movesHostedViews && (awake > 0 || settling) { view.pluginMovedLayers() }
        return awake + deformables.filter { !$0.body.sleeping }.count
    }

    func clamp(_ v: Value?, _ fallback: Float, _ range: ClosedRange<Float>) -> Float { P2Spec.float(v, fallback, range) }

    public func transform(for element: Element) -> LoomPluginTransform? {
        if let t = transformHere(for: element) { return t }
        for case let w as LoomPhysicsPlugin in followers { if let t = w.transformHere(for: element) { return t } }
        return nil
    }

    public func hitTransform(for element: Element) -> LoomPluginTransform? {
        if let t = hitTransformHere(for: element) { return t }
        for case let w as LoomPhysicsPlugin in followers { if let t = w.hitTransformHere(for: element) { return t } }
        return nil
    }

    public func contentTransform(for element: Element) -> CGAffineTransform? {
        if let t = contentTransformHere(for: element) { return t }
        for case let w as LoomPhysicsPlugin in followers { if let t = w.contentTransformHere(for: element) { return t } }
        return nil
    }

    func transformHere(for element: Element) -> LoomPluginTransform? {
        if !deformables.isEmpty, let model = deformables.first(where: { $0.element === element }) { return deformableTransform(model) }
        guard let i = index[ObjectIdentifier(element)] else { return nil }
        bodies[i].shown = true
        bodies[i].plain = !(view?.hasLocalTransform(element) ?? false)
        return transform(bodies[i], alpha: 1)
    }

    func hitTransformHere(for element: Element) -> LoomPluginTransform? {
        if !deformables.isEmpty, let model = deformables.first(where: { $0.element === element }) { return deformableTransform(model) }
        guard let i = index[ObjectIdentifier(element)], bodies[i].shown else { return nil }
        return transform(bodies[i], alpha: 1)
    }

    @inline(__always) func transform(_ b: Body, alpha: Float) -> LoomPluginTransform {
        let pose = pose(b, alpha: alpha)
        var t = LoomPluginLayerPose.identity
        t.m11 = pose.cos; t.m12 = pose.sin
        t.m21 = -pose.sin; t.m22 = pose.cos
        t.m41 = pose.dx; t.m42 = pose.dy
        return t
    }

    var userActions: UInt64 { (view?.userActions ?? 0) &+ pointerActions }

    func admitRun(_ view: LoomView) -> Bool {
        guard view.effectBudget != nil else { return true }
        if config.continuous { return admitContinuous(view, fromFrame: false) }
        if run.active && !runGate.isFresh(userActions) { return true }
        guard runGate.take(userActions) else {
            stats.refusedRuns = runGate.refused
            return false
        }
        run = BoundedRun(active: true)
        stats.runs = runGate.granted
        stats.runSeconds = 0
        stats.frozen = false
        return true
    }

    #if DEBUG
    static let unoptimizedSlowdown: Double = 16
    #else
    static let unoptimizedSlowdown: Double = 1
    #endif

    func accountRun(_ budget: LoomEffectBudget, dt: Double, steps: Int, ms: Double) -> Bool {
        let slowdown = LoomPhysicsPlugin.unoptimizedSlowdown
        run.seconds += min(max(dt, 0), 0.25)
        run.frames += 1
        run.steps += steps
        run.milliseconds += ms
        run.slowFrames = ms > budget.frameMilliseconds * slowdown ? run.slowFrames + 1 : 0
        stats.runSeconds = run.seconds
        guard run.seconds >= budget.runSeconds || run.frames >= budget.runFrames || run.steps >= budget.runSteps
                || run.milliseconds >= budget.runMilliseconds * slowdown || run.slowFrames >= budget.slowFramesToStop else { return false }
        freezeRun()
        return true
    }

    static func focused(_ view: LoomView) -> Bool {
        guard LoomApplicationFocus.isActive, let window = view.window else { return false }
        return window.isKeyWindow
    }

    func admitContinuous(_ view: LoomView, fromFrame: Bool) -> Bool {
        observeFocus(view)
        guard isFocused(view) || !fromFrame && view.window == nil else {
            pauseContinuous(.focus)
            return false
        }
        switch live.paused {
        case .idle?, .cpu?:
            guard userActions != live.pausedActions else { return false }
        case .focus?, nil:
            break
        }
        if live.paused != nil || !live.active {
            let resumedFromFocus = live.paused == .focus
            live = ContinuousRun(active: true, seenActions: userActions)
            if !resumedFromFocus { stats.runs += 1 }
            stats.pause = ""
            stats.frozen = false
        }
        return true
    }

    func pauseContinuous(_ reason: ContinuousPause) {
        guard live.paused == nil || reason != .focus else { return }
        live.paused = reason
        live.active = false
        live.pausedActions = userActions
        stats.pause = reason.rawValue
        stats.frozen = reason != .focus
        stop()
        if reason != .focus {
            endAllLetters()
            releaseParticles()
        }
    }

    func observeFocus(_ view: LoomView) {
        guard focusObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let wake: (Notification) -> Void = { [weak self] _ in
            guard let self, self.live.paused == .focus, self.stopFrames == nil else { return }
            self.startIfNeeded()
        }
        let sleep: (Notification) -> Void = { [weak self] _ in
            guard let self, let view = self.view, view.window != nil, self.config.continuous, self.stopFrames != nil, !self.isFocused(view) else { return }
            self.pauseContinuous(.focus)
        }
        for name in LoomApplicationFocus.gained { focusObservers.append(center.addObserver(forName: name, object: nil, queue: .main, using: wake)) }
        for name in LoomApplicationFocus.lost { focusObservers.append(center.addObserver(forName: name, object: nil, queue: .main, using: sleep)) }
    }

    func dropFocusObservers() {
        focusObservers.forEach { NotificationCenter.default.removeObserver($0) }
        focusObservers.removeAll()
    }

    func accountContinuous(_ game: LoomContinuousBudget, dt: Double, ms: Double) -> Bool {
        let slowdown = LoomPhysicsPlugin.unoptimizedSlowdown
        let seconds = min(max(dt, 0), 0.25)
        if userActions != live.seenActions {
            live.seenActions = userActions
            live.idleSeconds = 0
        } else {
            live.idleSeconds += seconds
        }
        live.windowSeconds += seconds
        live.windowMilliseconds += ms
        if live.windowSeconds >= 1 {
            let perSecond = live.windowMilliseconds / live.windowSeconds
            stats.cpuMillisecondsLastSecond = perSecond
            live.overSeconds = perSecond > game.cpuMillisecondsPerSecond * slowdown ? live.overSeconds + 1 : 0
            live.windowSeconds = 0
            live.windowMilliseconds = 0
        }
        if live.overSeconds >= game.overBudgetSecondsToPause {
            pauseContinuous(.cpu)
            return true
        }
        if live.idleSeconds >= game.idleSeconds {
            pauseContinuous(.idle)
            return true
        }
        return false
    }

    func freezeRun() {
        run.active = false
        stats.frozen = true
        endAllLetters()
        stop()
        releaseParticles()
    }

    // MARK: particles

    func emit(_ n: Int, colors: [UInt32] = [], _ make: (Int) -> (x: Float, y: Float, vx: Float, vy: Float)) {
        guard let view, let c = container, let host = c.renderObject as? LoomPluginLayer else { return }
        if view.effectBudget != nil, !admitRun(view) { return }
        let limit = min(Loom2D.maxParticles[view.trust] ?? 300, view.effectBudget?.particles ?? .max)
        var room = n
        if view.effectBudget != nil, owner != nil || !followers.isEmpty {
            let others = peers.reduce(0) { $0 + ($1 === self ? 0 : ($1.particles?.count ?? 0)) }
            room = min(n, max(0, limit - others - (particles?.count ?? 0)))
            guard room > 0 else { return }
        }
        let p = particles ?? P2Particles(limit: limit)
        particles = p
        if particleRenderer == nil {
            let r: P2ParticleRenderer = (Loom2D.forceLayerParticles ? nil : P2MetalParticleRenderer()) ?? P2LayerParticleRenderer()
            particleRenderer = r
            stats.metalParticles = r is P2MetalParticleRenderer
        }
        if let r = particleRenderer, r.layer.superlayer !== host {
            LoomLayerTransaction.begin(animated: false)
            r.layer.frame = host.bounds
            host.addSublayer(r.layer)
            LoomLayerTransaction.commit()
        }
        p.spawn(room, colors: colors, random: { self.random() }, make)
        stats.particles = p.count
        startIfNeeded()
    }

    func pieceColors(_ value: Value) -> [UInt32] {
        guard let view, let list = value.asList else { return [] }
        let theme = view.theme
        return list.prefix(8).compactMap { item in
            guard let ref = ColorRef(item), let color = theme.colorOrNil(ref),
                  let rgb = LoomPhysicsColor.components(of: color) else { return nil }
            func byte(_ c: CGFloat) -> UInt32 { UInt32(max(0, min(255, (c * 255).rounded()))) }
            return byte(rgb[0]) << 16 | byte(rgb[1]) << 8 | byte(rgb[2])
        }
    }

    func stepParticles(_ p: P2Particles, _ dt: Float) {
        p.step(dt, gravity: config.gravity, floor: config.bounds ? Float(containerSize.height) : nil)
        stats.particles = p.count
        guard let r = particleRenderer, let host = r.layer.superlayer else { return }
        if r.layer.frame != host.bounds { r.layer.frame = host.bounds }
        r.draw(p, size: host.bounds.size, scale: host.contentsScale > 0 ? host.contentsScale : 2)
        stats.drawableWaitMs = r.drawableWaitMs
    }

    func releaseParticles() {
        particles?.clear()
        stats.particles = 0
        guard let r = particleRenderer else { return }
        LoomLayerTransaction.begin(animated: false)
        r.layer.removeFromSuperlayer()
        LoomLayerTransaction.commit()
        particleRenderer = nil
    }

    public func mouseDown(_ view: LoomView, at p: CGPoint, event: LoomInputEvent) -> Bool { pointerDown(at: p) }
    public func mouseDragged(_ view: LoomView, at p: CGPoint) -> Bool { pointerDragged(to: p) }
    public func mouseUp(_ view: LoomView, at p: CGPoint) -> Bool { pointerUp(at: p) }

    func performConfetti(_ name: String, _ args: [Value]) -> Bool {
        func num(_ i: Int) -> Float? { args.clampedFloat(at: i, limit: 1e9) }
        switch name {
        case "p2d.burst":
            guard let x = num(0), let y = num(1) else { return true }
            let n = Int(max(1, min(num(2) ?? 80, 6000)))
            let power = max(0, min(num(3) ?? 900, 5000))
            emit(n, colors: pieceColors(args.count > 4 ? args[4] : .null)) { _ in
                let a = -Float.pi / 2 + (self.random() - 0.5) * 1.8
                let v = power * (0.45 + self.random() * 0.55)
                return (x, y, cos(a) * v, sin(a) * v)
            }
        case "p2d.confetti":
            let n = Int(max(1, min(num(0) ?? 150, 6000)))
            let w = Float(containerSize.width)
            emit(n) { _ in
                (self.random() * w, -10 - self.random() * 120, (self.random() - 0.5) * 200, 100 + self.random() * 200)
            }
        default:
            return false
        }
        return true
    }

    func drawRopes(alpha: Float) {
        for r in records {
            guard let rope = r.rope, !r.links.isEmpty else { continue }
            guard r.links.contains(where: { world.isAwake($0) }) || !rope.isDrawn else { continue }
            rope.draw(linePoints(r, alpha: alpha))
        }
    }

    // MARK: keys

    static func keyName(_ event: LoomInputEvent) -> String {
        LoomPlugins.keyName(event)
    }

    var drivesKeys: Bool { game.controllers.contains { $0.keys } }

    public func keyDown(_ view: LoomView, event: LoomInputEvent) -> Bool {
        let shown = peers.filter { $0.containerOnScreen }
        guard !shown.isEmpty else { return false }
        if !event.isARepeat { heldKeyNames[event.keyCode] = LoomPhysicsPlugin.keyName(event) }
        let drivers = shown.filter { $0.drivesKeys }
        let driving = !drivers.isEmpty
        guard handlers.contains("key") || handlers.contains("keyUp") || driving else { return false }
        if event.isARepeat { return keysDown.contains(event.keyCode) }
        if driving {
            keysDown.insert(event.keyCode)
            for w in drivers {
                w.game.heldKeys.insert(LoomPhysicsPlugin.keyName(event))
                w.startIfNeeded()
            }
        }
        guard handlers.contains("key") else {
            if !driving, handlers.contains("keyUp") { keysDown.insert(event.keyCode) }
            return driving
        }
        let taken = view.handleTaking("key", [.string(LoomPhysicsPlugin.keyName(event)), .bool(true)], directInput: view.routesShortcutKeys)
        if taken { keysDown.insert(event.keyCode) }
        for w in shown { w.startIfNeeded() }
        return taken || driving
    }

    public func keyUp(_ view: LoomView, event: LoomInputEvent) -> Bool {
        heldKeyNames[event.keyCode] = nil
        guard keysDown.remove(event.keyCode) != nil else { return false }
        let name = LoomPhysicsPlugin.keyName(event)
        for w in worlds { w.game.heldKeys.remove(name) }
        if handlers.contains("keyUp") { _ = view.handle("keyUp", [.string(name)]) }
        if handlers.contains("key"), let h = view.runtime.document.handlers.first(where: { $0.name == "key" }), h.parameters >= 2 {
            _ = view.handle("key", [.string(name), .bool(false)])
        }
        for w in worlds { w.startIfNeeded() }
        return true
    }
}

extension LoomPhysicsPlugin {
    func renderDeformables(alpha: Float) {
        guard let host = container?.renderObject as? LoomPluginLayer else { return }
        for model in deformables where model.dirty {
            guard let element = model.element, let layer = element.renderObject as? LoomPluginLayer else { continue }
            let state = model.body
            let fraction: Float = state.sleeping ? 1 : alpha
            let positions = state.positions.indices.map { state.sample($0, alpha: fraction) }
            let center = positions.reduce(.zero, +) / Float(positions.count)
            model.displayedCenter = center
            func point(_ p: SIMD3<Float>) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
            switch state.kind {
            case .soft:
                let inset = SIMD3(Float(layer.bounds.midX), Float(layer.bounds.midY), 0)
                let transform = deformableTransform(model)
                model.shape.drawBody(positions.map(point), clip: positions.map { point($0 - center + inset) },
                                     transform: view?.composedTransform(element, from: self, transform) ?? transform, of: layer)
            case .rope, .chain, .cloth:
                model.shape.drawEdges(state.edges.filter(\.intact).map { (point(positions[$0.a]), point(positions[$0.b])) },
                                      width: state.kind == .cloth ? 2 : CGFloat(state.radius * 2), of: layer)
            case .fluid, .particles:
                model.shape.drawParticles(positions.map(point), radius: CGFloat(state.radius * (state.kind == .fluid ? 1.45 : 1)), of: layer)
            }
            model.shape.show(in: host, opacity: Float(element.style.opacity))
            model.dirty = false
        }
    }

    func deformableTransform(_ model: P2Deformable) -> LoomPluginTransform {
        var t = LoomPluginLayerPose.identity
        t.m41 = CGFloat(model.displayedCenter.x) - model.layout.x
        t.m42 = CGFloat(model.displayedCenter.y) - model.layout.y
        return t
    }
}

protocol P2ParticleRenderer: AnyObject {
    var layer: CALayer { get }
    var drawableWaitMs: Double { get }
    func draw(_ particles: P2Particles, size: CGSize, scale: CGFloat)
}

final class P2MetalParticleRenderer: P2ParticleRenderer {
    static let textureMemoryCap = 24 << 20
    static let framesInFlight = 3

    struct Shared {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLRenderPipelineState
    }

    static var sharedState: Shared?
    static var failed = false

    static func shared() -> Shared? {
        if let s = sharedState { return s }
        if failed { return nil }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: shaderSource, options: nil),
              let vertex = library.makeFunction(name: "loom2dParticleVertex"), let fragment = library.makeFunction(name: "loom2dParticleFragment") else {
            failed = true
            return nil
        }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = vertex
        d.fragmentFunction = fragment
        let a = d.colorAttachments[0]!
        a.pixelFormat = .bgra8Unorm
        a.isBlendingEnabled = true
        a.sourceRGBBlendFactor = .one
        a.sourceAlphaBlendFactor = .one
        a.destinationRGBBlendFactor = .oneMinusSourceAlpha
        a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: d) else {
            failed = true
            return nil
        }
        let s = Shared(device: device, queue: queue, pipeline: pipeline)
        sharedState = s
        return s
    }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct Instance { float2 pos; float2 ax; float2 ay; uint color; uint shape; };
    struct VOut { float4 position [[position]]; float2 uv; float4 color; uint shape [[flat]]; };
    vertex VOut loom2dParticleVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Instance *instances [[buffer(0)]], constant float2 &viewport [[buffer(1)]]) {
        Instance i = instances[iid];
        float2 c = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
        float2 p = i.pos + i.ax * c.x + i.ay * c.y;
        VOut o;
        o.position = float4(p.x / viewport.x * 2.0 - 1.0, 1.0 - p.y / viewport.y * 2.0, 0.0, 1.0);
        o.uv = c;
        o.color = unpack_unorm4x8_to_float(i.color);
        o.shape = i.shape;
        return o;
    }
    fragment float4 loom2dParticleFragment(VOut in [[stage_in]]) {
        float d = in.shape == 1 ? length(in.uv) : max(abs(in.uv.x), abs(in.uv.y));
        float w = max(fwidth(d), 0.001);
        float a = 1.0 - smoothstep(1.0 - w, 1.0, d);
        return in.color * a;
    }
    """

    let shared: Shared
    let metalLayer = CAMetalLayer()
    var layer: CALayer { metalLayer }
    var drawableWaitMs: Double = 0
    let inFlight = DispatchSemaphore(value: P2MetalParticleRenderer.framesInFlight)

    init?() {
        guard let s = P2MetalParticleRenderer.shared() else { return nil }
        shared = s
        metalLayer.device = s.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        if #available(macOS 10.13.2, *) { metalLayer.maximumDrawableCount = P2MetalParticleRenderer.framesInFlight }
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.zPosition = 1000
    }

    func draw(_ particles: P2Particles, size: CGSize, scale: CGFloat) {
        drawableWaitMs = 0
        guard (1...16_384).contains(size.width), (1...16_384).contains(size.height) else { return }
        var s = scale.isFinite ? min(max(1, scale), 8) : 1
        let perScale = Double(size.width * size.height) * 4 * Double(P2MetalParticleRenderer.framesInFlight)
        if perScale * Double(s * s) > Double(P2MetalParticleRenderer.textureMemoryCap) {
            s = max(0.5, CGFloat((Double(P2MetalParticleRenderer.textureMemoryCap) / perScale).squareRoot()))
        }
        let drawable = CGSize(width: min(16_384, max(1, floor(size.width * s))),
                              height: min(16_384, max(1, floor(size.height * s))))
        if metalLayer.contentsScale != s { metalLayer.contentsScale = s }
        if metalLayer.drawableSize != drawable { metalLayer.drawableSize = drawable }
        let n = particles.count
        guard inFlight.wait(timeout: .now()) == .success else { return }
        let waitStart = DispatchTime.now().uptimeNanoseconds
        let next = metalLayer.nextDrawable()
        drawableWaitMs = Double(DispatchTime.now().uptimeNanoseconds - waitStart) / 1e6
        guard let target = next, let commands = shared.queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        let instances = (0..<n).map(particles.instance)
        if n > 0, let buffer = shared.device.makeBuffer(bytes: instances, length: n * MemoryLayout<P2ParticleInstance>.stride, options: .storageModeShared),
           let encoder = commands.makeRenderCommandEncoder(descriptor: pass) {
            var viewport = SIMD2<Float>(Float(size.width), Float(size.height))
            encoder.setRenderPipelineState(shared.pipeline)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n)
            encoder.endEncoding()
        } else if let encoder = commands.makeRenderCommandEncoder(descriptor: pass) {
            encoder.endEncoding()
        }
        let semaphore = inFlight
        commands.addCompletedHandler { _ in semaphore.signal() }
        commands.present(target)
        commands.commit()
    }
}

final class P2LayerParticleRenderer: P2ParticleRenderer {
    static let maxLayers = 300
    let layer = CALayer()
    let drawableWaitMs: Double = 0
    private struct LayerSlot {
        let layer: CALayer
        var shownColor: UInt32?
    }

    private var pool: [LayerSlot] = []

    init() {
        layer.zPosition = 1000
    }

    func draw(_ particles: P2Particles, size: CGSize, scale: CGFloat) {
        let n = min(particles.count, P2LayerParticleRenderer.maxLayers)
        while pool.count < n {
            let l = CALayer()
            l.actions = ["position": NSNull(), "bounds": NSNull(), "transform": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull(), "hidden": NSNull()]
            layer.addSublayer(l)
            pool.append(LayerSlot(layer: l))
        }
        for i in 0..<pool.count {
            let l = pool[i].layer
            guard i < n else {
                l.isHidden = true
                continue
            }
            let p = particles.instance(i)
            let hw = CGFloat(hypot(p.axx, p.axy)), hh = CGFloat(hypot(p.ayx, p.ayy))
            l.isHidden = false
            l.bounds = CGRect(x: 0, y: 0, width: hw * 2, height: max(hh * 2, 0.5))
            l.position = CGPoint(x: CGFloat(p.px), y: CGFloat(p.py))
            l.transform = CATransform3DMakeRotation(CGFloat(atan2(p.axy, p.axx)), 0, 0, 1)
            l.cornerRadius = particles.shape[i] == 1 ? hw : 0
            if pool[i].shownColor != p.color {
                let a = CGFloat(p.color >> 24) / 255
                let scale: CGFloat = a > 0 ? 1 / (a * 255) : 0
                l.backgroundColor = CGColor.loomSRGB(red: CGFloat(p.color & 0xFF) * scale, green: CGFloat(p.color >> 8 & 0xFF) * scale, blue: CGFloat(p.color >> 16 & 0xFF) * scale, alpha: a)
                pool[i].shownColor = p.color
            }
        }
    }
}
