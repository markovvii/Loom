import Foundation
import LoomCore
import LoomGame
import LoomSIMD

public final class SceneDriver3D {
    public static let maxScenes = 4
    static let longestStep = 0.1

    let scene = Scene3DModel()
    private let raster = SceneRaster3D()
    private var asciiConfig: Ascii3DConfig?
    private var asciiPass: AsciiPass3D?
    private var fogColor: UInt32 = 0
    public var glyphMask: SceneGlyph3D? {
        didSet {
            asciiPass = nil
            needsDraw = true
        }
    }
    private var sprites: [String: SceneSprite3D] = [:]
    private let tick: ((Double) -> Void)?
    private var primary = true
    private var handlers: Set<String> = []
    private var handle: (String, [Value]) -> Void = { _, _ in }
    private var gravity = F3(0, -9.81, 0)
    private var budget = LoomTickBudget()
    private var physicsAwake = false
    private(set) var physics: ScenePhysics?
    private weak var container: Element?
    private var spec = Value.null
    private var camera = SceneCamera3D()
    private var view = SceneView3D()
    private var paused = false
    private var ticking = true
    private var size = CGSize.zero
    private var looksAt: F3?
    private var settled = true
    private var stirred = false
    private var lastTick = 0.0
    private var unseen = 0.0
    private var needsUpdate = true
    public private(set) var needsDraw = true
    public private(set) var drawMs = 0.0
    public private(set) var hoverPaused = false

    public init(trust: LoomTrust, materials: [String: LoomShaderProgram] = [:], tick: ((Double) -> Void)? = nil) {
        self.tick = tick
        scene.trust = trust
        scene.portableMaterials = materials
        scene.limits = SceneLimits.forTrust(trust)
    }

    public convenience init(trust: LoomTrust, materials: [String: LoomShaderProgram] = [:],
                            handlers: Set<String>, handle: @escaping (String, [Value]) -> Void) {
        self.init(trust: trust, materials: materials, tick: handlers.contains("tick") ? { handle("tick", [.double($0)]) } : nil)
        self.handlers = handlers
        self.handle = handle
    }

    deinit {
        physics?.removeAll()
    }

    public static func installingPhysics(in libraries: LoomLibraries, for document: Document,
                                         scenes: @escaping () -> [SceneDriver3D], redraw: @escaping () -> Void) -> LoomLibraries {
        let names = document.functions.filter { ScenePhysics.actionNames.contains($0) || ScenePhysics.queryNames.contains($0) }
        guard !names.isEmpty else { return libraries }
        let result = LoomLibraries().merged(with: libraries)
        func target(_ args: [Value]) -> SceneDriver3D? {
            let drivers = scenes()
            guard drivers.count > 1, let id = args.first?.asString, !id.isEmpty else { return drivers.first }
            return drivers.first(where: { $0.scene.node(id) != nil }) ?? drivers.first
        }
        for name in names {
            if ScenePhysics.actionNames.contains(name), result.function(name, kind: .action) != nil {
                result.implementAction(name) { args, _ in
                    if target(args)?.perform(name, args) == true { redraw() }
                }
            } else if ScenePhysics.queryNames.contains(name), result.function(name, kind: .pure) != nil {
                result.implement(name) { args in
                    guard let driver = target(args) else { return ScenePhysics.emptyQuery(name) }
                    if Scene3DModel.worldQueries.contains(name) { return driver.scene.worldQuery(name, args) }
                    if name == "g3d.tickBudget" { return driver.budget.value }
                    return driver.physics?.query(name, args, in: driver.scene) ?? ScenePhysics.emptyQuery(name)
                }
            }
        }
        return result
    }

    public static func materials(in document: Document) -> [String: LoomShaderProgram] {
        var out: [String: LoomShaderProgram] = [:]
        for info in LoomShaderCode.shaders(in: document.meta) {
            if let program = LoomShaderCode.program(info), program.kind == .material { out[info.name] = program }
        }
        return out
    }

    public static func applies(to document: Document) -> Bool {
        document.nodes.contains { node in node.props.contains { $0.key == .scene3d } }
    }

    public var wantsClock: Bool {
        scene.hasTerrainWork || !paused && (ticks && ticking || isLively || wantsPhysics)
    }

    private var isLively: Bool {
        scene.moving || scene.tweening || scene.animatingModels || scene.swaying || stirred || !settled || animatingSprites || asciiAnimating
    }

    private var asciiAnimating: Bool {
        guard glyphMask != nil, let asciiConfig, asciiConfig.animate else { return false }
        return asciiConfig.animatesWithoutNodes || scene.hasAnimatedAsciiNodes
    }

    private var animatingSprites: Bool {
        !sprites.isEmpty && scene.emitterNodes.contains { node in
            guard node.shown, let emitter = node.emitter, emitter.isActive else { return false }
            return sprites[emitter.spec.image] != nil
        }
    }

    public var ticks: Bool { primary && tick != nil }
    public var pixels: [UInt8] { asciiPass?.pixels ?? raster.pixels }
    public var width: Int { asciiPass?.width ?? raster.width }
    public var height: Int { asciiPass?.height ?? raster.height }

    public func sync(_ element: Element, primary: Bool = true) {
        if self.primary != primary {
            self.primary = primary
            lastTick = scene.time
            if let physics { applyTiming(physics) }
        }
        if container !== element {
            container = element
            scene.structureDirty = true
            needsDraw = true
        }
        var changed = element.style.scene3d != spec
        if changed { configure(element.style.scene3d) }
        if scene.sync(element) { (needsUpdate, needsDraw, changed) = (true, true, true) }
        if scene.hasPendingModels, scene.refreshPendingModels() { (needsUpdate, needsDraw, changed) = (true, true, true) }
        syncPhysics()
        if scene.batchesDirty { scene.rebuildBatches() }
        if changed, !scene.swayNodes.isEmpty { stirred = true }
        if element.frame.size != size {
            size = element.frame.size
            needsDraw = true
        }
    }

    private func configure(_ value: Value) {
        let previousFields = spec.asRecord?["fields"] ?? .null
        spec = value
        let fields = value.asRecord, followed = camera.follow
        camera = SceneCamera3D(fields?["camera"])
        if camera.follow != followed { looksAt = nil }
        view.background = Scene3DModel.color(fields?["background"], 0)
        fogColor = fields?["fogColor"].map { Scene3DModel.color($0, 0xFFFF_FFFF) } ?? view.background
        view.fogColor = Scene3DModel.rgb(fogColor)
        view.fog = nil
        if let fog = fields?["fog"]?.asList, fog.count == 2 { view.fog = (Scene3DModel.float(fog[0], 10), Scene3DModel.float(fog[1], 40)) }
        view.triangles = scene.limits.triangles
        view.shadows = SceneShadows3D(fields)
        view.linear = fields?["linear"]?.isTruthy ?? false
        asciiConfig = view.linear ? nil : Ascii3DConfig(fields?["ascii"])
        if asciiConfig == nil { asciiPass = nil }
        scene.wind = Scene3DModel.wind(fields?["fields"] ?? .null)
        gravity = Scene3DModel.vec(fields?["gravity"], F3(0, -9.81, 0))
        budget.configure(fields, trust: scene.trust)
        if let physics {
            configurePhysics(physics)
            if previousFields != (fields?["fields"] ?? .null) { physics.wakeAll() }
            physicsAwake = !physics.sleeping
        }
        paused = fields?["paused"]?.isTruthy ?? false
        let ticked = ticking
        ticking = fields?["ticks"]?.isTruthy ?? true
        if ticking, !ticked { lastTick = scene.time }
        hoverPaused = fields?["hoverPaused"]?.isTruthy ?? false
        needsDraw = true
    }

    private var fixedTicks: Bool { primary && handlers.contains("fixedTick") && !budget.frozen }

    private var wantsPhysics: Bool {
        guard let physics, !physics.clock.paused, physics.clock.timeScale > 0, !physics.world.watchdog.paused else { return false }
        return physicsAwake || fixedTicks || !physics.navAgents.isEmpty
    }

    private func applyTiming(_ ph: ScenePhysics) {
        ph.applyTiming(spec.asRecord, trust: scene.trust, fixedTicking: fixedTicks, ticksPerSecond: scene.limits.ticksPerSecond)
        guard fixedTicks else {
            ph.fixedTick = nil
            return
        }
        guard ph.fixedTick == nil else { return }
        ph.fixedTick = { [weak self, weak ph] in
            guard let self, let ph, self.fixedTicks else { return }
            let start = LoomTickBudget.threadMilliseconds()
            self.handle("fixedTick", [.double(Double(min(ph.tickEvery, ph.clock.hz)) / Double(ph.clock.hz))])
            guard let start, let end = LoomTickBudget.threadMilliseconds() else { return }
            let ms = max(0, end - start)
            if self.budget.record(ms), self.handlers.contains("budget3d") {
                ph.notes.append(("budget3d", [.string(self.budget.diagnostic)]))
            }
        }
    }

    private func configurePhysics(_ ph: ScenePhysics) {
        let fields = spec.asRecord
        applyTiming(ph)
        ph.fields = LoomPhysicsField.parse(fields?["fields"] ?? .null, dimensions: 3)
        let seed = fields?["seed"]?.asDouble ?? 1
        ph.seed = seed.isFinite ? UInt64(max(1, min(abs(seed), 9_007_199_254_740_991))) : 1
        ph.setGravity(gravity)
        ph.resume()
    }

    private func syncPhysics() {
        guard scene.bodiesChanged || (fixedTicks && physics == nil) else { return }
        scene.bodiesChanged = false
        if physics == nil {
            guard scene.hasBodies || fixedTicks else { return }
            let ph = ScenePhysics(trust: scene.trust, gravity: gravity, handlers: handlers)
            configurePhysics(ph)
            physics = ph
        }
        guard let physics else { return }
        scene.update()
        physics.sync(scene)
        physicsAwake = !physics.sleeping
    }

    private func physicsEvents() {
        guard let physics else { return }
        physics.dispatchEvents(in: scene, handle)
        if physicsAwake && physics.sleeping && handlers.contains("settle3d") {
            physicsAwake = false
            handle("settle3d", [])
        }
        physicsAwake = !physics.sleeping
    }

    @discardableResult
    func perform(_ name: String, _ args: [Value]) -> Bool {
        guard let effect = physics?.applyBodyCommand(name, args, in: scene, gravity: &gravity) else { return false }
        physicsAwake = effect.awake
        needsUpdate = true
        needsDraw = true
        return true
    }

    public func advance(_ elapsed: Double) {
        if scene.hasTerrainWork, !mesh() { return }
        guard !paused else { return }
        let step = min(max(elapsed.isFinite ? elapsed : 0, 0), Self.longestStep)
        needsDraw = needsDraw || isLively
        scene.time += step
        unseen += step
        if step > 0 { stirred = false }
        if let physics, wantsPhysics || physics.followers > 0 {
            physicsAwake = !physics.sleeping
            if physics.advance(step) { needsDraw = true }
        }
        scene.update(dt: Float(step))
        if let physics, physics.staticTweens > 0 { physics.placeStaticTweens() }
        scene.modelEvents.removeAll(keepingCapacity: true)
        needsUpdate = false
        needsDraw = needsDraw || isLively
        defer { physicsEvents() }
        guard primary, ticking, let tick else { return }
        let rate = scene.limits.ticksPerSecond, passed = scene.time - lastTick
        guard rate <= 0 || passed >= 1 / rate * 0.999 else { return }
        lastTick = scene.time
        tick((min(passed, 0.25) * 10_000).rounded() / 10_000)
    }

    @discardableResult
    private func mesh() -> Bool {
        let ready = scene.prepareTerrainHeights()
        syncPhysics()
        guard ready else { return false }
        scene.buildTerrainChunks()
        (needsUpdate, needsDraw) = (true, true)
        return true
    }

    public func finishTerrain(within seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        while scene.hasTerrainWork, Date() < deadline {
            mesh()
            if scene.hasTerrainWork { Thread.sleep(forTimeInterval: 0.001) }
        }
    }

    private func updateSprites(_ sprite: (String) -> SceneSprite3D?) {
        guard scene.trust == .app, !scene.emitterNodes.isEmpty || !sprites.isEmpty else { return }
        var active: [String: SceneSprite3D] = [:]
        var seen: Set<String> = []
        for node in scene.emitterNodes where node.shown {
            guard let emitter = node.emitter, emitter.isActive || !emitter.particles.isEmpty else { continue }
            let name = emitter.spec.image
            guard !name.isEmpty, seen.insert(name).inserted, let image = sprite(name) else { continue }
            active[name] = image
            if sprites[name] !== image { needsDraw = true }
        }
        if sprites.count != active.count { needsDraw = true }
        sprites = active
    }

    @discardableResult
    public func draw(width: Int, height: Int, sprite: (String) -> SceneSprite3D? = { _ in nil }) -> Bool {
        let allowed = 1...SceneRaster3D.maxSide
        guard size.width >= 1, size.height >= 1, allowed.contains(width), allowed.contains(height) else { return false }
        let start = DispatchTime.now().uptimeNanoseconds
        if needsUpdate { scene.update() }
        needsUpdate = false
        if asciiConfig != nil && glyphMask != nil { sprites.removeAll() } else { updateSprites(sprite) }
        if width == self.width, height == self.height, !pixels.isEmpty, !needsDraw { return false }
        view.lighting = SceneLighting3D(scene.authoredNodes)
        look(after: unseen)
        unseen = 0
        if let asciiConfig, let glyphMask {
            let pass = asciiPass ?? AsciiPass3D()
            let scale = min(Float(width) / Float(size.width), Float(height) / Float(size.height))
            guard pass.draw(scene, view, raster, config: asciiConfig, fogColor: fogColor,
                            width: width, height: height, scale: scale, mask: glyphMask) else { return false }
            asciiPass = pass
        } else {
            guard raster.draw(scene, view, width: width, height: height, sprites: sprites) else { return false }
        }
        needsDraw = false
        drawMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        return true
    }

    private func look(after elapsed: Double) {
        var target = camera.target, position = camera.position
        settled = true
        if !camera.follow.isEmpty {
            if let wanted = scene.node(camera.follow)?.worldPosition { target = follow(wanted, after: elapsed) }
            position = target + camera.offset
            target += camera.target
        }
        let turn = M3D.lookAt(eye: position, target: target)
        let distance = max(0.1, simd_length(position - target))
        view.viewProj = camera.projection(distance: distance, aspect: Float(max(1, size.width)) / Float(max(1, size.height)), fov: camera.fov) * turn
        view.shadow = view.shadows.active(view.lighting, linear: view.linear)
            ? SceneShadows3D.fit(direction: view.lighting.direction, viewProj: view.viewProj, distance: distance, ortho: camera.ortho, fogFar: view.fog?.far)
            : nil
        view.eye = position
        view.right = F3(turn.columns.0.x, turn.columns.1.x, turn.columns.2.x)
        view.up = F3(turn.columns.0.y, turn.columns.1.y, turn.columns.2.y)
        scene.viewPlanes = M3D.frustumPlanes(view.viewProj)
    }

    private func follow(_ wanted: F3, after elapsed: Double) -> F3 {
        var next = wanted
        if let current = looksAt, camera.smoothing > 0 {
            next = current + (wanted - current) * Float(1 - exp(-elapsed / Double(camera.smoothing)))
            settled = simd_length(wanted - next) < 0.002
            if settled { next = wanted }
        }
        looksAt = next
        return next
    }

    public func release() {
        sprites.removeAll()
        raster.release()
        asciiPass = nil
        needsDraw = true
    }

    public var bufferBytes: Int { raster.bytes + (asciiPass?.bytes ?? 0) }

    private static func arguments(_ id: String, _ point: F3) -> [Value] {
        [.string(id), Scene3DModel.rounded(point.x), Scene3DModel.rounded(point.y), Scene3DModel.rounded(point.z)]
    }

    public func tapArguments(at point: CGPoint) -> [Value]? {
        guard let (origin, direction) = SceneCamera3D.ray(through: point, in: size, viewProj: view.viewProj) else { return nil }
        if let hit = scene.pick(origin: origin, direction: direction) { return Self.arguments(hit.id, hit.point) }
        guard abs(direction.y) > 1e-5, -origin.y / direction.y > 0 else { return nil }
        let ground = origin - direction * (origin.y / direction.y)
        return Self.arguments("", F3(ground.x, 0, ground.z))
    }

    public static let nothingHovered = arguments("", .zero)

    public func hoverArguments(at point: CGPoint) -> [Value] {
        guard let (origin, direction) = SceneCamera3D.ray(through: point, in: size, viewProj: view.viewProj),
              let hit = scene.pick(origin: origin, direction: direction, hovering: true), !hit.id.isEmpty else { return Self.nothingHovered }
        return Self.arguments(hit.id, hit.point)
    }
}
